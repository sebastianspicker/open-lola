import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Provides focused support types and helpers for LoLa live UDP media sessions.
import Foundation

func receiveLoLaLiveSocketMedia(
    configuration: ExternalConnectorSessionConfiguration,
    receiver providedReceiver: LoLaSocketUdpMediaReceiver? = nil,
    cancellation: LoLaSessionCancellation? = nil,
    videoSink: (any RawBGRAPreviewSink)? = nil
) throws -> LoLaCompatibilityMediaSessionReport {
    let videoDisplay = LoLaVideoDisplayPipeline.makeIfRequested(configuration: configuration, sink: videoSink)
    defer { videoDisplay?.close() }
    // The receive window is the session duration, not the receiver's one
    // second default; a live RX session used to stop after one second.
    let receiver = providedReceiver
        ?? LoLaSocketUdpMediaReceiver(timeoutSeconds: max(1, configuration.durationSeconds))
    let receiveConfiguration = loLaUdpMediaReceiveRunConfiguration(
        configuration,
        dryRun: false,
        maxDatagrams: max(1, lolaUdpMediaFrameReadCount(configuration))
    )
    let bridge = try LoLaCoreAudioLiveBridge.makeIfRequested(configuration: configuration)
    try bridge?.start()
    defer { bridge?.stop() }
    let counters = LoLaAudioReceiveFreshnessCounters()
    var report: LoLaCompatibilityMediaSessionReport
    do {
        let datagrams = try receiver.receive(
            // A session runs until its time is over or it is stopped, with or without a live consumer.
            request: .init(configuration: receiveConfiguration, runUntilDeadline: true),
            afterBind: { _ in },
            // Every clustered block is admitted; the playout ring bounds the
            // latency a burst can add. Reducing a burst to its newest block would
            // turn ordinary arrival clustering into dropped audio.
            audioFreshnessCounters: counters,
            cancellation: cancellation,
            onDatagram: {
                videoDisplay?.consume($0)
                try enqueueLoLaLiveAudioIfNeeded($0, audioBridge: bridge)
            }
        )
        report = LoLaUdpMediaReceiveRunner.liveReport(configuration: receiveConfiguration, datagrams: datagrams)
    } catch ExternalConnectorSessionError.receiveTimedOut {
        report = LoLaUdpMediaReceiveRunner.timeoutReport(configuration: receiveConfiguration)
    }
    report.countLiveSession(received: counters.snapshot)
    report.videoDisplay = videoDisplay?.finish()
    let audioSnapshot = bridge?.snapshot
    report.audioSequence = audioSnapshot.map { LoLaAudioSequenceReport($0.playoutSequence) }
    report.notes += " " + loLaAudioReceiveFreshnessNote(counters.snapshot) + loLaLiveAudioSnapshotNote(audioSnapshot)
    if let reason = cancellation?.reason {
        report.notes += " Receive ended before the session deadline: \(reason)."
    }
    return report
}

func enqueueLoLaLiveAudioIfNeeded(
    _ datagram: LoLaUdpMediaDatagram,
    audioBridge: LoLaCoreAudioLiveBridge?
) throws {
    guard datagram.stream == .audio, let audioBridge else {
        return
    }
    // A datagram that is not a valid audio quantum is not played; the receiver counts the error.
    let body = try LoLaCompatibilityMediaCodec.decodeAudioDatagram(datagram.payload)
    try audioBridge.enqueueLoLaPlaybackPayload(
        body.payload,
        sequence: body.sequence,
        hostTimeNanoseconds: DispatchTime.now().uptimeNanoseconds
    )
}

func loLaLiveAudioSnapshotNote(_ snapshot: LoLaCoreAudioLiveSnapshot?) -> String {
    guard let snapshot else {
        return ""
    }
    return "Live Core Audio graph ran at \(snapshot.graphSampleRateHertz) Hz; captured "
        + "\(snapshot.capturedBlocks) block(s), dropped \(snapshot.droppedCapturedBlocksBeforeSend) stale "
        + "capture block(s) before send, prepared \(snapshot.preparedAudioPackets) "
        + "LoLa audio packet(s) for socket delivery, received \(snapshot.receivedAudioPackets) LoLa audio packet(s), "
        + "queued \(snapshot.queuedPlayoutBlocks) playout block(s), and dropped "
        + "\(snapshot.droppedPlayoutBlocks) playout block(s). "
        + LoLaAudioSequenceReport(snapshot.playoutSequence).note
}

func loLaAudioReceiveFreshnessNote(_ snapshot: LoLaAudioReceiveFreshnessSnapshot?) -> String {
    guard let snapshot else {
        return ""
    }
    return "Received \(snapshot.receivedDatagrams) media datagram(s) and retained "
        + "\(snapshot.retainedEvidenceDatagrams) as report evidence. Rejected "
        + "\(snapshot.rejectedSourceDatagrams) datagram(s) from a non-peer source and rejected "
        + "\(snapshot.playoutRejectedDatagrams) datagram(s) at playout admission. "
}

func requireLoLaBidirectionalTransmitReport(
    _ result: Result<LoLaCompatibilityMediaSessionReport, Error>?
) throws -> LoLaCompatibilityMediaSessionReport {
    guard let result else {
        throw ExternalConnectorSessionError.socketFailed(
            "udp media tx-rx did not run transmitter after binding receivers"
        )
    }
    return try result.get()
}

struct LoLaLiveTransmitAggregateError: LocalizedError, CustomStringConvertible {
    var errors: [Error]

    var description: String {
        let messages = errors.enumerated()
            .map { index, error in "\(index + 1): \(error)" }
            .joined(separator: "; ")
        return "LoLa live transmit failed with \(errors.count) error(s): \(messages)"
    }

    var errorDescription: String? {
        description
    }
}

struct LoLaLivePacketSendOutcome: Equatable {
    var sentBytes: Int
    var sentDatagrams: Int
    var droppedForBackpressure: Bool
    var abandonedAtDeadline: Bool
}

struct LoLaLivePacketSendRequest {
    var socket: Int32
    var peer: String
    var port: UInt16
    var deadline: DispatchTime
    var cancellation: LoLaSessionCancellation? = nil
}

func sendLoLaLivePackets(
    _ packets: [LoLaCompatibilityMediaPacket],
    request: LoLaLivePacketSendRequest,
    nowNanoseconds: () -> UInt64 = { DispatchTime.now().uptimeNanoseconds },
    send: (Data, Int32, String, UInt16) throws -> LoLaUdpMediaSendResult = sendLoLaUdpMediaPayload
) throws -> LoLaLivePacketSendOutcome {
    var outcome = LoLaLivePacketSendOutcome(
        sentBytes: 0,
        sentDatagrams: 0,
        droppedForBackpressure: false,
        abandonedAtDeadline: false
    )
    for packet in packets {
        guard !(request.cancellation?.isCancelled ?? false) else { break }
        guard nowNanoseconds() < request.deadline.uptimeNanoseconds else {
            outcome.abandonedAtDeadline = true
            break
        }
        guard case let .sent(byteCount) = try send(
            packet.payload,
            request.socket,
            request.peer,
            request.port
        ) else {
            outcome.droppedForBackpressure = true
            break
        }
        outcome.sentBytes += byteCount
        outcome.sentDatagrams += 1
    }
    return outcome
}
