// Counts loss, late, duplicate and reordered datagrams per fragment in a fixed window of sequence numbers.
import OpenLolaSessionDomain

/// Where a datagram sits inside its sequence. Payloads without fragments are fragment 0 of 1.
struct UdpMediaFragmentPosition: Equatable {
    var index: Int
    var count: Int

    static let whole = UdpMediaFragmentPosition(index: 0, count: 1)

    init(index: Int, count: Int) {
        self.index = index
        self.count = count
    }

    /// Index and count come from the network, so a count the payload itself cannot hold is ignored.
    init(_ payload: UdpMediaDecodedPayload) {
        switch payload {
        case .audioPcmV2(let audio):
            // Every fragment carries at least one channel.
            self.init(
                index: Int(audio.header.fragmentIndex),
                count: Int(audio.header.fragmentCount),
                limit: Int(audio.header.totalChannelCount)
            )
        case .videoFragment(let video):
            // Every fragment carries at least one byte.
            self.init(index: video.fragmentIndex, count: video.fragmentCount, limit: video.framePayloadByteCount)
        default:
            self = .whole
        }
    }

    private init(index: Int, count: Int, limit: Int) {
        self = index >= 0 && index < count && count <= limit
            ? UdpMediaFragmentPosition(index: index, count: count)
            : .whole
    }
}

/// What one datagram, or the closing of open sequences, adds to the counters.
struct UdpMediaReceiveCounts: Equatable {
    var lost = 0
    var late = 0
    var reordered = 0
    var duplicate = 0
    /// True for the first datagram that arrives of its sequence; jitter is measured on these only.
    var isFirstOfSequence = false
}

/// Receive state of one stream: the last `windowLength` sequence numbers and which fragment indices of each
/// have arrived. A sequence is open until it is complete; its missing fragments count as lost when it leaves
/// the window or the run ends. A sequence that was skipped entirely is counted lost at once.
final class UdpMediaStreamReceiveWindow {
    static let windowLength: UInt64 = 64
    /// Indices above this are counted by number only, without duplicate detection.
    static let maximumTrackedFragments = 16_384

    private struct Slot {
        var sequence: UInt64 = 0
        var fragmentCount = 1
        var received = 0
        var highestIndex = 0
        var isOccupied = false
        /// Already counted as lost, or older than the first datagram of the stream; anything arriving is late.
        var isClosed = false
    }

    private var slots = [Slot](repeating: Slot(), count: Int(windowLength))
    private var bits = [UInt64](repeating: 0, count: Int(windowLength))
    private var wordsPerSlot = 1
    private var newest: UInt64?
    private var lastFragmentCount = 1

    func record(sequence: UInt64, fragment: UdpMediaFragmentPosition) -> UdpMediaReceiveCounts {
        reserveBits(for: fragment.count)
        var counts = UdpMediaReceiveCounts()
        guard let newest else {
            self.newest = sequence
            lastFragmentCount = fragment.count
            open(sequence, fragmentCount: fragment.count, closed: false)
            store(fragment.index, sequence: sequence, into: &counts)
            return counts
        }
        let forward = sequence &- newest
        if forward != 0, forward <= UInt64.max / 2 {
            advance(from: newest, to: sequence, fragmentCount: fragment.count, into: &counts)
            store(fragment.index, sequence: sequence, into: &counts)
            return counts
        }
        recordBehind(sequence, newest: newest, fragment: fragment, into: &counts)
        return counts
    }

    /// Ends a run: missing fragments of open sequences are lost. The newest sequence may still be arriving.
    func closeOpenSequences() -> Int {
        var lost = 0
        for index in slots.indices where slots[index].isOccupied && slots[index].sequence != newest {
            lost = saturatingOpenLolaCounterSum(lost, missingFragments(slots[index]))
            slots[index].isClosed = true
        }
        return lost
    }

    private func advance(
        from previous: UInt64,
        to sequence: UInt64,
        fragmentCount: Int,
        into counts: inout UdpMediaReceiveCounts
    ) {
        let skipped = sequence &- previous &- 1
        if skipped > 0 {
            let product = Int(min(skipped, UInt64(Int.max))).multipliedReportingOverflow(by: lastFragmentCount)
            counts.lost = saturatingOpenLolaCounterSum(counts.lost, product.overflow ? Int.max : product.partialValue)
            var missing = sequence &- min(skipped, Self.windowLength - 1)
            while missing != sequence {
                let left = open(missing, fragmentCount: lastFragmentCount, closed: true)
                counts.lost = saturatingOpenLolaCounterSum(counts.lost, left)
                missing &+= 1
            }
        }
        newest = sequence
        lastFragmentCount = fragmentCount
        let left = open(sequence, fragmentCount: fragmentCount, closed: false)
        counts.lost = saturatingOpenLolaCounterSum(counts.lost, left)
    }

    private func recordBehind(
        _ sequence: UInt64,
        newest: UInt64,
        fragment: UdpMediaFragmentPosition,
        into counts: inout UdpMediaReceiveCounts
    ) {
        guard newest &- sequence < Self.windowLength else {
            // Outside the window a duplicate cannot be told from a first arrival.
            counts.late = 1
            counts.reordered = 1
            return
        }
        let slot = slots[slotIndex(sequence)]
        if !slot.isOccupied || slot.sequence != sequence {
            open(sequence, fragmentCount: fragment.count, closed: true)
        }
        store(fragment.index, sequence: sequence, into: &counts)
    }

    private func store(_ fragmentIndex: Int, sequence: UInt64, into counts: inout UdpMediaReceiveCounts) {
        let index = slotIndex(sequence)
        let isTracked = fragmentIndex < wordsPerSlot * 64
        let word = index * wordsPerSlot + (isTracked ? fragmentIndex / 64 : 0)
        let mask: UInt64 = 1 << (fragmentIndex % 64)
        if isTracked, bits[word] & mask != 0 {
            counts.duplicate = 1
            // A repeated single datagram is also behind the sequence its stream expects next.
            counts.late = slots[index].fragmentCount == 1 ? 1 : 0
            return
        }
        if isTracked {
            bits[word] |= mask
        }
        counts.isFirstOfSequence = slots[index].received == 0
        slots[index].received += 1
        if slots[index].isClosed {
            counts.late = 1
            counts.reordered = 1
        } else if sequence != newest || fragmentIndex < slots[index].highestIndex {
            counts.reordered = 1
        }
        slots[index].highestIndex = max(slots[index].highestIndex, fragmentIndex)
    }

    /// Returns the fragments still missing from the sequence that leaves the window to make room.
    @discardableResult
    private func open(_ sequence: UInt64, fragmentCount: Int, closed: Bool) -> Int {
        let index = slotIndex(sequence)
        let left = slots[index].isOccupied ? missingFragments(slots[index]) : 0
        slots[index] = Slot(sequence: sequence, fragmentCount: fragmentCount, isOccupied: true, isClosed: closed)
        var word = index * wordsPerSlot
        while word < (index + 1) * wordsPerSlot {
            bits[word] = 0
            word += 1
        }
        return left
    }

    private func missingFragments(_ slot: Slot) -> Int {
        slot.isClosed ? 0 : max(0, slot.fragmentCount - slot.received)
    }

    private func slotIndex(_ sequence: UInt64) -> Int {
        Int(sequence % Self.windowLength)
    }

    // Grows the bitmap only when a stream shows more fragments per sequence than before.
    private func reserveBits(for fragmentCount: Int) {
        let needed = (min(fragmentCount, Self.maximumTrackedFragments) + 63) / 64
        guard needed > wordsPerSlot else {
            return
        }
        var grown = [UInt64](repeating: 0, count: needed * Int(Self.windowLength))
        for slot in slots.indices {
            for word in 0..<wordsPerSlot {
                grown[slot * needed + word] = bits[slot * wordsPerSlot + word]
            }
        }
        bits = grown
        wordsPerSlot = needed
    }
}
