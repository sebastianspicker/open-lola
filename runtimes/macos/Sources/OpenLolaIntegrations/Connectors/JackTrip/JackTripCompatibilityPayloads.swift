import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Builds JackTrip audio datagrams and stop-control payloads from provider frames.
import Foundation

func jackTripPayload(
    configuration: ExternalConnectorSessionConfiguration,
    interleavedLittleEndianInt16PCM interleaved: Data,
    packetIndex: Int,
    bitResolution: JackTripBitResolution,
    timestampMicroseconds: UInt64,
    opusEncoder: OpusCELTLowDelayEncoder? = nil
) throws -> Data {
    switch configuration.jackTrip.payloadEncoding {
    case .pcm:
        return try JackTripAudioPayloadCodec.planarConvertedPayload(
            interleavedLittleEndianInt16PCM: interleaved,
            channels: configuration.channels,
            frames: configuration.framesPerPacket,
            bitResolution: bitResolution
        )
    case .opusCELTLowDelay:
        let floatPCM = try jackTripFloat32PCM(
            interleavedLittleEndianInt16PCM: interleaved,
            channels: configuration.channels,
            frames: configuration.framesPerPacket
        )
        guard let opusEncoder else {
            throw ExternalConnectorSessionError.socketFailed("JackTrip Opus encoder was not initialized")
        }
        let encoded = try opusEncoder.encode(floatPCM)
        return try JackTripAdvancedModeCodec.encodeOpusExtensionPacket(
            encodedOpusPayload: encoded,
            sequenceNumber: UInt16(packetIndex & 0xffff),
            timestampMicroseconds: timestampMicroseconds,
            channels: try uint8(configuration.channels, "channels")
        ).planarAudioPayload
    }
}

/// `start` plus the time that the samples before this packet took.
func jackTripTimestampMicroseconds(
    start: UInt64,
    packetIndex: Int,
    framesPerPacket: Int,
    sampleRateHertz: Int
) -> UInt64 {
    let samples = UInt64(max(0, packetIndex)) &* UInt64(max(0, framesPerPacket))
    let rate = UInt64(max(1, sampleRateHertz))
    let wholeSeconds = (samples / rate) &* 1_000_000
    return start &+ wholeSeconds &+ (samples % rate) &* 1_000_000 / rate
}

func jackTripFloat32PCM(
    interleavedLittleEndianInt16PCM: Data,
    channels: Int,
    frames: Int
) throws -> Data {
    try JackTripAudioPayloadCodec.validateInterleavedInt16ShapeForJackTrip(
        interleavedLittleEndianInt16PCM,
        channels: channels,
        frames: frames
    )
    var output = Data()
    output.reserveCapacity(channels * frames * MemoryLayout<Float>.size)
    let bytes = [UInt8](interleavedLittleEndianInt16PCM)
    for offset in stride(from: 0, to: bytes.count, by: 2) {
        let sample = Int16(bitPattern: UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8))
        var float = Float(sample) / Float(Int16.max)
        withUnsafeBytes(of: &float) { output.append(contentsOf: $0) }
    }
    return output
}

func uint8(_ value: Int, _ field: String) throws -> UInt8 {
    guard value > 0, value <= Int(UInt8.max) else {
        throw JackTripCompatibilityError.invalidField(field, value)
    }
    return UInt8(value)
}
