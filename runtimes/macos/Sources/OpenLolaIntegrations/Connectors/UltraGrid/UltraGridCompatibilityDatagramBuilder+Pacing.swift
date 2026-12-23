import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Sends paced UltraGrid audio and video on threads of their own, so that nothing of the picture holds up the sound.
import Dispatch
import Foundation

/// Longest the end of a session waits for a video sender that has not returned from its source.
private let ultraGridVideoSenderStopWaitSeconds = 0.5

/// A live video source delivered no frame before the slot ended.
struct UltraGridNoVideoFrame: Error, CustomStringConvertible {
    var description: String { String(describing: LoLaVideoPayloadError.captureUnavailable) }
}

/// What one paced video sender did; written by its thread and read by the thread that waits for it.
private final class UltraGridVideoSendLog: @unchecked Sendable {
    private struct Counts {
        var sent = 0
        var missed = 0
        var failed = 0
        var lastError: String?
        var lastAskedSlot = 0
        var lastSentSlot = 0
    }

    private let lock = NSLock()
    private var counts = Counts()

    func asked(_ slot: Int) { update { $0.lastAskedSlot = slot } }

    func sent(_ slot: Int) {
        update {
            $0.sent += 1
            $0.lastSentSlot = slot
        }
    }

    func missed() { update { $0.missed += 1 } }

    func failed(_ error: Error) {
        update {
            $0.failed += 1
            $0.lastError = String(describing: error)
        }
    }

    /// Names the fault; nil when the picture was sent to the end without a failed frame.
    /// `slotsPerSecond` is how long a picture may be missing before that is a fault.
    func failure(slotsPerSecond: Int, finished: Bool, stopped: Bool) -> String? {
        let counts = locked()
        let tally = "\(counts.sent) frame(s) sent, \(counts.failed) failed, \(counts.missed) slot(s) without a frame"
            + (counts.lastError.map { ", last error \($0)" } ?? "")
        if !finished {
            return "UltraGrid video: the sender did not return within \(ultraGridVideoSenderStopWaitSeconds) s "
                + "of the session end (\(tally))"
        }
        if counts.failed > 0 { return "UltraGrid video: frames failed (\(tally))" }
        if counts.sent == 0 {
            // An operator may stop a session before the camera has delivered its first frame.
            let waitedLong = counts.lastAskedSlot >= 5 * slotsPerSecond
            return counts.missed > 0 && (waitedLong || !stopped) ? "UltraGrid video: no frame was sent (\(tally))" : nil
        }
        return counts.lastAskedSlot - counts.lastSentSlot > slotsPerSecond
            ? "UltraGrid video: no frame was sent for more than a second at the end (\(tally))"
            : nil
    }

    private func locked() -> Counts {
        lock.lock()
        defer { lock.unlock() }
        return counts
    }

    private func update(_ change: (inout Counts) -> Void) {
        lock.lock()
        change(&counts)
        lock.unlock()
    }
}

extension UltraGridDatagramGenerationContext {
    private typealias Gate = ExternalConnectorDatagramGate<UltraGridCompatibilityDatagram>

    /// Audio and video share the deadline and the cancellation and are both joined before this returns. An audio
    /// error ends both and is thrown; a video error is returned, and the audio goes on.
    func generatePaced(
        clock: any UltraGridMonotonicClock,
        emitsStreamsConcurrently: Bool,
        emit: (UltraGridCompatibilityDatagram) throws -> Void
    ) throws -> String? {
        try withoutActuallyEscaping(emit) { emit in
            let lock = NSLock()
            let audioGate = Gate(lock: emitsStreamsConcurrently ? NSLock() : lock, emit: emit)
            let videoGate = Gate(lock: emitsStreamsConcurrently ? NSLock() : lock, emit: emit)
            defer {
                audioGate.close()
                videoGate.close()
            }
            return try runSenders(clock: clock, audioGate: audioGate, videoGate: videoGate)
        }
    }

    private func runSenders(
        clock: any UltraGridMonotonicClock,
        audioGate: Gate,
        videoGate: Gate
    ) throws -> String? {
        let start = clock.nowNanoseconds()
        let stop = cancellation?.makeChild() ?? LoLaSessionCancellation()
        let context = ExternalConnectorThreadTransfer(value: (self, clock))
        let log = UltraGridVideoSendLog()
        let video = profile.videoEnabled
            ? ExternalConnectorSenderThread(name: "open-lola.ultragrid.video-send", qualityOfService: .userInitiated) {
                context.value.0.sendVideo(
                    start: start, clock: context.value.1, stop: stop, log: log, gate: videoGate
                )
            }
            : nil
        let audio = profile.audioEnabled
            ? ExternalConnectorSenderThread(name: "open-lola.ultragrid.audio-send", qualityOfService: .userInteractive) {
                do {
                    try context.value.0.sendAudio(start: start, clock: context.value.1, stop: stop, gate: audioGate)
                } catch is ExternalConnectorSessionStopped {
                    // The stop ended a wait of the media provider.
                } catch {
                    stop.cancel(reason: "UltraGrid audio sender failed")
                    throw error
                }
            }
            : nil
        _ = audio?.wait()
        let finished = video.map { join($0, stop: stop) } ?? true
        stop.cancel(reason: "UltraGrid media senders ended")
        if let error = audio?.error { throw error }
        guard video != nil else { return nil }
        return log.failure(
            slotsPerSecond: max(1, configuration.videoFrameRate),
            finished: finished,
            stopped: cancellation?.isCancelled ?? false
        )
    }

    /// Waits while the session runs, then only briefly: a source that never returns cannot be joined.
    private func join(_ video: ExternalConnectorSenderThread, stop: LoLaSessionCancellation) -> Bool {
        while !video.wait(timeout: .now() + lolaSessionCancellationPollSeconds) {
            if stop.isCancelled || deadlineHasExpired {
                return video.wait(timeout: .now() + ultraGridVideoSenderStopWaitSeconds)
            }
        }
        return true
    }

    private func pacer(
        start: UInt64, units: Int, rate: Int, catchUp: UInt64 = 0, devicePaced: Bool = false
    ) -> ExternalConnectorSlotPacer {
        ExternalConnectorSlotPacer(
            start: start,
            period: UltraGridCompatibilityDatagramBuilder.mediaPeriodNanoseconds(units: units, rate: rate),
            count: packetCount,
            deadline: deadline?.deadlineNanoseconds,
            catchUp: catchUp,
            devicePaced: devicePaced
        )
    }

    private func sendAudio(
        start: UInt64,
        clock: any UltraGridMonotonicClock,
        stop: LoLaSessionCancellation,
        gate: Gate
    ) throws {
        let device = (mediaProvider as? ExternalConnectorDevicePacedAudio).flatMap { $0.devicePacesAudio ? $0 : nil }
        var pacer = pacer(
            start: start, units: configuration.framesPerPacket, rate: configuration.sampleRateHertz,
            catchUp: externalConnectorLongestCatchUpNanoseconds, devicePaced: device != nil
        )
        device?.discardCapturedAudio()
        while let slot = try pacer.nextSlot(clock: clock, cancellation: stop) {
            let datagram: UltraGridCompatibilityDatagram
            do {
                datagram = try audioDatagram(packetIndex: slot.index) {
                    let lost = device?.takeLostAudioBlocks() ?? 0
                    pacer.leaveOut(lost)
                    return lost
                }
            } catch {
                // A source may give up at the deadline; the session has then simply ended.
                guard !deadlineHasExpired else { return }
                throw error
            }
            guard slot.isOpen(at: clock.nowNanoseconds()) else { continue }
            try gate.send(datagram)
        }
    }

    /// Never throws: what goes wrong here is counted in `log`.
    private func sendVideo(
        start: UInt64,
        clock: any UltraGridMonotonicClock,
        stop: LoLaSessionCancellation,
        log: UltraGridVideoSendLog,
        gate: Gate
    ) {
        var pacer = pacer(start: start, units: 1, rate: configuration.videoFrameRate)
        var sequence: UInt16 = 0
        let generator = UltraGridVideoDatagramGenerator(context: self)
        do {
            while let slot = try pacer.nextSlot(clock: clock, cancellation: stop) {
                log.asked(slot.index)
                do {
                    // The source is waited for until the slot ends, not until the session does.
                    let sent = try generator.emit(
                        packetIndex: slot.index, sequence: &sequence,
                        waitDeadlineNanoseconds: deadline.map { min($0.deadlineNanoseconds, slot.expiresNanoseconds) },
                        emit: gate.send
                    )
                    if sent { log.sent(slot.index) }
                } catch is UltraGridNoVideoFrame {
                    log.missed()
                } catch UltraGridCompatibilityError.receiveTimeout {
                    // The source found its slot already over.
                    log.missed()
                } catch let stopped as ExternalConnectorSessionStopped {
                    throw stopped
                } catch {
                    log.failed(error)
                }
            }
        } catch is ExternalConnectorSessionStopped {
            // The session is over.
        } catch {
            log.failed(error)
        }
    }
}
