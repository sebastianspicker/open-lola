import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Implements LoLaCompatibilityUdpMediaLive interoperability behavior, isolating peer-specific compatibility rules from generic transport.
import Foundation

func shouldUseLoLaLiveSocketTransmitter(_ configuration: ExternalConnectorSessionConfiguration) -> Bool {
    if configuration.audioCapture != nil || configuration.audioPlayback != nil {
        return true
    }
    guard configuration.mediaMode.hasVideo else {
        return configuration.lolaVideoPayload == .generated
    }
    return true
}

final class LoLaBidirectionalTransmitResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storedResult: Result<LoLaCompatibilityMediaSessionReport, Error>?

    var result: Result<LoLaCompatibilityMediaSessionReport, Error>? {
        lock.lock()
        defer { lock.unlock() }
        return storedResult
    }

    func set(_ result: Result<LoLaCompatibilityMediaSessionReport, Error>) {
        lock.lock()
        storedResult = result
        lock.unlock()
    }
}

/// The captured audio a live transmitter sends.
protocol LoLaLiveAudioCapture: AnyObject, Sendable {
    var snapshot: LoLaCoreAudioLiveSnapshot { get }
    func start() throws
    func nextLoLaAudioPayload(until deadline: DispatchTime) throws -> Data?
    /// Wire blocks dropped before the last returned payload, so that their numbers are left out.
    func takeSkippedPacketCount() -> Int
}

extension LoLaCoreAudioLiveBridge: LoLaLiveAudioCapture {}

struct LoLaSocketUdpMediaLiveTransmitter {
    var makeVideoSource: @Sendable (ExternalConnectorSessionConfiguration) -> any LoLaLiveRaw8VideoSource = {
        LoLaAVFoundationLiveRaw8Source(configuration: $0)
    }
    var videoTiming = LoLaVideoCaptureTiming()

    func transmit(
        configuration: ExternalConnectorSessionConfiguration,
        audioBridge providedAudioBridge: (any LoLaLiveAudioCapture)? = nil,
        socketForPort: ((UInt16) -> Int32)? = nil,
        deadline providedDeadline: DispatchTime? = nil,
        cancellation providedCancellation: LoLaSessionCancellation? = nil
    ) throws -> LoLaCompatibilityMediaSessionReport {
        let profile = try ExternalConnectorMediaProfile.build(configuration: configuration)
        let deadline = Self.liveTransmitDeadline(
            configuration: configuration,
            providedDeadline: providedDeadline
        )
        let cancellation = providedCancellation ?? LoLaSessionCancellation()
        let counters = LoLaLiveTransmitCounters()
        let errors = LoLaLiveTransmitErrors()
        let group = DispatchGroup()
        let ownedAudioBridge = providedAudioBridge == nil
            ? try LoLaCoreAudioLiveBridge.makeIfRequested(configuration: configuration)
            : nil
        let audioBridge: (any LoLaLiveAudioCapture)? = providedAudioBridge ?? ownedAudioBridge
        let audioSocket = socketForPort?(configuration.audioPort)
        let videoSocket = socketForPort?(configuration.videoPort)
        try audioBridge?.start()
        defer {
            ownedAudioBridge?.stop()
        }

        if profile.audioEnabled {
            runAudioTransmitLoop(group: group, errors: errors, cancellation: cancellation) {
                try transmitAudioLoop(
                    configuration: configuration,
                    deadline: deadline,
                    counters: counters,
                    audioBridge: audioBridge,
                    socket: audioSocket,
                    cancellation: cancellation
                )
            }
        }

        if profile.videoEnabled {
            DispatchQueue.global(qos: .userInitiated).async(group: group) {
                transmitVideoLoop(
                    configuration: configuration,
                    deadline: deadline,
                    counters: counters,
                    socket: videoSocket,
                    cancellation: cancellation
                )
            }
        }

        Self.waitForTransmitLoops(group, until: deadline)
        try errors.throwIfPresent()
        var report = makeTransmitReport(configuration: configuration, counters: counters, audioBridge: audioBridge)
        if let reason = cancellation.reason {
            report.notes += " Transmit ended before the session deadline: \(reason)."
            // A session that was ended before its first datagram could leave has not failed to send.
            if cancellation.peerMessage != nil || reason == externalConnectorOperatorStopReason,
               counters.snapshot.sentBytes == 0 {
                report.runtimeError = nil
                report.verdict = .partial
            }
        }
        if let failure = counters.video.failure {
            report.runtimeError = [report.runtimeError, failure].compactMap { $0 }.joined(separator: "; ")
            report.verdict = .fail
        }
        return report
    }

    private static func liveTransmitDeadline(
        configuration: ExternalConnectorSessionConfiguration,
        providedDeadline: DispatchTime?
    ) -> DispatchTime {
        if let providedDeadline {
            return providedDeadline
        }
        let durationNanoseconds = UInt64(max(1, configuration.durationSeconds)) * 1_000_000_000
        return DispatchTime.now() + .nanoseconds(Int(min(durationNanoseconds, UInt64(Int.max))))
    }

    private static func waitForTransmitLoops(_ group: DispatchGroup, until deadline: DispatchTime) {
        guard group.wait(timeout: deadline) != .success else {
            return
        }
        // Capture waits and media loops share this same deadline; the video loop never waits
        // for its camera to start or stop. Join the
        // cooperatively exiting workers before stopping their live source.
        group.wait()
    }

    private func makeTransmitReport(
        configuration: ExternalConnectorSessionConfiguration,
        counters: LoLaLiveTransmitCounters,
        audioBridge: (any LoLaLiveAudioCapture)?
    ) -> LoLaCompatibilityMediaSessionReport {
        let snapshot = counters.snapshot
        let audioSnapshot = audioBridge?.snapshot
        let attemptedRealLink = !configuration.dryRun
        let realLinkTransmitted = attemptedRealLink && snapshot.sentBytes > 0
        let zeroBytesError = loLaTransmitZeroBytesError(
            realLinkTransmitted: attemptedRealLink,
            sentBytesTotal: snapshot.sentBytes
        )

        var report = makeLoLaMediaSessionReport(LoLaCompatibilityMediaSessionReportDraft(
            id: "lola-udp-media-live-tx",
            role: .tx,
            mediaMode: configuration.mediaMode,
            frames: [],
            realLinkTransmitted: realLinkTransmitted,
            verdict: zeroBytesError == nil ? .partial : .fail,
            runtimeError: zeroBytesError,
            localHost: configuration.localHost,
            peer: configuration.peer,
            audioPort: configuration.audioPort,
            videoPort: configuration.videoPort,
            timeoutSeconds: configuration.durationSeconds,
            sentBytesTotal: snapshot.sentBytes,
            notes: "Live TX sent \(snapshot.audioDatagramCount) audio datagram(s) from captured audio "
                + "readiness events or an exact \(configuration.framesPerPacket)/\(configuration.sampleRateHertz)s "
                + "synthetic sample clock, \(snapshot.videoFrameCount) video frame(s) on a separate "
                + "paced loop, and \(snapshot.videoDatagramCount) video datagram(s) through UDP sockets. "
                + "Dropped \(snapshot.droppedAudioPackets) audio packet(s) and "
                + "\(snapshot.droppedVideoFrames) video frame(s) on UDP backpressure; abandoned "
                + "\(snapshot.deadlineAbandonedAudioPackets) audio packet(s) and "
                + "\(snapshot.deadlineAbandonedVideoFrames) video frame(s) at the shared deadline. "
                + "\(loLaLiveAudioSnapshotNote(audioSnapshot))"
        ))
        report.audioFrameCount = snapshot.audioDatagramCount
        report.videoFrameCount = snapshot.videoDatagramCount
        report.videoCapture = counters.video.report
        if let video = report.videoCapture {
            report.notes += "Video captured \(video.capturedFrameCount) frame(s) with "
                + "\(video.captureTimeoutCount) capture timeout(s), \(video.failedFrameCount) failed frame(s) "
                + "and \(video.sourceRestartCount) source restart(s)."
        }
        return report
    }

    /// The audio sender has a thread of its own at the priority of the direct peer's media thread.
    /// The thread ends with the loop, so no borrowed thread keeps the priority.
    private func runAudioTransmitLoop(
        group: DispatchGroup,
        errors: LoLaLiveTransmitErrors,
        cancellation: LoLaSessionCancellation,
        _ transmit: @escaping @Sendable () throws -> Void
    ) {
        group.enter()
        let thread = Thread {
            do {
                try transmit()
            } catch {
                errors.append(error)
                cancellation.cancel(reason: "media transmitter failed")
            }
            group.leave()
        }
        thread.qualityOfService = .userInteractive
        thread.name = "open-lola.lola.audio-send"
        thread.start()
    }

    private func transmitAudioLoop(
        configuration: ExternalConnectorSessionConfiguration,
        deadline: DispatchTime,
        counters: LoLaLiveTransmitCounters,
        audioBridge: (any LoLaLiveAudioCapture)?,
        socket providedSocket: Int32?,
        cancellation: LoLaSessionCancellation
    ) throws {
        let socket = try providedSocket ?? makeLoLaUdpMediaSocket(bindHost: configuration.localHost, port: configuration.audioPort)
        defer { if providedSocket == nil { close(socket) } }
        let interval = Self.liveAudioIntervalNanoseconds(configuration: configuration)
        var nextSyntheticSend = DispatchTime.now()
        var sequence: UInt32 = 0
        // Without captured audio the peer hears silence, in blocks as long as the pacing.
        let silence = audioBridge == nil
            ? Data(count: configuration.framesPerPacket * configuration.channels * 2)
            : Data()

        while DispatchTime.now().uptimeNanoseconds < deadline.uptimeNanoseconds, !cancellation.isCancelled {
            guard let packets = try liveAudioPackets(
                configuration: configuration,
                audioBridge: audioBridge,
                silence: silence,
                sequence: &sequence,
                deadline: deadline,
                cancellation: cancellation
            ) else {
                break
            }
            let outcome = try sendLoLaLivePackets(
                packets,
                request: LoLaLivePacketSendRequest(
                    socket: socket,
                    peer: configuration.peer,
                    port: configuration.audioPort,
                    deadline: deadline,
                    cancellation: cancellation
                )
            )
            counters.addAudio(
                datagrams: outcome.sentDatagrams,
                bytes: outcome.sentBytes,
                droppedPackets: outcome.droppedForBackpressure ? 1 : 0,
                deadlineAbandonedPackets: outcome.abandonedAtDeadline ? 1 : 0
            )
            if outcome.abandonedAtDeadline {
                break
            }
            sequence = sequence &+ 1
            paceSyntheticAudioIfNeeded(
                audioBridge: audioBridge,
                nextSend: &nextSyntheticSend,
                intervalNanoseconds: interval,
                deadline: deadline,
                cancellation: cancellation
            )
        }
    }

    private func liveAudioPackets(
        configuration: ExternalConnectorSessionConfiguration,
        audioBridge: (any LoLaLiveAudioCapture)?,
        silence: Data,
        sequence: inout UInt32,
        deadline: DispatchTime,
        cancellation: LoLaSessionCancellation
    ) throws -> [LoLaCompatibilityMediaPacket]? {
        guard let audioBridge else {
            return try LoLaCompatibilityMediaCodec.audioFragments(
                sequenceNumber: sequence,
                channels: configuration.channels,
                payload: silence
            )
        }
        var payload: Data?
        while !cancellation.isCancelled, DispatchTime.now().uptimeNanoseconds < deadline.uptimeNanoseconds {
            payload = try audioBridge.nextLoLaAudioPayload(until: loLaCancellationWaitDeadline(deadline))
            if payload != nil { break }
        }
        guard let payload, !cancellation.isCancelled else { return nil }
        sequence &+= UInt32(truncatingIfNeeded: audioBridge.takeSkippedPacketCount())
        return try LoLaCompatibilityMediaCodec.audioFragments(
            sequenceNumber: sequence,
            channels: configuration.channels,
            payload: payload
        )
    }

    private func paceSyntheticAudioIfNeeded(
        audioBridge: (any LoLaLiveAudioCapture)?,
        nextSend: inout DispatchTime,
        intervalNanoseconds: UInt64,
        deadline: DispatchTime,
        cancellation: LoLaSessionCancellation
    ) {
        guard audioBridge == nil else {
            return
        }
        nextSend = Self.nextLiveDeadline(
            after: nextSend,
            intervalNanoseconds: intervalNanoseconds,
            now: DispatchTime.now()
        )
        loLaCancellableMediaSleepUntil(DispatchTime(
            uptimeNanoseconds: min(nextSend.uptimeNanoseconds, deadline.uptimeNanoseconds)
        ), cancellation: cancellation)
    }

    static func liveAudioIntervalNanoseconds(configuration: ExternalConnectorSessionConfiguration) -> UInt64 {
        let frames = max(1, configuration.framesPerPacket)
        let sampleRate = max(1, configuration.sampleRateHertz)
        let seconds = Double(frames) / Double(sampleRate)
        return max(1, UInt64(seconds * 1_000_000_000))
    }

    static func shouldPaceLiveVideo(_ payloadKind: LoLaVideoPayloadKind) -> Bool {
        payloadKind == .generated
    }

    /// A sender that woke late keeps its schedule and catches up, so its rate stays right; after a longer
    /// pause the schedule starts over, so that the peer gets no long burst.
    static func nextLiveDeadline(
        after previous: DispatchTime,
        intervalNanoseconds: UInt64,
        now: DispatchTime
    ) -> DispatchTime {
        let next = saturatedNanosecondSum(previous.uptimeNanoseconds, intervalNanoseconds)
        if saturatedNanosecondSum(next, externalConnectorLongestCatchUpNanoseconds) < now.uptimeNanoseconds {
            return DispatchTime(uptimeNanoseconds: saturatedNanosecondSum(
                now.uptimeNanoseconds,
                intervalNanoseconds
            ))
        }
        return DispatchTime(uptimeNanoseconds: next)
    }

    private static func saturatedNanosecondSum(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
        lhs > UInt64.max - rhs ? UInt64.max : lhs + rhs
    }
}

struct LoLaLiveTransmitSnapshot {
    var audioDatagramCount: Int
    var videoFrameCount: Int
    var videoDatagramCount: Int
    var sentBytes: Int
    var droppedAudioPackets: Int
    var droppedVideoFrames: Int
    var deadlineAbandonedAudioPackets: Int
    var deadlineAbandonedVideoFrames: Int
}

final class LoLaLiveTransmitCounters: @unchecked Sendable {
    private let lock = NSLock()
    private var audioDatagramCount = 0
    private var videoFrameCount = 0
    private var videoDatagramCount = 0
    private var sentBytes = 0
    private var droppedAudioPackets = 0
    private var droppedVideoFrames = 0
    private var deadlineAbandonedAudioPackets = 0
    private var deadlineAbandonedVideoFrames = 0

    private var videoReport: LoLaVideoCaptureReport?
    private var videoFailure: String?

    var video: (report: LoLaVideoCaptureReport?, failure: String?) {
        lock.lock()
        defer { lock.unlock() }
        return (videoReport, videoFailure)
    }

    func setVideo(report: LoLaVideoCaptureReport, failure: String?) {
        lock.lock()
        videoReport = report
        videoFailure = failure
        lock.unlock()
    }

    var snapshot: LoLaLiveTransmitSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return LoLaLiveTransmitSnapshot(
            audioDatagramCount: audioDatagramCount,
            videoFrameCount: videoFrameCount,
            videoDatagramCount: videoDatagramCount,
            sentBytes: sentBytes,
            droppedAudioPackets: droppedAudioPackets,
            droppedVideoFrames: droppedVideoFrames,
            deadlineAbandonedAudioPackets: deadlineAbandonedAudioPackets,
            deadlineAbandonedVideoFrames: deadlineAbandonedVideoFrames
        )
    }

    func addAudio(
        datagrams: Int,
        bytes: Int,
        droppedPackets: Int,
        deadlineAbandonedPackets: Int = 0
    ) {
        lock.lock()
        audioDatagramCount += datagrams
        sentBytes += bytes
        droppedAudioPackets += droppedPackets
        deadlineAbandonedAudioPackets += deadlineAbandonedPackets
        lock.unlock()
    }

    func addVideo(
        frameCount: Int,
        datagrams: Int,
        bytes: Int,
        droppedFrames: Int,
        deadlineAbandonedFrames: Int = 0
    ) {
        lock.lock()
        videoFrameCount += frameCount
        videoDatagramCount += datagrams
        sentBytes += bytes
        droppedVideoFrames += droppedFrames
        deadlineAbandonedVideoFrames += deadlineAbandonedFrames
        lock.unlock()
    }
}

private final class LoLaLiveTransmitErrors: @unchecked Sendable {
    private let lock = NSLock()
    private var errors: [Error] = []

    private var snapshot: [Error] {
        lock.lock()
        defer { lock.unlock() }
        return errors
    }

    func append(_ error: Error) {
        lock.lock()
        errors.append(error)
        lock.unlock()
    }

    func throwIfPresent() throws {
        let errors = snapshot
        switch errors.count {
        case 0:
            return
        case 1:
            throw errors[0]
        default:
            throw LoLaLiveTransmitAggregateError(errors: errors)
        }
    }
}
