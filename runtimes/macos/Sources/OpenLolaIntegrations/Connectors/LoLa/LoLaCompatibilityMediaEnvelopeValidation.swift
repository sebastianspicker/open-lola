import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Validates LoLaCompatibilityMediaEnvelopeValidation acceptance rules, keeping failure policy close to its contract rather than the runtime path.
import Foundation

enum LoLaCompatibilityMediaEnvelopeValidation {
    static func validateReceivedWireEnvelopes(
        _ encodedFrames: [Data],
        configuration: ExternalConnectorSessionConfiguration
    ) throws {
        for encodedFrame in encodedFrames {
            let wireFrame = try LoLaCompatibilityWireFrame.decode(encodedFrame)
            try validateMediaPorts(wireFrame, configuration: configuration)
        }
    }

    /// Validates every datagram's grammar and summarizes frame completeness.
    ///
    /// Grammar faults still throw. Frame-level incompleteness does not: on a
    /// live UDP link a lost fragment, a fragment that arrives before its
    /// prelude, or a frame cut off at the evidence boundary are ordinary
    /// observations, so they are counted and reported instead of failing the
    /// whole session.
    ///
    /// With `countingMalformed`, which live sessions use, a grammar fault is counted instead of thrown.
    @discardableResult
    static func validateReceivedFrames(
        _ encodedFrames: [Data],
        configuration: ExternalConnectorSessionConfiguration,
        countingMalformed: Bool = false
    ) throws -> LoLaReceivedMediaValidationSummary {
        let expectedAudioPayloadByteCount = try LoLaCompatibilityMediaModel.audioPayloadByteCount(
            channels: configuration.channels
        )
        var videoPreludes: [UInt32: LoLaCompatibilityVideoPrelude] = [:]
        var videoFragments: [UInt32: [LoLaCompatibilityNormalFragment]] = [:]
        var summary = LoLaReceivedMediaValidationSummary()

        for encodedFrame in encodedFrames {
            do {
                let wireFrame = try LoLaCompatibilityWireFrame.decode(encodedFrame)
                try validateMediaPorts(wireFrame, configuration: configuration)
                let mediaPacket = try LoLaCompatibilityMediaCodec.decode(wireFrame.payload)
                let stream = receivedStream(for: mediaPacket, wireFrame: wireFrame, configuration: configuration)
                try validateStreamPort(stream, wireFrame: wireFrame, configuration: configuration)
                switch stream {
                case .audio:
                    try validateAudioDatagram(wireFrame.payload, expectedPayloadByteCount: expectedAudioPayloadByteCount)
                    summary.audioDatagrams += 1
                case .video:
                    summary.videoDatagrams = (summary.videoDatagrams ?? 0) + 1
                    try validateVideoPacket(
                        mediaPacket,
                        videoPreludes: &videoPreludes,
                        videoFragments: &videoFragments,
                        summary: &summary
                    )
                }
            } catch {
                guard countingMalformed else { throw error }
                summary.malformedDatagrams += 1
            }
        }

        summary.orphanVideoFragments = videoFragments
            .filter { videoPreludes[$0.key] == nil }
            .reduce(0) { $0 + $1.value.count }
        for prelude in videoPreludes.values {
            do {
                _ = try LoLaCompatibilityMediaCodec.reassemble(
                    prelude: prelude,
                    fragments: videoFragments[prelude.frameID] ?? []
                )
                summary.completeVideoFrames += 1
            } catch LoLaCompatibilityMediaCodecError.missingFragment {
                summary.incompleteVideoFrames += 1
            } catch LoLaCompatibilityMediaCodecError.duplicateFragment {
                summary.incompleteVideoFrames += 1
            } catch {
                guard countingMalformed else { throw error }
                summary.incompleteVideoFrames += 1
                summary.malformedDatagrams += 1
            }
        }
        summary.keptAudioDatagrams = summary.audioDatagrams
        return summary
    }

    private static func validateVideoPacket(
        _ mediaPacket: LoLaCompatibilityDecodedMediaPacket,
        videoPreludes: inout [UInt32: LoLaCompatibilityVideoPrelude],
        videoFragments: inout [UInt32: [LoLaCompatibilityNormalFragment]],
        summary: inout LoLaReceivedMediaValidationSummary
    ) throws {
        if let prelude = mediaPacket.videoPrelude {
            if videoPreludes[prelude.frameID] != nil {
                summary.duplicateVideoPreludes += 1
            }
            videoPreludes[prelude.frameID] = prelude
        } else if let fragment = mediaPacket.normalFragment {
            videoFragments[fragment.header.frameID, default: []].append(fragment)
        } else {
            throw LoLaCompatibilityMediaCodecError.invalidFragmentMagic
        }
    }

    private static func receivedStream(
        for packet: LoLaCompatibilityDecodedMediaPacket,
        wireFrame: LoLaCompatibilityWireFrame,
        configuration: ExternalConnectorSessionConfiguration
    ) -> LoLaCompatibilityMediaStream {
        let ports = Set([wireFrame.sourcePort, wireFrame.destinationPort])
        return packet.kind == .videoPrelude || ports.contains(configuration.videoPort) ? .video : .audio
    }

    private static func validateMediaPorts(
        _ wireFrame: LoLaCompatibilityWireFrame,
        configuration: ExternalConnectorSessionConfiguration
    ) throws {
        guard wireFrame.destinationPort == configuration.audioPort
            || wireFrame.destinationPort == configuration.videoPort else {
            throw LoLaCompatibilityMediaCodecError.unexpectedMediaPort(wireFrame.destinationPort)
        }
    }

    private static func validateStreamPort(
        _ stream: LoLaCompatibilityMediaStream,
        wireFrame: LoLaCompatibilityWireFrame,
        configuration: ExternalConnectorSessionConfiguration
    ) throws {
        let expectedPort = stream == .audio ? configuration.audioPort : configuration.videoPort
        guard wireFrame.destinationPort == expectedPort else {
            throw LoLaCompatibilityMediaCodecError.mediaStreamPortMismatch(
                stream: stream,
                expected: expectedPort,
                actual: wireFrame.destinationPort
            )
        }
    }

    private static func validateAudioDatagram(
        _ payload: Data,
        expectedPayloadByteCount: Int
    ) throws {
        let body = try LoLaCompatibilityMediaCodec.decodeAudioDatagram(payload)
        try LoLaCompatibilityMediaCodec.validateAudioPayloadByteCount(
            body.payloadLength,
            channels: expectedPayloadByteCount / LoLaCompatibilityMediaModel.defaultAudioPayloadBytesPerChannel
        )
    }
}

/// Frame-level completeness observed across one set of validated datagrams.
public struct LoLaReceivedMediaValidationSummary: Codable, Equatable, Sendable {
    /// In a live session, every audio datagram that was received, not only the kept ones.
    public var audioDatagrams = 0
    /// Like `audioDatagrams`, for video. Absent in older reports.
    public var videoDatagrams: Int?
    /// The audio datagrams that were kept and validated. Absent in older reports.
    public var keptAudioDatagrams: Int?
    public var completeVideoFrames = 0
    public var incompleteVideoFrames = 0
    public var orphanVideoFragments = 0
    public var duplicateVideoPreludes = 0
    /// Datagrams that failed a grammar check of a live session.
    public var malformedDatagrams = 0

    var note: String {
        "Validated \(keptAudioDatagrams ?? audioDatagrams) audio datagram(s); video frames complete \(completeVideoFrames), "
            + "incomplete \(incompleteVideoFrames), fragments without prelude \(orphanVideoFragments), "
            + "duplicate preludes \(duplicateVideoPreludes)."
            + (malformedDatagrams > 0 ? " Unusable datagrams \(malformedDatagrams)." : "")
    }
}
