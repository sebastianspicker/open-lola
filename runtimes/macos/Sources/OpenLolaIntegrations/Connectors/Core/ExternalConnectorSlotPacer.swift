// Paces a connector's sender on a fixed grid of slots or by its audio device, so that late wake-ups never shift the rate.
import Dispatch

/// Longest delay that a paced sender makes up for by sending at once.
let externalConnectorLongestCatchUpNanoseconds: UInt64 = 100_000_000
/// Longest an audio device may deliver nothing before the session fails.
private let externalConnectorCaptureSilenceNanoseconds: UInt64 = 3_000_000_000

/// An audio source that may be a device. A device's clock never runs exactly like this computer's, so each block
/// it delivers is sent as it comes, and only lost blocks leave numbers out.
protocol ExternalConnectorDevicePacedAudio {
    var devicePacesAudio: Bool { get }
    /// Blocks that were lost before the newest one, because this program came too late for them.
    func takeLostAudioBlocks() -> Int
    /// Forgets what was captured so far. Called once, right before the first block is sent: the camera or the
    /// playout may have taken seconds to start, and that time is neither audio to send nor lost audio.
    func discardCapturedAudio()
}

/// How long to wait for the next captured block: not to the end of a long session if the device is gone.
func externalConnectorCaptureDeadline(sessionDeadlineNanoseconds: UInt64?) -> DispatchTime {
    let now = DispatchTime.now()
    guard let sessionDeadlineNanoseconds else { return now + .seconds(1) }
    return DispatchTime(uptimeNanoseconds: min(
        sessionDeadlineNanoseconds, now.uptimeNanoseconds + externalConnectorCaptureSilenceNanoseconds
    ))
}

protocol ExternalConnectorMonotonicClock {
    func nowNanoseconds() -> UInt64
    func sleep(untilNanoseconds: UInt64) throws
}

struct ExternalConnectorSystemMonotonicClock: ExternalConnectorMonotonicClock {
    func nowNanoseconds() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

    func sleep(untilNanoseconds: UInt64) throws {
        _ = DispatchSemaphore(value: 0).wait(
            timeout: DispatchTime(uptimeNanoseconds: untilNanoseconds)
        )
    }
}

/// One turn to send: `index` numbers everything that is sent in it.
struct ExternalConnectorSlot: Equatable {
    let index: Int
    /// The next slot's time, later for a sender that may catch up.
    let expiresNanoseconds: UInt64
    let deadlineNanoseconds: UInt64?

    /// Whether something of this slot may still leave at `now`.
    func isOpen(at now: UInt64) -> Bool {
        guard now < expiresNanoseconds else { return false }
        return deadlineNanoseconds.map { now < $0 } ?? true
    }
}

/// Slot k is due at `start + k * period` and is handed out at most once, at or after that time.
/// A sender that is late by no more than `catchUp` gets the missed slots at once. After a longer delay it goes on
/// with the slot it is in, so that the peer gets no long burst.
struct ExternalConnectorSlotPacer {
    private let start: UInt64
    private let period: UInt64
    private let count: Int
    private let deadline: UInt64?
    private let catchUp: UInt64
    private let devicePaced: Bool
    private var next = 0

    /// With `devicePaced` there is no grid: the next slot is there at once, and its source waits for the device.
    init(
        start: UInt64, period: UInt64, count: Int, deadline: UInt64? = nil,
        catchUp: UInt64 = 0, devicePaced: Bool = false
    ) {
        self.start = start
        self.period = max(1, period)
        self.count = count
        self.deadline = deadline
        self.catchUp = catchUp
        self.devicePaced = devicePaced
    }

    /// Leaves out the numbers of blocks that the source lost.
    mutating func leaveOut(_ slots: Int) {
        let sum = next.addingReportingOverflow(max(0, slots))
        next = sum.overflow ? .max : sum.partialValue
    }

    /// Waits for the next slot; nil once all slots are used, the deadline has passed or the session is stopped.
    mutating func nextSlot(
        clock: any ExternalConnectorMonotonicClock,
        cancellation: LoLaSessionCancellation? = nil
    ) throws -> ExternalConnectorSlot? {
        while next < count, cancellation?.isCancelled != true {
            let now = clock.nowNanoseconds()
            if let deadline, now >= deadline { return nil }
            if devicePaced {
                next += 1
                return ExternalConnectorSlot(index: next - 1, expiresNanoseconds: .max, deadlineNanoseconds: deadline)
            }
            let current = now > start ? Int(clamping: (now - start) / period) : 0
            let catchesUp = now <= saturated(slotTime(next).addingReportingOverflow(catchUp))
            let index = catchesUp ? next : max(next, current)
            guard index < count else { return nil }
            let target = slotTime(index)
            if now >= target {
                next = index + 1
                return ExternalConnectorSlot(
                    index: index,
                    expiresNanoseconds: saturated(
                        saturated(target.addingReportingOverflow(period)).addingReportingOverflow(catchUp)
                    ),
                    deadlineNanoseconds: deadline
                )
            }
            if let deadline, target >= deadline { return nil }
            try clock.sleep(untilNanoseconds: wakeTime(now: now, target: target, cancellable: cancellation != nil))
        }
        return nil
    }

    private func slotTime(_ index: Int) -> UInt64 {
        saturated(start.addingReportingOverflow(saturated(UInt64(index).multipliedReportingOverflow(by: period))))
    }

    /// A long wait is cut into slices, so that a stop ends it.
    private func wakeTime(now: UInt64, target: UInt64, cancellable: Bool) -> UInt64 {
        guard cancellable else { return target }
        let slice = UInt64(lolaSessionCancellationPollSeconds * 1_000_000_000)
        return min(target, saturated(now.addingReportingOverflow(slice)))
    }

    private func saturated(_ result: (partialValue: UInt64, overflow: Bool)) -> UInt64 {
        result.overflow ? UInt64.max : result.partialValue
    }
}
