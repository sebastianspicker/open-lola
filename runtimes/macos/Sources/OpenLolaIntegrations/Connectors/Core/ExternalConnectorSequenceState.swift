// Follows the 16-bit numbers of one received stream over a whole session, for playout and for the report.
import OpenLolaMediaPlatform

/// The numbers come from the network. Which block may be played, and when a sender has started over, is
/// decided by `DecodedAudioSequenceGate`; the counts here are for the report. Each SSRC has a numbering of
/// its own. The one before the current one is kept, so a source that alternates between two resumes both;
/// with more, each return starts afresh and what was lost in between is not counted. Memory does not grow
/// with the session.
struct ExternalConnectorSequenceState {
    /// Duplicates are only detected inside this sliding window of extended sequence numbers.
    static let duplicateWindow: Int64 = 4_096
    /// A number this far below the first one of a numbering still belongs to it.
    static let reorderWindow: Int64 = 64
    /// A jump ahead that took longer to send than the time since the last block, plus this, is not a loss.
    static let gapSlackNanoseconds: UInt64 = 2_000_000_000

    /// When a block arrived, and how long one block lasts.
    struct Timing {
        var nowNanoseconds: UInt64
        var blockNanoseconds: UInt64

        init(nowNanoseconds: UInt64, frames: Int, sampleRateHertz: Int) {
            self.nowNanoseconds = nowNanoseconds
            blockNanoseconds = UInt64(max(0, frames)) * 1_000_000_000 / UInt64(max(1, sampleRateHertz))
        }
    }

    private struct Numbering {
        var ssrc: UInt32?
        var gate = DecodedAudioSequenceGate()
        var recent: Set<Int64> = []
        var distinctCount = 0
        var lowestExtended: Int64?
        var highestExtended: Int64?
        var highestArrivalNanoseconds: UInt64?
        var previousExtended: Int64?
        var previousTimestamp: UInt32?
        var expectedTimestampDelta: UInt32?

        var lostCount: Int {
            guard let lowestExtended, let highestExtended else { return 0 }
            return max(0, Int(highestExtended - lowestExtended) + 1 - distinctCount)
        }
    }

    private var current = Numbering()
    private var parked: Numbering?
    private var lastSSRC: UInt32?
    /// What the numberings that are gone added up to.
    private var earlierDistinctCount = 0
    private var earlierLostCount = 0
    private(set) var ssrcChangeCount = 0
    private(set) var duplicateCount = 0
    private(set) var outOfOrderCount = 0
    private(set) var timestampRegressionCount = 0
    private(set) var jitterLikeDeltaChangeCount = 0

    var lostCount: Int { earlierLostCount + current.lostCount + (parked?.lostCount ?? 0) }
    /// The blocks that should have arrived: those that did, once each, and those that are missing.
    var expectedCount: Int {
        earlierDistinctCount + current.distinctCount + (parked?.distinctCount ?? 0) + lostCount
    }

    /// True when no block with this or a later number has arrived.
    func isAhead(_ number: UInt16, timing: Timing? = nil) -> Bool {
        guard let highestExtended = current.highestExtended else { return true }
        return extended(number, timing: timing) > highestExtended
    }

    /// True when this block is to be played: it is later than all played ones, or a new numbering begins.
    @discardableResult
    mutating func record(
        _ number: UInt16,
        timestamp: UInt32? = nil,
        ssrc: UInt32? = nil,
        timing: Timing? = nil
    ) -> Bool {
        if let ssrc { follow(ssrc) }
        let extended = extended(number, timing: timing)
        let restarts = current.gate.counts.restarts
        let admitted = current.gate.admit(UInt32(truncatingIfNeeded: extended)) != nil
        if current.gate.counts.restarts != restarts {
            bank(current)
            current = Numbering(ssrc: current.ssrc, gate: current.gate)
        }
        count(extended, timing: timing)
        observe(extended, timestamp: timestamp)
        return admitted
    }

    /// Another sender has taken over; its numbers have nothing to do with the ones before.
    mutating func startNumbering() {
        bank(current)
        bank(parked)
        current = Numbering()
        parked = nil
    }

    private mutating func follow(_ ssrc: UInt32) {
        if let lastSSRC, ssrc != lastSSRC { ssrcChangeCount += 1 }
        lastSSRC = ssrc
        guard current.ssrc != ssrc else { return }
        guard current.ssrc != nil else {
            current.ssrc = ssrc
            return
        }
        let previous = current
        if let parked, parked.ssrc == ssrc {
            current = parked
        } else {
            bank(parked)
            current = Numbering(ssrc: ssrc)
        }
        parked = previous
    }

    private func extended(_ number: UInt16, timing: Timing?) -> Int64 {
        guard let highestExtended = current.highestExtended else { return Int64(number) }
        var highest = highestExtended
        let extended = UltraGridCompatibilityRunner.extendSequenceNumber(number, highest: &highest)
        guard let timing, let last = current.highestArrivalNanoseconds, extended - highestExtended > 1 else {
            return extended
        }
        let gap = UInt64(extended - highestExtended - 1)
        let elapsed = timing.nowNanoseconds > last ? timing.nowNanoseconds - last : 0
        // Too far ahead to have been sent in the meantime: the sender has started over at a lower number.
        return gap * timing.blockNanoseconds > elapsed + Self.gapSlackNanoseconds ? extended - 65_536 : extended
    }

    private mutating func bank(_ numbering: Numbering?) {
        earlierLostCount += numbering?.lostCount ?? 0
        earlierDistinctCount += numbering?.distinctCount ?? 0
    }

    private mutating func count(_ extended: Int64, timing: Timing?) {
        // Far behind: a very late block or the first ones of a sender that starts over.
        if let lowestExtended = current.lowestExtended, let highestExtended = current.highestExtended,
           extended < highestExtended - Self.duplicateWindow || extended < lowestExtended - Self.reorderWindow {
            return
        }
        if extended > current.highestExtended ?? Int64.min {
            current.highestExtended = extended
            current.highestArrivalNanoseconds = timing?.nowNanoseconds
        }
        current.lowestExtended = min(current.lowestExtended ?? extended, extended)
        guard current.recent.insert(extended).inserted else {
            duplicateCount += 1
            return
        }
        current.distinctCount += 1
        if current.recent.count > 2 * Int(Self.duplicateWindow), let highestExtended = current.highestExtended {
            current.recent = current.recent.filter { $0 > highestExtended - Self.duplicateWindow }
        }
    }

    private mutating func observe(_ extended: Int64, timestamp: UInt32?) {
        if let previousExtended = current.previousExtended, extended < previousExtended {
            outOfOrderCount += 1
        }
        current.previousExtended = extended
        guard let timestamp else { return }
        if let previousTimestamp = current.previousTimestamp {
            if timestamp < previousTimestamp {
                timestampRegressionCount += 1
            } else if timestamp > previousTimestamp {
                let delta = timestamp - previousTimestamp
                if let expectedTimestampDelta = current.expectedTimestampDelta, delta != expectedTimestampDelta {
                    jitterLikeDeltaChangeCount += 1
                } else if current.expectedTimestampDelta == nil {
                    current.expectedTimestampDelta = delta
                }
            }
        }
        current.previousTimestamp = timestamp
    }
}
