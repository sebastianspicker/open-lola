import OpenLolaSessionDomain
import OpenLolaContracts
// Coordinates UDP media execution and its result lifecycle, keeping runtime side effects separate from protocol values and validation policy.
import Darwin
import Dispatch
import Foundation
import OpenLolaEvidenceModels

struct UdpPcmLoopbackLooperResult {
    let packetsEchoed: Int
    let receiveErrors: Int
}

func runSender(
    configuration: UdpPcmLoopbackRunConfiguration,
    debug: inout DebugTrace
) throws -> UdpPcmLoopbackReport {
    let socket = try makeLoopbackRunSocket(
        configuration: configuration,
        bindPort: 0,
        dscp: configuration.dscp,
        debug: &debug
    )
    defer { close(socket) }
    debug.record(
        event: "socket-connect-attempt",
        fields: ["peer": configuration.peer, "peerPort": "\(configuration.port)"]
    )
    try connectUdpSocket(socket, host: configuration.peer, port: configuration.port.bigEndian)
    debug.record(
        event: "socket-connected",
        fields: ["peer": configuration.peer, "peerPort": "\(configuration.port)"]
    )
    let result = try runSenderLoop(socket: socket, configuration: configuration, debug: &debug)
    let diagnostics = makeDiagnosticsComparison(
        configuration: configuration,
        udpAverageRttMicroseconds: result.averageRttMicroseconds
    )
    return makeSenderReport(
        configuration: configuration,
        metrics: result.metrics,
        diagnostics: diagnostics,
        notes: "UDP PCM loopback sender measured byte-exact echo RTT. " +
"RTT/2 is only an estimate, not proven one-way audio latency." + result.notes
    )
}

func runLooper(
    configuration: UdpPcmLoopbackRunConfiguration,
    debug: inout DebugTrace
) throws -> UdpPcmLoopbackReport {
    let socket = try makeLoopbackRunSocket(
        configuration: configuration,
        bindPort: configuration.port.bigEndian,
        dscp: nil,
        debug: &debug
    )
    defer { close(socket) }
    let result = try runLooperLoop(
        socket: socket,
        expectedByteCount: expectedByteCount(configuration.packetMode),
        expectedPackets: configuration.packetCount,
        durationSeconds: configuration.durationSeconds,
        packetIntervalNanoseconds: packetIntervalNanoseconds(configuration.packetMode),
        debug: &debug
    )
    let metrics = makeLooperMetrics(result: result)
    return makeLooperReport(
        configuration: configuration,
        metrics: metrics,
        notes: looperNotes("Looper echoed received datagrams unchanged.", result: result)
    )
}

private func makeLoopbackRunSocket(
    configuration: UdpPcmLoopbackRunConfiguration,
    bindPort: UInt16,
    dscp: Int?,
    debug: inout DebugTrace
) throws -> Int32 {
    debug.record(event: "socket-create-attempt", fields: ["role": configuration.role.rawValue])
    let socket = try makeUdpSocket(receiveTimeoutSeconds: 1)
    var succeeded = false
    defer {
        if !succeeded {
            close(socket)
        }
    }
    debug.record(
        event: "socket-created",
        fields: ["role": configuration.role.rawValue, "receiveTimeoutSeconds": "1"]
    )
    if let dscp {
        debug.record(event: "socket-dscp-attempt", fields: ["dscp": "\(dscp)"])
        try setDscp(dscp, socket: socket)
        debug.record(event: "socket-dscp-set", fields: ["dscp": "\(dscp)"])
    }
    debug.record(
        event: "socket-bind-attempt",
        fields: ["bindHost": configuration.bindHost, "bindPort": "\(UInt16(bigEndian: bindPort))"]
    )
    try bindIPv4(socket, host: configuration.bindHost, port: bindPort)
    debug.record(
        event: "socket-bound",
        fields: ["bindHost": configuration.bindHost, "bindPort": "\(UInt16(bigEndian: bindPort))"]
    )
    debug.record(event: "socket-nonblocking-attempt")
    try setNonBlocking(socket)
    debug.record(event: "socket-nonblocking-set")
    succeeded = true
    return socket
}

func makeLooperMetrics(result: UdpPcmLoopbackLooperResult) -> UdpPcmLoopbackMetrics {
    let delivery = UdpPcmLoopbackMetrics.Delivery(
        packetsSent: 0,
        packetsEchoed: result.packetsEchoed,
        lostPackets: 0,
        duplicatePackets: 0,
        outOfOrderPackets: 0
    )
    let rtt = LoopbackTimingMetrics(
        p50Microseconds: 0,
        p95Microseconds: 0,
        p99Microseconds: 0,
        maxMicroseconds: 0
    )
    let timing = UdpPcmLoopbackMetrics.Timing(
        rtt: rtt,
        oneWayEstimateMicroseconds: 0,
        jitterP99Microseconds: 0
    )
    return UdpPcmLoopbackMetrics(
        delivery: delivery,
        byteExactEcho: true,
        timing: timing
    )
}

func runLooperLoop(
    socket: Int32,
    expectedByteCount: Int,
    expectedPackets: Int,
    durationSeconds: Int,
    packetIntervalNanoseconds: UInt64 = 0,
    debug: inout DebugTrace
) throws -> UdpPcmLoopbackLooperResult {
    try runUdpPcmLooperLoop(
        request: UdpPcmLooperLoopRequest(
            socket: socket,
            expectedByteCount: expectedByteCount,
            expectedPackets: expectedPackets,
            durationSeconds: durationSeconds,
            packetIntervalNanoseconds: packetIntervalNanoseconds
        ),
        debug: &debug,
        io: UdpPcmLooperLoopIO(
            receive: receiveDatagramFromIfAvailable,
            echo: echoAddressedLooperDatagram
        )
    )
}

struct UdpPcmLooperLoopRequest {
    let socket: Int32
    let expectedByteCount: Int
    let expectedPackets: Int
    let durationSeconds: Int
    let packetIntervalNanoseconds: UInt64
    /// How long to wait for the first probe before the duration would start.
    var startLimitSeconds = 30
}

struct UdpPcmLooperLoopIO<Datagram> {
    let receive: (Int32, Int) throws -> Datagram?
    let echo: (Datagram, Int32, Int, inout DebugTrace) throws -> Bool
}

func runUdpPcmLooperLoop<Datagram>(
    request: UdpPcmLooperLoopRequest,
    debug: inout DebugTrace,
    io: UdpPcmLooperLoopIO<Datagram>
) throws -> UdpPcmLoopbackLooperResult {
    // The duration counts from the first probe, so a sender that starts later is not cut off.
    var deadline = try routeDeadlineNanoseconds(durationSeconds: request.startLimitSeconds)
    var echoed = 0
    var errors = 0
    var consecutiveErrors = 0
    while DispatchTime.now().uptimeNanoseconds < deadline && echoed < request.expectedPackets {
        do {
            guard let received = try io.receive(request.socket, request.expectedByteCount) else {
                consecutiveErrors = 0
                try waitForReadableSocket(socket: request.socket, timeoutMicroseconds: 1_000)
                continue
            }
            consecutiveErrors = 0
            if try echoTryingRefusedSendAgain(received, request: request, io: io, debug: &debug) {
                if echoed == 0 {
                    deadline = try looperDeadlineNanoseconds(request)
                }
                echoed += 1
            }
        } catch UdpPcmRouteProbeError.receiveFailed(let error)
            where error == EAGAIN || error == EWOULDBLOCK {
            consecutiveErrors = 0
            try waitForReadableSocket(socket: request.socket, timeoutMicroseconds: 1_000)
        } catch {
            errors += 1
            consecutiveErrors += 1
            // A persistent error (for example a closed socket) would otherwise spin until the deadline.
            if consecutiveErrors >= 100 {
                break
            }
        }
    }
    return UdpPcmLoopbackLooperResult(packetsEchoed: echoed, receiveErrors: errors)
}

/// The last probes are sent at the end of the duration, so the looper goes on for the echo timeout.
private func looperDeadlineNanoseconds(_ request: UdpPcmLooperLoopRequest) throws -> UInt64 {
    let echoTimeout = connectedEchoTimeoutMicroseconds(
        packetIntervalNanoseconds: request.packetIntervalNanoseconds
    )
    return try routeDeadlineNanoseconds(durationSeconds: request.durationSeconds) + echoTimeout * 1_000
}

private func echoTryingRefusedSendAgain<Datagram>(
    _ received: Datagram,
    request: UdpPcmLooperLoopRequest,
    io: UdpPcmLooperLoopIO<Datagram>,
    debug: inout DebugTrace
) throws -> Bool {
    var echoed = false
    var refusal: (any Error)?
    let retryDeadline = DispatchTime.now().uptimeNanoseconds + request.packetIntervalNanoseconds
    _ = try sendWithShortRetry(retryDeadline: retryDeadline) {
        do {
            echoed = try io.echo(received, request.socket, request.expectedByteCount, &debug)
            refusal = nil
            return true
        } catch UdpPcmRouteProbeError.sendFailed(let code)
            where code == EAGAIN || code == EWOULDBLOCK || udpSendErrorDropsDatagram(code) {
            refusal = UdpPcmRouteProbeError.sendFailed(code)
            return false
        }
    }
    if let refusal {
        throw refusal
    }
    return echoed
}

func looperNotes(_ lead: String, result: UdpPcmLoopbackLooperResult) -> String {
    "\(lead) Sender report carries RTT evidence. Receive and send errors: \(result.receiveErrors)."
        + (result.packetsEchoed == 0 ? " No probe arrived." : "")
}

private func echoAddressedLooperDatagram(
    _ received: ReceivedDatagram,
    socket: Int32,
    expectedByteCount: Int,
    debug: inout DebugTrace
) throws -> Bool {
    guard received.data.count == expectedByteCount,
          (try? UdpPcmPacket.decode(received.data)) != nil else {
        debug.recordPacket(event: "non-pcm-datagram-ignored", bytes: received.data.count)
        return false
    }
    try sendDatagram(received.data, socket: socket, address: received.address)
    debug.recordPacket(event: "packet-looped", bytes: received.data.count)
    return true
}
