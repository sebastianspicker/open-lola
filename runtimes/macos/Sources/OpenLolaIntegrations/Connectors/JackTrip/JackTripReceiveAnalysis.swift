import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Handles JackTripReceiveAnalysis receive-side processing, isolating input handling from compatibility and report policy.
struct JackTripReceiveAnalysis: Equatable, Sendable {
    var missing: Int
    var duplicates: Int
    var outOfOrder: Int
    var redundancyRecovered: Int

    static let empty = JackTripReceiveAnalysis(
        missing: 0,
        duplicates: 0,
        outOfOrder: 0,
        redundancyRecovered: 0
    )
}

/// Turns received datagrams into the blocks to play, each number once and oldest first, and counts over
/// the whole session. A datagram may repeat earlier packets in any order; only their numbers decide.
struct JackTripReceiveSequencer {
    private var numbers = ExternalConnectorSequenceState()
    private var redundancyRecovered = 0
    /// Datagrams of the EMPTY header mode, whose packets have no numbers.
    private var unnumberedCount = 0

    var expectedBlockCount: Int { numbers.expectedCount + unnumberedCount }

    var analysis: JackTripReceiveAnalysis {
        JackTripReceiveAnalysis(
            missing: numbers.lostCount,
            duplicates: numbers.duplicateCount,
            outOfOrder: numbers.outOfOrderCount,
            redundancyRecovered: redundancyRecovered
        )
    }

    mutating func startNumbering() {
        numbers.startNumbering()
    }

    /// An earlier packet of the datagram is played only when no block with its number or a later one has
    /// arrived; the newest one counts for loss, order and duplicates.
    mutating func blocksToPlay(
        _ datagram: JackTripCompatibilityDatagram,
        nowNanoseconds: UInt64? = nil
    ) -> [JackTripAudioPacket] {
        guard let first = datagram.packets.first else { return [] }
        guard datagram.headerMode != .empty else {
            unnumberedCount += 1
            return [first]
        }
        let offset = { (packet: JackTripAudioPacket) in
            Int16(bitPattern: packet.header.sequenceNumber &- first.header.sequenceNumber)
        }
        let oldestFirst = datagram.packets.sorted { offset($0) < offset($1) }
        var blocks: [JackTripAudioPacket] = []
        for (index, packet) in oldestFirst.enumerated() {
            let number = packet.header.sequenceNumber
            let isNewest = index == oldestFirst.count - 1
            // The same number twice in one datagram counts once.
            guard isNewest || number != oldestFirst[index + 1].header.sequenceNumber else { continue }
            let timing = nowNanoseconds.map {
                ExternalConnectorSequenceState.Timing(
                    nowNanoseconds: $0,
                    frames: Int(packet.header.bufferSizeSamples),
                    sampleRateHertz: packet.header.sampleRate.hertz
                )
            }
            guard isNewest || numbers.isAhead(number, timing: timing) else { continue }
            guard numbers.record(number, timing: timing) else { continue }
            if !isNewest { redundancyRecovered += 1 }
            blocks.append(packet)
        }
        return blocks
    }
}

extension JackTripCompatibilityRunner {
    static func learnedPeer(
        from datagrams: [JackTripCompatibilityDatagram]
    ) -> (host: String?, port: UInt16?) {
        for datagram in datagrams {
            if datagram.sourceHost != nil || datagram.sourcePort != nil {
                return (datagram.sourceHost, datagram.sourcePort)
            }
        }
        return (nil, nil)
    }
}
