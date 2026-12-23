// Decides from the block numbers of a network stream what is played, what is silence and what is dropped.

/// Records what the block numbers of one received audio stream showed.
package struct DecodedAudioSequenceCounts: Equatable, Sendable {
    /// Blocks that were not there when their turn came.
    package var missingBlocks = 0
    /// Missing blocks whose time was left silent.
    package var silencedBlocks = 0
    /// Blocks dropped because a later one had been played already.
    package var lateBlocks = 0
    /// Blocks dropped because they had been played already.
    package var repeatedBlocks = 0
    /// Times the sender started its numbering over.
    package var restarts = 0

    package init() {}
}

/// Plays numbered blocks in order, with wrap-around. The numbers come from the network, so every
/// difference is taken modulo 2^32 and every counter saturates.
package struct DecodedAudioSequenceGate {
    /// A gap up to this many blocks is left silent; a longer one is only counted.
    static let maxSilencedGapBlocks = 8
    /// Blocks in a row behind the last played one that make a new numbering.
    static let restartBlockCount = 8
    /// A jump ahead by more than this is a new numbering, not that many lost blocks.
    static let maxMissingGapBlocks = 1 << 16

    package private(set) var counts = DecodedAudioSequenceCounts()
    private var latest: UInt32?
    /// Bit `i` is set when block `latest - i` was played.
    private var played: UInt64 = 0
    private var restartCandidate: UInt32?
    private var restartProgress = 0

    package init() {}

    /// Returns nil for a block that is not to be played, else the number of blocks to leave silent before it.
    package mutating func admit(_ sequence: UInt32) -> Int? {
        guard let latest else {
            restart(at: sequence)
            return 0
        }
        let distance = Int(Int32(bitPattern: sequence &- latest))
        guard distance > 0 else {
            return admitBehind(sequence, distance: -distance)
        }
        let gap = distance - 1
        guard gap <= Self.maxMissingGapBlocks else {
            add(1, to: \.restarts)
            restart(at: sequence)
            return 0
        }
        self.latest = sequence
        played = distance < UInt64.bitWidth ? (played << UInt64(distance)) | 1 : 1
        restartCandidate = nil
        add(gap, to: \.missingBlocks)
        guard gap <= Self.maxSilencedGapBlocks else { return 0 }
        add(gap, to: \.silencedBlocks)
        return gap
    }

    private mutating func admitBehind(_ sequence: UInt32, distance: Int) -> Int? {
        // A few blocks may be lost while the sender starts over, so the run only has to move on.
        let step = restartCandidate.map { Int(Int32(bitPattern: sequence &- $0)) } ?? 0
        restartProgress = (1...Self.restartBlockCount).contains(step) ? restartProgress + 1 : 1
        restartCandidate = sequence
        guard restartProgress < Self.restartBlockCount else {
            add(1, to: \.restarts)
            restart(at: sequence)
            return 0
        }
        if distance < UInt64.bitWidth, played & (1 << UInt64(distance)) != 0 {
            add(1, to: \.repeatedBlocks)
        } else {
            add(1, to: \.lateBlocks)
        }
        return nil
    }

    private mutating func restart(at sequence: UInt32) {
        latest = sequence
        played = 1
        restartCandidate = nil
        restartProgress = 0
    }

    private mutating func add(_ amount: Int, to counter: WritableKeyPath<DecodedAudioSequenceCounts, Int>) {
        let sum = counts[keyPath: counter].addingReportingOverflow(amount)
        counts[keyPath: counter] = sum.overflow ? Int.max : sum.partialValue
    }
}
