import OpenLolaSessionDomain
import OpenLolaContracts
// Paces loopback probes by deadline and reads their echoes between the sends, so no probe waits for an echo.
import Darwin
import Dispatch
import Foundation
import OpenLolaEvidenceModels

struct UdpPcmLoopbackSenderResult {
    let metrics: UdpPcmLoopbackMetrics
    let averageRttMicroseconds: Double
    /// Sentences about the run that belong in the report notes; empty for an ordinary run.
    let notes: String
}

/// Echoes read per turn at most, so that a flood cannot hold back the next send.
private let loopbackEchoesPerTurn = 64

private struct UdpPcmLoopbackEchoReader {
    let socket: Int32
    var buffer: [UInt8]
    var fatalReceiveErrors = 0

    /// Reads echoes until `deadline`, and at least what is already queued when the deadline has passed.
    mutating func read(
        until deadline: UInt64,
        stopWhenAnswered: Bool = false,
        window: inout UdpPcmLoopbackProbeWindow,
        debug: inout DebugTrace
    ) throws {
        while true {
            var datagrams = 0
            while datagrams < loopbackEchoesPerTurn, try readOne(window: &window, debug: &debug) {
                datagrams += 1
            }
            if stopWhenAnswered && window.outstanding == 0 {
                return
            }
            let now = DispatchTime.now().uptimeNanoseconds
            guard deadline > now else {
                return
            }
            if datagrams < loopbackEchoesPerTurn {
                try waitForReadableSocket(
                    socket: socket,
                    timeoutMicroseconds: min(1_000, max(1, (deadline - now) / 1_000))
                )
            }
        }
    }

    private mutating func readOne(
        window: inout UdpPcmLoopbackProbeWindow,
        debug: inout DebugTrace
    ) throws -> Bool {
        let received = buffer.withUnsafeMutableBytes { bytes in
            recv(socket, bytes.baseAddress, bytes.count, MSG_DONTWAIT)
        }
        let savedErrno = errno
        if received < 0 {
            if savedErrno == EAGAIN || savedErrno == EWOULDBLOCK {
                return false
            }
            if isFatalConnectedUdpReceiveError(savedErrno) {
                fatalReceiveErrors += 1
                return true
            }
            guard savedErrno == ECONNRESET || savedErrno == EINTR else {
                throw UdpPcmRouteProbeError.receiveFailed(savedErrno)
            }
            return true
        }
        let receivedAt = DispatchTime.now().uptimeNanoseconds
        guard received > 0 else {
            return true
        }
        let sequence = buffer.withUnsafeBytes { bytes in
            window.record(echo: UnsafeRawBufferPointer(rebasing: bytes[..<received]), receivedAt: receivedAt)
        }
        if let sequence {
            debug.recordPacket(event: "packet-echoed", sequence: sequence, bytes: received)
        }
        return true
    }
}

func runSenderLoop(
    socket: Int32,
    configuration: UdpPcmLoopbackRunConfiguration,
    debug: inout DebugTrace
) throws -> UdpPcmLoopbackSenderResult {
    let intervalNanoseconds = packetIntervalNanoseconds(configuration.packetMode)
    let echoTimeout = connectedEchoTimeoutMicroseconds(packetIntervalNanoseconds: intervalNanoseconds)
    var window = try UdpPcmLoopbackProbeWindow(
        capacity: UdpPcmLoopbackProbeWindow.capacity(
            echoTimeoutMicroseconds: echoTimeout,
            intervalNanoseconds: intervalNanoseconds
        ),
        packetMode: configuration.packetMode
    )
    // One byte more than a probe, so that a longer datagram is seen as the wrong size.
    var reader = UdpPcmLoopbackEchoReader(
        socket: socket,
        buffer: [UInt8](repeating: 0, count: expectedByteCount(configuration.packetMode) + 1)
    )
    var unsentProbes = 0
    let start = DispatchTime.now().uptimeNanoseconds

    for index in 0..<configuration.packetCount {
        let slotStart = start + UInt64(index) * intervalNanoseconds
        try reader.read(until: slotStart, window: &window, debug: &debug)
        let delivered = try sendLoopbackProbe(
            sequence: UInt64(index),
            retryDeadline: slotStart + intervalNanoseconds,
            window: &window,
            reader: &reader
        )
        if !delivered {
            unsentProbes += 1
        } else {
            debug.recordPacket(event: "packet-sent", sequence: UInt64(index))
        }
    }
    try reader.read(
        until: try routeDeadlineNanoseconds(timeoutMicroseconds: echoTimeout),
        stopWhenAnswered: true,
        window: &window,
        debug: &debug
    )

    let summary = window.summary(
        packetsSent: configuration.packetCount,
        fatalReceiveErrors: reader.fatalReceiveErrors
    )
    return UdpPcmLoopbackSenderResult(
        metrics: summary.metrics,
        averageRttMicroseconds: summary.averageRttMicroseconds,
        notes: loopbackSenderRunNotes(unsentProbes: unsentProbes, uniqueEchoes: window.uniqueEchoes)
    )
}

private func sendLoopbackProbe(
    sequence: UInt64,
    retryDeadline: UInt64,
    window: inout UdpPcmLoopbackProbeWindow,
    reader: inout UdpPcmLoopbackEchoReader
) throws -> Bool {
    let socket = reader.socket
    func attempt() throws -> UdpPcmProbeSendOutcome {
        try sendProbeDatagram(
            window.prepare(sequence: sequence, sentAt: DispatchTime.now().uptimeNanoseconds),
            socket: socket
        )
    }
    let delivered = try sendWithShortRetry(retryDeadline: retryDeadline) {
        var outcome = try attempt()
        if outcome == .refused {
            // Reporting the refusal cleared it, so this probe can go out at once.
            reader.fatalReceiveErrors += 1
            outcome = try attempt()
        }
        return outcome == .sent
    }
    if !delivered {
        window.discard(sequence: sequence)
    }
    return delivered
}

private func loopbackSenderRunNotes(unsentProbes: Int, uniqueEchoes: Int) -> String {
    var notes = ""
    if unsentProbes > 0 {
        notes += " This computer refused to send \(unsentProbes) probes, also on retry; they count as lost."
    }
    if uniqueEchoes > PerformanceCounterWindow.sampleLimit {
        notes += " RTT percentiles and jitter cover the last \(PerformanceCounterWindow.sampleLimit) echoes;" +
            " the maximum covers the whole run."
    }
    return notes
}
