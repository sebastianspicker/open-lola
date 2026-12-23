import OpenLolaSessionDomain
import OpenLolaContracts
// Accounts received route packets in bounded windows, with packet age relative to the fastest packet around it.
import Foundation

struct UdpPcmReceiverLoopResult: Equatable, Sendable {
    var packetsReceived: Int
    var uniquePacketsReceived: Int
    var latePackets: Int
    var reorderedPackets: Int
    var duplicatePackets: Int
    var receiveErrors: Int
    /// Ages of the newest packets in arrival order, each relative to the fastest packet around it.
    var ages: [Double]
    var maximumAgeMicroseconds: Double
    /// How far the fastest transit moved from the start to the end of the run: clock drift or another route.
    var transitTrendMicroseconds: Double?
}

struct UdpPcmReceiverMetricsAccumulator {
    static let windowCapacity = 65_536
    /// Two free-running clocks drift apart by some 10 us per second. The fastest packet within this many
    /// seconds before and after is therefore the reference, and not the fastest one of the whole run.
    static let referenceSeconds = 5
    private static let maximumSeconds = 2 * 86_400

    private struct Transit {
        var microseconds: Double
        var second: Int
    }

    var expectedSequence: UInt64?
    private var seenSequences = [UInt64?](repeating: nil, count: Self.windowCapacity)
    private var highestSequence: UInt64 = 0
    private(set) var uniquePacketsReceived = 0
    /// Transit times relative to the first packet; the two clocks have unrelated origins.
    private var transits: [Transit] = []
    private var oldestTransitIndex = 0
    private var firstTransit: UInt64?
    private var firstReceivedAt: UInt64?
    /// Fastest transit of every second since the first packet; infinite for a second without packets.
    private var fastestTransitBySecond: [Double] = []
    private var maximumAgeBeforeWindow = 0.0
    private var latePacketsBeforeWindow = 0
    private var lateAfterMicroseconds = 0.0
    var packetsReceived = 0
    var reorderedPackets = 0
    var duplicatePackets = 0
    var receiveErrors = 0

    init(expectedPacketCount: Int) {
        transits.reserveCapacity(min(max(0, expectedPacketCount), Self.windowCapacity))
    }

    mutating func record(packet: UdpPcmPacket, receivedAt: UInt64, playoutTarget: Double) {
        let sequenceNumber = packet.header.sequenceNumber
        let window = UInt64(Self.windowCapacity)
        // Too old to tell from a duplicate: it stays lost and only counts as late.
        if highestSequence >= window && sequenceNumber <= highestSequence - window {
            latePacketsBeforeWindow += 1
            return
        }
        highestSequence = max(highestSequence, sequenceNumber)
        packetsReceived += 1
        recordSequence(sequenceNumber)
        lateAfterMicroseconds = playoutTarget
        recordTransit(receivedAt &- packet.header.senderHostTimeNanoseconds, receivedAt: receivedAt)
    }

    private mutating func recordSequence(_ sequenceNumber: UInt64) {
        let slot = Int(sequenceNumber % UInt64(Self.windowCapacity))
        if seenSequences[slot] == sequenceNumber {
            duplicatePackets += 1
            return
        }
        if let nextExpectedSequence = expectedSequence, sequenceNumber < nextExpectedSequence {
            reorderedPackets += 1
        } else {
            expectedSequence = sequenceNumber &+ 1
        }
        seenSequences[slot] = sequenceNumber
        uniquePacketsReceived += 1
    }

    private mutating func recordTransit(_ transit: UInt64, receivedAt: UInt64) {
        let first = firstTransit ?? transit
        firstTransit = first
        // Wrapping differences of the raw values hold for any two clock readings.
        let relative = Double(Int64(bitPattern: transit &- first)) / 1_000
        let second = secondOfRun(receivedAt)
        while fastestTransitBySecond.count <= second {
            fastestTransitBySecond.append(.infinity)
        }
        fastestTransitBySecond[second] = min(fastestTransitBySecond[second], relative)
        let newest = Transit(microseconds: relative, second: second)
        guard transits.count == Self.windowCapacity else {
            transits.append(newest)
            return
        }
        // A packet leaves the window long after its reference seconds are complete.
        let leavingAge = age(of: transits[oldestTransitIndex])
        maximumAgeBeforeWindow = max(maximumAgeBeforeWindow, leavingAge)
        if leavingAge > lateAfterMicroseconds {
            latePacketsBeforeWindow += 1
        }
        transits[oldestTransitIndex] = newest
        oldestTransitIndex = (oldestTransitIndex + 1) % Self.windowCapacity
    }

    private mutating func secondOfRun(_ receivedAt: UInt64) -> Int {
        let first = firstReceivedAt ?? receivedAt
        firstReceivedAt = first
        guard receivedAt >= first else {
            return 0
        }
        return Int(min((receivedAt - first) / 1_000_000_000, UInt64(Self.maximumSeconds)))
    }

    private func age(of transit: Transit) -> Double {
        let earliest = max(0, transit.second - Self.referenceSeconds)
        let latest = min(fastestTransitBySecond.count - 1, transit.second + Self.referenceSeconds)
        var fastest = transit.microseconds
        for second in earliest...latest {
            fastest = min(fastest, fastestTransitBySecond[second])
        }
        return transit.microseconds - fastest
    }

    /// Only a run with separate reference seconds at both ends can show a trend.
    private func transitTrend() -> Double? {
        guard fastestTransitBySecond.count > 2 * Self.referenceSeconds,
              let start = fastestTransitBySecond.prefix(Self.referenceSeconds).min(),
              let end = fastestTransitBySecond.suffix(Self.referenceSeconds).min(),
              start.isFinite, end.isFinite else {
            return nil
        }
        return end - start
    }

    func result() -> UdpPcmReceiverLoopResult {
        let ordered = transits[oldestTransitIndex...] + transits[..<oldestTransitIndex]
        let ages = ordered.map(age(of:))
        return UdpPcmReceiverLoopResult(
            packetsReceived: packetsReceived,
            uniquePacketsReceived: uniquePacketsReceived,
            latePackets: latePacketsBeforeWindow + ages.count { $0 > lateAfterMicroseconds },
            reorderedPackets: reorderedPackets,
            duplicatePackets: duplicatePackets,
            receiveErrors: receiveErrors,
            ages: ages,
            maximumAgeMicroseconds: max(maximumAgeBeforeWindow, ages.max() ?? 0),
            transitTrendMicroseconds: transitTrend()
        )
    }
}
