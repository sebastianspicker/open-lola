import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Defines JackTrip topology, hub-patch, and authentication options so launch parsing and handshake code share compatibility rules.
import Foundation

/// Defines the values accepted for JackTrip advanced mode codec.
public enum JackTripAdvancedModeCodec {
    public static func encodeOpusExtensionPacket(
        encodedOpusPayload: Data,
        sequenceNumber: UInt16,
        timestampMicroseconds: UInt64,
        channels: UInt8
    ) throws -> JackTripAudioPacket {
        try JackTripDefaultHeader(
            timestampMicroseconds: timestampMicroseconds,
            sequenceNumber: sequenceNumber,
            bufferSizeSamples: UInt16(OpusCELTLowDelayConstants.frameCount),
            sampleRate: try JackTripSampleRate(hertz: OpusCELTLowDelayConstants.sampleRateHertz),
            bitResolution: .bit32,
            incomingChannelsFromNetwork: channels,
            outgoingChannelsToNetwork: channels
        ).validate()
        guard !encodedOpusPayload.isEmpty,
              encodedOpusPayload.count <= OpusCELTLowDelayConstants.maxEncodedByteCount else {
            throw JackTripCompatibilityError.payloadLengthMismatch(
                expected: OpusCELTLowDelayConstants.maxEncodedByteCount,
                actual: encodedOpusPayload.count
            )
        }
        let expectedPayloadByteCount = OpusCELTLowDelayConstants.frameCount
            * Int(channels)
            * JackTripBitResolution.bit32.bytesPerSample
        var payload = Data([0x4f, 0x50, 0x55, 0x53])
        appendJackTripUInt16LE(UInt16(encodedOpusPayload.count), to: &payload)
        payload.append(encodedOpusPayload)
        if payload.count > expectedPayloadByteCount {
            throw JackTripCompatibilityError.payloadLengthMismatch(
                expected: expectedPayloadByteCount,
                actual: payload.count
            )
        }
        payload.append(Data(repeating: 0, count: expectedPayloadByteCount - payload.count))
        return try JackTripAudioPacket(
            header: JackTripDefaultHeader(
                timestampMicroseconds: timestampMicroseconds,
                sequenceNumber: sequenceNumber,
                bufferSizeSamples: UInt16(OpusCELTLowDelayConstants.frameCount),
                sampleRate: try JackTripSampleRate(hertz: OpusCELTLowDelayConstants.sampleRateHertz),
                bitResolution: .bit32,
                incomingChannelsFromNetwork: channels,
                outgoingChannelsToNetwork: channels
            ),
            planarAudioPayload: payload
        )
    }

    public static func decodeOpusExtensionPayload(_ packet: JackTripAudioPacket) throws -> Data {
        let bytes = [UInt8](packet.planarAudioPayload)
        guard bytes.count >= 6, bytes[0..<4] == [0x4f, 0x50, 0x55, 0x53] else {
            throw JackTripCompatibilityError.unsupportedMode("jacktrip-opus-extension-magic")
        }
        let byteCount = Int(readJackTripUInt16LE(bytes, offset: 4))
        guard bytes.count >= 6 + byteCount else {
            throw JackTripCompatibilityError.payloadLengthMismatch(
                expected: byteCount,
                actual: max(0, bytes.count - 6)
            )
        }
        return Data(bytes[6..<6 + byteCount])
    }

}
