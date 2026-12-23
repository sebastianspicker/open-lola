import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Encodes and decodes UltraGrid RTP headers, extensions, payloads, and sequence metadata.
import Foundation

/// A packet that decoded: the datagram with its payload in the clear, and the parsed media. Neither `audio`
/// nor `video` for JPEG and H.264, which nothing here plays or assembles.
struct UltraGridDecodedPacket {
    var datagram: UltraGridCompatibilityDatagram
    var audio: UltraGridAudioPayload?
    var video: UltraGridVideoPacket?

    init(
        stream: LoLaCompatibilityMediaStream,
        rtp: RTPPacket,
        audio: UltraGridAudioPayload? = nil,
        video: UltraGridVideoPacket.Content? = nil
    ) {
        datagram = UltraGridCompatibilityDatagram(stream: stream, destinationPort: 0, rtp: rtp)
        self.audio = audio
        self.video = video.map { UltraGridVideoPacket(rtp: rtp, content: $0) }
    }
}

/// Defines the values accepted for UltraGrid RTP packet codec.
public enum UltraGridRTPPacketCodec {
    private static let staticPayloadClassifications: [UInt8: UltraGridRTPPayloadClassification] = [
        22: .videoFEC,
        24: .videoEncrypted,
        25: .audioEncrypted,
        26: .videoJPEG
    ]

    private static let unsupportedStaticPayloadModes: [UInt8: String] = [
        0: "g711-pcmu",
        8: "g711-pcma",
        14: "mpa",
        27: "fec-video-rs",
        29: "encrypted-video-fec",
        30: "encrypted-video-fec",
        35: "fec-audio-rs",
        36: "encrypted-audio-fec"
    ]

    public static func classification(
        for payloadType: UInt8,
        registry: UltraGridRTPPayloadRegistry = .default
    ) throws -> UltraGridRTPPayloadClassification {
        if let codec = registry.codec(for: payloadType) {
            return try classification(for: codec)
        }
        if let classification = staticPayloadClassifications[payloadType] {
            return classification
        }
        if let unsupportedMode = unsupportedStaticPayloadModes[payloadType] {
            throw UltraGridCompatibilityError.unsupportedMode(unsupportedMode)
        }
        if (96...127).contains(payloadType) {
            throw UltraGridCompatibilityError.unsupportedMode("dynamic-rtp-unmapped-\(payloadType)")
        }
        throw UltraGridCompatibilityError.unsupportedPayloadType(payloadType)
    }

    static let plaintextMode = "plaintext-media-with-encryption"

    /// With an `encryptionConfiguration`, only encrypted media decodes.
    public static func decode(
        _ packet: RTPPacket,
        registry: UltraGridRTPPayloadRegistry = .default,
        encryptionConfiguration: UltraGridEncryptionConfiguration? = nil
    ) throws -> UltraGridCompatibilityDatagram {
        try decodePacket(packet, registry: registry, cipher: encryptionConfiguration.map(UltraGridMediaCipher.init))
            .datagram
    }

    /// `decode`, keeping what was parsed so that a receiver does not decrypt or parse the packet again.
    static func decodePacket(
        _ packet: RTPPacket,
        registry: UltraGridRTPPayloadRegistry,
        cipher: UltraGridMediaCipher?
    ) throws -> UltraGridDecodedPacket {
        let classification = try classification(for: packet.header.payloadType, registry: registry)
        if cipher != nil, classification != .audioEncrypted, classification != .videoEncrypted {
            throw UltraGridCompatibilityError.unsupportedMode(plaintextMode)
        }
        switch classification {
        case .audioPCM:
            return try decodedAudio(packet)
        case .audioEncrypted:
            return try decodedAudio(try decryptAudio(packet, cipher: cipher))
        case .videoRaw:
            return try decodedFragment(packet)
        case .videoFEC:
            let parity = try UltraGridFECPayload.decode(packet.payload)
            return UltraGridDecodedPacket(stream: .video, rtp: packet, video: .parity(parity))
        case .videoEncrypted:
            return try decodedFragment(try decryptVideo(packet, cipher: cipher))
        case .videoJPEG:
            _ = try UltraGridRTPJPEGPayload.decode(packet.payload)
            return UltraGridDecodedPacket(stream: .video, rtp: packet)
        case .videoH264:
            _ = try UltraGridRTPH264Payload.decode(packet.payload)
            return UltraGridDecodedPacket(stream: .video, rtp: packet)
        }
    }

    private static func decodedAudio(_ packet: RTPPacket) throws -> UltraGridDecodedPacket {
        let audio = try UltraGridAudioPayload.decode(packet.payload)
        return UltraGridDecodedPacket(stream: .audio, rtp: packet, audio: audio)
    }

    private static func decodedFragment(_ packet: RTPPacket) throws -> UltraGridDecodedPacket {
        let fragment = try UltraGridVideoRawFragmentPayload.decode(packet.payload)
        return UltraGridDecodedPacket(stream: .video, rtp: packet, video: .fragment(fragment))
    }

    private static func decryptAudio(
        _ packet: RTPPacket,
        cipher: UltraGridMediaCipher?
    ) throws -> RTPPacket {
        guard let cipher else {
            throw UltraGridCompatibilityError.unsupportedMode("encrypted-audio-missing-key")
        }
        let payload = try decryptedPayload(
            packet.payload,
            mediaHeaderByteCount: UltraGridAudioPayloadHeader.byteCount,
            cipher: cipher
        )
        return RTPPacket(
            header: RTPPacketHeader(
                payloadType: UltraGridCompatibility.audioPayloadType,
                marker: packet.header.marker,
                sequenceNumber: packet.header.sequenceNumber,
                timestamp: packet.header.timestamp,
                ssrc: packet.header.ssrc
            ),
            payload: payload
        )
    }

    private static func decryptVideo(
        _ packet: RTPPacket,
        cipher: UltraGridMediaCipher?
    ) throws -> RTPPacket {
        guard let cipher else {
            throw UltraGridCompatibilityError.unsupportedMode("encrypted-video-missing-key")
        }
        let payload = try decryptedPayload(
            packet.payload,
            mediaHeaderByteCount: UltraGridVideoPayloadHeader.byteCount,
            cipher: cipher
        )
        return RTPPacket(
            header: RTPPacketHeader(
                payloadType: UltraGridCompatibility.videoPayloadType,
                marker: packet.header.marker,
                sequenceNumber: packet.header.sequenceNumber,
                timestamp: packet.header.timestamp,
                ssrc: packet.header.ssrc
            ),
            payload: payload
        )
    }

    private static func decryptedPayload(
        _ input: Data,
        mediaHeaderByteCount: Int,
        cipher: UltraGridMediaCipher
    ) throws -> Data {
        let payload = Data(input) // rebase so a slice with a non-zero startIndex indexes from 0
        let minimum = mediaHeaderByteCount
            + UltraGridCryptoPayloadHeader.byteCount
            + UltraGridOpenSSLEncryption.lengthByteCount
            + UltraGridOpenSSLEncryption.ivByteCount
            + UltraGridOpenSSLEncryption.gcmTagByteCount
        guard payload.count >= minimum else {
            throw UltraGridCompatibilityError.truncatedPayload(byteCount: payload.count)
        }
        let mediaHeader = payload[..<mediaHeaderByteCount]
        let cryptoHeaderStart = mediaHeaderByteCount
        let cryptoHeaderEnd = cryptoHeaderStart + UltraGridCryptoPayloadHeader.byteCount
        let cryptoHeader = try UltraGridCryptoPayloadHeader(bytes: payload[cryptoHeaderStart..<cryptoHeaderEnd])
        guard cryptoHeader.cipherMode == .aes128GCM else {
            throw UltraGridCompatibilityError.unsupportedMode("encryption-mode-\(cryptoHeader.cipherMode.rawValue)")
        }
        let plaintext = try cipher.open(payload[cryptoHeaderEnd..<payload.count], mediaHeader)
        var decrypted = Data(mediaHeader)
        decrypted.append(plaintext)
        return decrypted
    }

    private static func classification(
        for codec: UltraGridNegotiatedCodec
    ) throws -> UltraGridRTPPayloadClassification {
        switch codec {
        case .pcmAudio:
            return .audioPCM
        case .rawVideo:
            return .videoRaw
        case .jpeg:
            return .videoJPEG
        case .h264:
            return .videoH264
        }
    }
}
