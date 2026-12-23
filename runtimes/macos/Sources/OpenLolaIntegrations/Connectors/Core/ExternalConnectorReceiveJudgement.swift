// Judges a receiving run that is bounded by its duration: whether it worked at all, and how much failed.

/// Such a run has no datagram count to reach. It fails when nothing arrived, when one of its streams
/// brought nothing usable, or when more than 5 % of the audio blocks or of the video frames failed.
enum ExternalConnectorReceiveJudgement {
    static let failedPercentLimit = 5
    /// A shorter run is judged as this long, so that one burst of 100 ms stays within the limit.
    static let minimumAudioSampleSeconds = 2
    /// Also the floor for audio blocks, so that one failure in a very short run is not the whole limit.
    static let minimumSampleCount = 40

    /// The blocks or frames of one stream: those that should have arrived, and those that could be used.
    struct Stream: Equatable, Sendable {
        var unit: String
        var expected: Int
        var usable: Int
        var minimumSample = ExternalConnectorReceiveJudgement.minimumSampleCount

        var failed: Int { max(0, expected - usable) }

        /// Failed out of `max(expected, minimumSample)` is more than the limit.
        var exceedsLimit: Bool {
            // The same as failed * 100 > limit * sample, without the product.
            failed > max(expected, minimumSample) / (100 / ExternalConnectorReceiveJudgement.failedPercentLimit)
        }
    }

    /// The decoded blocks, reduced by the share of output blocks that the playout refused.
    static func usableBlocks(decoded: Int, queued: Int, dropped: Int) -> Int {
        guard dropped > 0 else { return decoded }
        return Int(Double(decoded) * Double(max(0, queued)) / (Double(max(0, queued)) + Double(dropped)))
    }

    static func minimumAudioSample(_ configuration: ExternalConnectorSessionConfiguration) -> Int {
        let rate = min(max(0, configuration.sampleRateHertz), 1_000_000)
        return max(minimumSampleCount, minimumAudioSampleSeconds * rate / max(1, configuration.framesPerPacket))
    }

    /// Empty for a session that worked. A stopped session has not failed to receive.
    static func errors(
        connector: String,
        durationSeconds: Int,
        receivedDatagramCount: Int,
        refusals: ExternalConnectorRefusals,
        streams: [Stream],
        stopped: Bool
    ) -> [String] {
        let refused = "\(refusals.total) refused"
            + (refusals.mostFrequentReason.map { ", most often: \($0)" } ?? "")
        guard receivedDatagramCount > 0 else {
            return stopped ? [] : [
                "no \(connector) media datagrams were received in \(durationSeconds) s (\(refused))"
            ]
        }
        if streams.allSatisfy({ $0.usable == 0 }), !stopped {
            return [
                "nothing usable was decoded from \(receivedDatagramCount) \(connector) media datagrams (\(refused))"
            ]
        }
        return streams.compactMap { stream in
            if stream.usable == 0, !stopped {
                return "\(connector) receive: no usable \(stream.unit) (\(stream.failed) failed; \(refused))"
            }
            guard stream.exceedsLimit else { return nil }
            return "\(connector) receive: \(stream.failed) of \(stream.expected) \(stream.unit) were lost or could "
                + "not be used (more than \(failedPercentLimit) %)"
        }
    }
}
