import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Handles UltraGridCompatibilityMediaSinkDecoder receive-side processing, isolating input handling from compatibility and report policy.
import Foundation

enum UltraGridCompatibilityMediaSinkDecoder {
    /// With a `cipher`, only a packet of the expected encrypted type decodes.
    static func decodedRTP(
        _ packet: RTPPacket,
        encryptedPayloadType: UInt8,
        cipher: UltraGridMediaCipher?
    ) throws -> RTPPacket {
        guard packet.header.payloadType == encryptedPayloadType else {
            guard cipher == nil else {
                throw UltraGridCompatibilityError.unsupportedMode(UltraGridRTPPacketCodec.plaintextMode)
            }
            return packet
        }
        return try UltraGridRTPPacketCodec.decodePacket(packet, registry: .default, cipher: cipher).datagram.rtp
    }

    static func decodedPCM(_ audio: UltraGridAudioPayload) throws -> DecodedInterleavedPCM {
        let header = audio.header
        guard header.audioTag == UltraGridPCMAudioTag.littleEndianPCM else {
            throw UltraGridCompatibilityError.unsupportedMode("audio-tag-\(header.audioTag)")
        }
        guard header.quantizationBits == 16 else {
            throw UltraGridCompatibilityError.unsupportedMode("audio-quantization-\(header.quantizationBits)")
        }
        guard header.payloadOffset == 0 else {
            throw UltraGridCompatibilityError.unsupportedMode("audio-payload-offset-\(header.payloadOffset)")
        }
        let channels = Int(header.substreamID)
        try validateUltraGridPositive(channels, "audio.channels")
        let sampleRateHertz = Int(header.sampleRateHertz)
        try validateUltraGridPositive(sampleRateHertz, "audio.sampleRateHertz")
        let payloadByteCount = Int(header.payloadByteCount)
        guard audio.pcmPayload.count == payloadByteCount else {
            throw UltraGridCompatibilityError.invalidPayloadLength(
                expected: payloadByteCount,
                actual: audio.pcmPayload.count
            )
        }
        let bytesPerFrame = channels * MemoryLayout<Int16>.size
        guard audio.pcmPayload.count.isMultiple(of: bytesPerFrame) else {
            throw UltraGridCompatibilityError.invalidPayloadLength(
                expected: (audio.pcmPayload.count / bytesPerFrame) * bytesPerFrame,
                actual: audio.pcmPayload.count
            )
        }
        return DecodedInterleavedPCM(
            payload: audio.pcmPayload,
            sampleRateHertz: sampleRateHertz,
            channels: channels,
            representation: .int16LittleEndian
        )
    }
}
