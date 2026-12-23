// Sends the video of a live LoLa session so that no camera or frame fault can stop or delay its audio.
import Dispatch
import Foundation

/// How long the video path waits for its source.
struct LoLaVideoCaptureTiming: Sendable {
    /// Longest wait for the first frame of a newly started source before it counts as a timeout.
    var firstFrameSeconds: Double = 5
    /// The same for every later frame.
    var frameSeconds: Double = 1
    /// Without a frame for this long the source is started again, once per this long.
    var restartSeconds: Double = 10
}

/// Longest the end of a session waits for a camera that is stopping.
private let lolaCameraStopWaitSeconds = 1.0

/// Owns the camera of one session. Starting and stopping can hang inside AVFoundation, so both run on their
/// own serial queue: the media loops never wait for them, and a new camera starts only after the old one stopped.
final class LoLaLiveVideoCamera: @unchecked Sendable {
    private let makeSource: @Sendable () -> any LoLaLiveRaw8VideoSource
    private let queue = DispatchQueue(label: "open-lola.lola.camera-control", qos: .userInitiated)
    private let lock = NSLock()
    private var current: (any LoLaLiveRaw8VideoSource)?
    private var changing = false
    private var closed = false
    private var startError: Error?

    init(makeSource: @escaping @Sendable () -> any LoLaLiveRaw8VideoSource) {
        self.makeSource = makeSource
    }

    var source: (any LoLaLiveRaw8VideoSource)? { locked { current } }

    func takeStartError() -> Error? {
        locked {
            defer { startError = nil }
            return startError
        }
    }

    /// Stops the running source, if any, and starts a new one. False while an earlier start is still busy.
    @discardableResult
    func startAgain() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !changing, !closed else { return false }
        changing = true
        let old = current
        current = nil
        queue.async { self.replace(old) }
        return true
    }

    private func replace(_ old: (any LoLaLiveRaw8VideoSource)?) {
        old?.stop()
        var started: (any LoLaLiveRaw8VideoSource)?
        var failure: Error?
        if !locked({ closed }) {
            let source = makeSource()
            do {
                try source.start()
                started = source
            } catch {
                failure = error
                source.stop()
            }
        }
        let unwanted: (any LoLaLiveRaw8VideoSource)? = locked {
            changing = false
            startError = failure
            guard !closed else { return started }
            current = started
            return nil
        }
        unwanted?.stop()
    }

    /// A start that is still busy stops its own source when it returns; only an idle camera is waited for.
    func close() {
        let (old, busy) = locked {
            closed = true
            defer { current = nil }
            return (current, changing)
        }
        guard let old else { return }
        let stopped = DispatchGroup()
        queue.async(group: stopped) { old.stop() }
        if !busy {
            _ = stopped.wait(timeout: .now() + lolaCameraStopWaitSeconds)
        }
    }

    private func locked<Value>(_ body: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

/// Follows the frames and faults of one video send loop; used by that loop's thread only.
struct LoLaLiveVideoHealth {
    private(set) var report = LoLaVideoCaptureReport()
    private let timing: LoLaVideoCaptureTiming
    private var waitStarted: DispatchTime
    private var frameOrRestart: DispatchTime
    private var sourceDelivered = false
    private var timedOutSinceFrame = false

    init(timing: LoLaVideoCaptureTiming, now: DispatchTime = .now()) {
        self.timing = timing
        waitStarted = now
        frameOrRestart = now
    }

    mutating func captured(now: DispatchTime = .now()) {
        report.capturedFrameCount += 1
        report.lastError = nil
        waitStarted = now
        frameOrRestart = now
        sourceDelivered = true
        timedOutSinceFrame = false
    }

    mutating func failed(_ error: Error) {
        report.failedFrameCount += 1
        report.lastError = String(describing: error)
    }

    /// Counts a passed wait; true when the source has delivered nothing for so long that it is due a restart.
    mutating func waited(now: DispatchTime = .now()) -> Bool {
        let limit = sourceDelivered ? timing.frameSeconds : timing.firstFrameSeconds
        if seconds(from: waitStarted, to: now) >= limit {
            report.captureTimeoutCount += 1
            timedOutSinceFrame = true
            waitStarted = now
        }
        return seconds(from: frameOrRestart, to: now) >= timing.restartSeconds
    }

    mutating func restarted(now: DispatchTime = .now()) {
        report.sourceRestartCount += 1
        frameOrRestart = now
        waitStarted = now
        sourceDelivered = false
    }

    /// Names the fault when the picture never came or did not come back; nil when there is nothing to fail.
    func failure(ranToDeadline: Bool) -> String? {
        let faulted = report.captureTimeoutCount + report.failedFrameCount > 0
        let counts = "\(report.captureTimeoutCount) capture timeout(s), \(report.failedFrameCount) failed "
            + "frame(s), \(report.sourceRestartCount) restart(s)"
            + (report.lastError.map { ", last error \($0)" } ?? "")
        if report.capturedFrameCount == 0 {
            return faulted || ranToDeadline ? "LoLa video: no frame was captured and sent (\(counts))" : nil
        }
        return timedOutSinceFrame ? "LoLa video stopped and did not come back (\(counts))" : nil
    }

    private func seconds(from start: DispatchTime, to end: DispatchTime) -> Double {
        end.uptimeNanoseconds > start.uptimeNanoseconds
            ? Double(end.uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000_000
            : 0
    }
}

struct LoLaLiveVideoTransmitContext {
    var configuration: ExternalConnectorSessionConfiguration
    var deadline: DispatchTime
    var counters: LoLaLiveTransmitCounters
    var socket: Int32
    var cancellation: LoLaSessionCancellation
}

extension LoLaSocketUdpMediaLiveTransmitter {
    /// Never throws and never cancels the session: what goes wrong here is counted and reported.
    func transmitVideoLoop(
        configuration: ExternalConnectorSessionConfiguration,
        deadline: DispatchTime,
        counters: LoLaLiveTransmitCounters,
        socket providedSocket: Int32?,
        cancellation: LoLaSessionCancellation
    ) {
        let socket: Int32
        do {
            socket = try providedSocket
                ?? makeLoLaUdpMediaSocket(bindHost: configuration.localHost, port: configuration.videoPort)
        } catch {
            counters.setVideo(report: LoLaVideoCaptureReport(), failure: "LoLa video could not be sent: \(error)")
            return
        }
        defer { if providedSocket == nil { close(socket) } }
        let camera = configuration.lolaVideoPayload == .generated ? nil : makeCamera(configuration)
        camera?.startAgain()
        defer { camera?.close() }
        let context = LoLaLiveVideoTransmitContext(
            configuration: configuration,
            deadline: deadline,
            counters: counters,
            socket: socket,
            cancellation: cancellation
        )
        let interval = liveVideoIntervalNanoseconds(configuration: configuration)
        var nextSend = DispatchTime.now()
        var sequence: UInt32 = 0
        var health = LoLaLiveVideoHealth(timing: videoTiming)

        while DispatchTime.now().uptimeNanoseconds < deadline.uptimeNanoseconds, !cancellation.isCancelled {
            let pollDeadline = loLaCancellationWaitDeadline(deadline)
            if let error = camera?.takeStartError() {
                health.failed(error)
            }
            do {
                if let payload = try liveVideoPayload(
                    configuration: configuration, camera: camera, sequence: sequence, pollDeadline: pollDeadline
                ) {
                    guard try transmitVideoFrame(payload, context: context, sequence: sequence) else { break }
                    health.captured()
                    sequence = sequence &+ 1
                } else {
                    loLaCancellableMediaSleepUntil(pollDeadline, cancellation: cancellation)
                }
            } catch {
                health.failed(error)
                loLaCancellableMediaSleepUntil(pollDeadline, cancellation: cancellation)
            }
            if let camera, health.waited(), camera.startAgain() {
                health.restarted()
            }
            paceLiveVideoIfNeeded(
                configuration: configuration,
                nextSend: &nextSend,
                intervalNanoseconds: interval,
                deadline: deadline,
                cancellation: cancellation
            )
        }
        let ranToDeadline = !cancellation.isCancelled
        counters.setVideo(report: health.report, failure: health.failure(ranToDeadline: ranToDeadline))
    }

    private func makeCamera(_ configuration: ExternalConnectorSessionConfiguration) -> LoLaLiveVideoCamera {
        let makeSource = makeVideoSource
        return LoLaLiveVideoCamera { makeSource(configuration) }
    }

    /// The next frame, checked against the negotiated shape; nil when none came until `pollDeadline`.
    private func liveVideoPayload(
        configuration: ExternalConnectorSessionConfiguration,
        camera: LoLaLiveVideoCamera?,
        sequence: UInt32,
        pollDeadline: DispatchTime
    ) throws -> Data? {
        guard let camera else {
            return try LoLaVideoPayloadProvider.generatedRawVideoPayload(
                configuration: configuration,
                sequenceNumber: Int(sequence)
            )
        }
        let now = DispatchTime.now().uptimeNanoseconds
        let remaining = pollDeadline.uptimeNanoseconds > now
            ? Double(pollDeadline.uptimeNanoseconds - now) / 1_000_000_000
            : 0
        guard let payload = try camera.source?.nextPayload(until: Date().addingTimeInterval(remaining)) else {
            return nil
        }
        try LoLaVideoPayloadProvider.validatePayload(payload, configuration: configuration)
        return payload
    }

    /// False when the session ended before the frame could be sent.
    private func transmitVideoFrame(
        _ payload: Data,
        context: LoLaLiveVideoTransmitContext,
        sequence: UInt32
    ) throws -> Bool {
        guard !context.cancellation.isCancelled else { return false }
        guard DispatchTime.now().uptimeNanoseconds < context.deadline.uptimeNanoseconds else {
            context.counters.addVideo(
                frameCount: 0,
                datagrams: 0,
                bytes: 0,
                droppedFrames: 0,
                deadlineAbandonedFrames: 1
            )
            return false
        }
        let packets = try LoLaCompatibilityMediaCodec.videoPackets(
            sequenceNumber: sequence,
            payload: payload
        )
        let outcome = try sendLoLaLivePackets(
            packets,
            request: LoLaLivePacketSendRequest(
                socket: context.socket,
                peer: context.configuration.peer,
                port: context.configuration.videoPort,
                deadline: context.deadline,
                cancellation: context.cancellation
            )
        )
        context.counters.addVideo(
            frameCount: outcome.sentDatagrams == packets.count ? 1 : 0,
            datagrams: outcome.sentDatagrams,
            bytes: outcome.sentBytes,
            droppedFrames: outcome.droppedForBackpressure ? 1 : 0,
            deadlineAbandonedFrames: outcome.abandonedAtDeadline ? 1 : 0
        )
        return !outcome.abandonedAtDeadline
    }

    private func paceLiveVideoIfNeeded(
        configuration: ExternalConnectorSessionConfiguration,
        nextSend: inout DispatchTime,
        intervalNanoseconds: UInt64,
        deadline: DispatchTime,
        cancellation: LoLaSessionCancellation
    ) {
        guard Self.shouldPaceLiveVideo(configuration.lolaVideoPayload) else {
            return
        }
        nextSend = Self.nextLiveDeadline(
            after: nextSend,
            intervalNanoseconds: intervalNanoseconds,
            now: DispatchTime.now()
        )
        let sleepDeadline = DispatchTime(
            uptimeNanoseconds: min(nextSend.uptimeNanoseconds, deadline.uptimeNanoseconds)
        )
        loLaCancellableMediaSleepUntil(sleepDeadline, cancellation: cancellation)
    }

    private func liveVideoIntervalNanoseconds(configuration: ExternalConnectorSessionConfiguration) -> UInt64 {
        let fps = max(1, configuration.videoFrameRate)
        return max(1, UInt64((1.0 / Double(fps)) * 1_000_000_000))
    }
}
