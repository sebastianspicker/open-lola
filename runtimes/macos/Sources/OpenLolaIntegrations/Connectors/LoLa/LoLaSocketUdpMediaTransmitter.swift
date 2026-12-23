import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Implements LoLaSocketUdpMediaTransmitter socket I/O and resource lifetime, isolating Darwin calls from protocol decisions.
import Darwin
import Dispatch
import Foundation

/// Sends LoLa socket UDP media transmitter through sockets bound for the requested peer.
public struct LoLaSocketUdpMediaTransmitter: LoLaUdpMediaTransmitter {
    public var usesRealLink: Bool { true }

    public init() {}

    public func transmit(_ datagrams: [LoLaUdpMediaDatagram], localHost: String, peer: String) throws -> [Int] {
        let outcome = try transmitResult(datagrams, localHost: localHost, peer: peer)
        return outcome.sentByteCounts
    }

    public func transmitResult(
        _ datagrams: [LoLaUdpMediaDatagram], localHost: String, peer: String
    ) throws -> LoLaUdpMediaTransmitOutcome {
        var sockets: [LoLaUdpMediaSocketCacheKey: Int32] = [:]
        defer {
            for descriptor in sockets.values {
                close(descriptor)
            }
        }
        var state = LoLaUdpMediaTransmitState()
        let orderedDatagrams = loLaUdpMediaLatencyPriorityOrder(datagrams)
        for datagram in orderedDatagrams {
            if state.shouldSkipAfterBackpressure(datagram) {
                continue
            }
            state.paceVideoIfNeeded(datagram)
            let descriptor = try socket(for: datagram.port, localHost: localHost, sockets: &sockets)
            let result = try sendLoLaUdpMediaPayload(datagram.payload, socket: descriptor, peer: peer, port: datagram.port)
            state.record(result, for: datagram)
        }
        return state.outcome
    }

    private func socket(
        for port: UInt16,
        localHost: String,
        sockets: inout [LoLaUdpMediaSocketCacheKey: Int32]
    ) throws -> Int32 {
        let key = LoLaUdpMediaSocketCacheKey(port: port, host: localHost)
        if let descriptor = sockets[key] {
            return descriptor
        }
        let descriptor = try makeLoLaUdpMediaSocket(bindHost: localHost, port: port)
        sockets[key] = descriptor
        return descriptor
    }
}

func loLaUdpMediaLatencyPriorityOrder(
    _ datagrams: [LoLaUdpMediaDatagram]
) -> [LoLaUdpMediaDatagram] {
    var ordered: [LoLaUdpMediaDatagram] = []
    ordered.reserveCapacity(datagrams.count)
    var index = 0
    while index < datagrams.count {
        guard let sequence = datagrams[index].sequenceNumber else {
            ordered.append(datagrams[index])
            index += 1
            continue
        }
        var end = index + 1
        while end < datagrams.count, datagrams[end].sequenceNumber == sequence {
            end += 1
        }
        let group = datagrams[index..<end]
        ordered.append(contentsOf: group.filter { $0.stream == .audio })
        ordered.append(contentsOf: group.filter { $0.stream != .audio })
        index = end
    }
    return ordered
}

private struct LoLaUdpMediaSocketCacheKey: Hashable {
    var port: UInt16
    var host: String
}

private struct LoLaUdpMediaTransmitState {
    private var sentByteCounts: [Int] = []
    private var lastVideoSequence: Int?
    private var droppedAudioSequence: Int?
    private var droppedVideoSequence: Int?
    private var droppedAudioPackets = 0
    private var droppedVideoFrames = 0
    private var nextVideoFrameDeadline: DispatchTime?

    var outcome: LoLaUdpMediaTransmitOutcome {
        LoLaUdpMediaTransmitOutcome(
            sentByteCounts: sentByteCounts,
            droppedAudioPackets: droppedAudioPackets,
            droppedVideoFrames: droppedVideoFrames
        )
    }

    mutating func shouldSkipAfterBackpressure(_ datagram: LoLaUdpMediaDatagram) -> Bool {
        if let droppedAudioSequence,
           datagram.stream == .audio,
           datagram.sequenceNumber == droppedAudioSequence {
            droppedAudioPackets += 1
            return true
        }
        guard let droppedVideoSequence else {
            return false
        }
        return datagram.stream == .video && datagram.sequenceNumber == droppedVideoSequence
    }

    mutating func paceVideoIfNeeded(_ datagram: LoLaUdpMediaDatagram) {
        guard datagram.stream == .video,
              let sequence = datagram.sequenceNumber,
              let fps = datagram.videoFrameRate,
              lastVideoSequence != sequence else {
            return
        }
        if let nextVideoFrameDeadline {
            loLaUdpMediaSleepUntil(nextVideoFrameDeadline)
        }
        let frameDurationNanoseconds = Int(1_000_000_000 / Double(max(1, fps)))
        nextVideoFrameDeadline = DispatchTime.now() + .nanoseconds(frameDurationNanoseconds)
        lastVideoSequence = sequence
    }

    mutating func record(_ result: LoLaUdpMediaSendResult, for datagram: LoLaUdpMediaDatagram) {
        switch result {
        case let .sent(byteCount):
            sentByteCounts.append(byteCount)
        case .wouldBlock where datagram.stream == .video:
            droppedVideoFrames += 1
            droppedVideoSequence = datagram.sequenceNumber
        case .wouldBlock:
            droppedAudioPackets += 1
            droppedAudioSequence = datagram.sequenceNumber
        }
    }
}

enum LoLaUdpMediaSendResult: Equatable {
    case sent(Int)
    case wouldBlock
}

func sendLoLaUdpMediaPayload(_ payload: Data, socket: Int32, peer: String, port: UInt16) throws -> LoLaUdpMediaSendResult {
    var destination = try loLaUdpMediaAddress(host: peer, port: port)
    return try payload.withUnsafeBytes { rawBuffer in
        guard let baseAddress = rawBuffer.baseAddress else {
            throw ExternalConnectorSessionError.socketFailed("empty udp media payload")
        }
        let sent = withUnsafePointer(to: &destination) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                retryLoLaUdpMediaSend {
                    sendto(
                        socket,
                        baseAddress,
                        rawBuffer.count,
                        MSG_DONTWAIT,
                        socketAddress,
                        socklen_t(MemoryLayout<sockaddr_in>.size)
                    )
                }
            }
        }
        let sendErrno = errno
        do {
            // Queue pressure (ENOBUFS) and path errors drop this datagram instead of ending the session.
            switch try udpDatagramSendResult(
                sentByteCount: sent,
                expectedByteCount: rawBuffer.count,
                savedErrno: sendErrno,
                nonBlocking: true
            ) {
            case .sent:
                return .sent(sent)
            case .wouldBlock, .dropped:
                return .wouldBlock
            }
        } catch {
            throw ExternalConnectorSessionError.socketFailed("udp media sendto \(peer):\(port) errno \(sendErrno)")
        }
    }
}

func loLaUdpMediaSleepUntil(
    _ deadline: DispatchTime,
    now: () -> DispatchTime = DispatchTime.now,
    sleep: (useconds_t) -> Int32 = usleep
) {
    let maxInterruptedSleeps = 1_000
    var interruptedSleeps = 0
    while true {
        let current = now()
        guard deadline.uptimeNanoseconds > current.uptimeNanoseconds else {
            return
        }
        let remainingNanoseconds = deadline.uptimeNanoseconds - current.uptimeNanoseconds
        let remainingMicroseconds = Double(remainingNanoseconds) / 1_000
        let clampedMicroseconds = min(remainingMicroseconds, Double(UInt32.max))
        let microseconds = useconds_t(clampedMicroseconds)
        let result = sleep(microseconds)
        if result == 0 {
            return
        }
        guard errno == EINTR else {
            return
        }
        interruptedSleeps += 1
        guard interruptedSleeps < maxInterruptedSleeps else {
            return
        }
    }
}

/// Sends again after an interruption, and after a short pause when the system refused a send that may not wait:
/// on macOS such a refusal is usually over a moment later, and a lost audio block is heard.
func retryLoLaUdpMediaSend(pause: () -> Void = { usleep(200) }, _ send: () -> Int) -> Int {
    var lastErrno: Int32 = 0
    for attempt in 0..<6 {
        let result = send()
        if result >= 0 {
            return result
        }
        lastErrno = errno
        let refused = lastErrno == EAGAIN || lastErrno == ENOBUFS
        guard refused || lastErrno == EINTR, attempt < 5 else {
            errno = lastErrno
            return result
        }
        if refused { pause() }
    }
    errno = lastErrno
    return -1
}
