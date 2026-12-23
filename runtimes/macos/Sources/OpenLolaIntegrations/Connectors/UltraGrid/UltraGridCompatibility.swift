import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Implements UltraGridCompatibility interoperability behavior, isolating peer-specific compatibility rules from generic transport.
import Darwin
import Foundation

/// Defines failures reported when UltraGrid compatibility error cannot continue.
public enum UltraGridCompatibilityError: Error, Equatable, Sendable {
    case unsupportedPayloadType(UInt8)
    case unsupportedMode(String)
    case truncatedPayload(byteCount: Int)
    case invalidFragment(index: UInt16, count: UInt16)
    case invalidPayloadLength(expected: Int, actual: Int)
    case invalidField(String, Int)
    case reassemblyIncomplete(missing: [UInt16])
    case receiveTimeout(expected: Int, actual: Int)
}

private let ultraGridRGB24FourCC = UltraGridFourCC(rawValue: 0x5247_4233)
private let ultraGridRGBAFourCC = UltraGridFourCC(rawValue: 0x5247_4241)

struct UltraGridReassembledRawVideoFrame: Sendable {
    let header: UltraGridVideoPayloadHeader
    let sequenceNumber: UInt16
    let timestamp: UInt32
    let payload: Data
}

func ultraGridRawVideoFourCC(bitsPerPixel: Int) throws -> UltraGridFourCC {
    switch bitsPerPixel {
    case 8, 24:
        return ultraGridRGB24FourCC
    case 32:
        return ultraGridRGBAFourCC
    default:
        throw UltraGridCompatibilityError.unsupportedMode("raw-video-\(bitsPerPixel)bpp")
    }
}

func ultraGridRawVideoWireFrame(
    sourcePayload: Data,
    width: Int,
    height: Int,
    bitsPerPixel: Int
) throws -> Data {
    let layout = try ultraGridRawVideoWireLayout(bitsPerPixel: bitsPerPixel)
    let pixelCount = try ultraGridRawVideoPixelCount(width: width, height: height)
    let sourceByteCount = try ultraGridRawVideoByteCount(
        pixelCount: pixelCount,
        bytesPerPixel: layout.sourceBytesPerPixel
    )
    guard sourcePayload.count == sourceByteCount else {
        throw UltraGridCompatibilityError.invalidPayloadLength(
            expected: sourceByteCount,
            actual: sourcePayload.count
        )
    }
    let wireByteCount = try ultraGridRawVideoByteCount(
        pixelCount: pixelCount,
        bytesPerPixel: layout.wireBytesPerPixel
    )
    guard wireByteCount <= UltraGridCompatibility.maximumRawVideoFrameBytes else {
        throw UltraGridCompatibilityError.invalidField("video.payloadByteCount", wireByteCount)
    }
    guard layout.sourceBytesPerPixel != layout.wireBytesPerPixel else {
        return sourcePayload
    }
    var wirePayload = Data()
    wirePayload.reserveCapacity(wireByteCount)
    for sample in sourcePayload {
        wirePayload.append(sample)
        wirePayload.append(sample)
        wirePayload.append(sample)
    }
    return wirePayload
}

func ultraGridRawVideoWireFrameByteCount(
    width: Int,
    height: Int,
    bitsPerPixel: Int
) throws -> Int {
    let layout = try ultraGridRawVideoWireLayout(bitsPerPixel: bitsPerPixel)
    let pixelCount = try ultraGridRawVideoPixelCount(width: width, height: height)
    let byteCount = try ultraGridRawVideoByteCount(
        pixelCount: pixelCount,
        bytesPerPixel: layout.wireBytesPerPixel
    )
    guard byteCount <= UltraGridCompatibility.maximumRawVideoFrameBytes else {
        throw UltraGridCompatibilityError.invalidField("video.payloadByteCount", byteCount)
    }
    return byteCount
}

func ultraGridRawVideoSourceFrameByteCount(
    width: Int,
    height: Int,
    bitsPerPixel: Int
) throws -> Int {
    let layout = try ultraGridRawVideoWireLayout(bitsPerPixel: bitsPerPixel)
    let pixelCount = try ultraGridRawVideoPixelCount(width: width, height: height)
    let sourceByteCount = try ultraGridRawVideoByteCount(
        pixelCount: pixelCount,
        bytesPerPixel: layout.sourceBytesPerPixel
    )
    _ = try ultraGridRawVideoWireFrameByteCount(
        width: width,
        height: height,
        bitsPerPixel: bitsPerPixel
    )
    return sourceByteCount
}

private func ultraGridRawVideoWireLayout(bitsPerPixel: Int) throws -> (
    sourceBytesPerPixel: Int,
    wireBytesPerPixel: Int
) {
    switch bitsPerPixel {
    case 8:
        return (1, 3)
    case 24:
        return (3, 3)
    case 32:
        return (4, 4)
    default:
        throw UltraGridCompatibilityError.unsupportedMode("raw-video-\(bitsPerPixel)bpp")
    }
}

private func ultraGridRawVideoPixelCount(width: Int, height: Int) throws -> Int {
    try validateUltraGridPositive(width, "video.width")
    try validateUltraGridPositive(height, "video.height")
    let result = width.multipliedReportingOverflow(by: height)
    guard !result.overflow else {
        throw UltraGridCompatibilityError.invalidField("video.geometry", Int.max)
    }
    return result.partialValue
}

private func ultraGridRawVideoByteCount(pixelCount: Int, bytesPerPixel: Int) throws -> Int {
    let result = pixelCount.multipliedReportingOverflow(by: bytesPerPixel)
    guard !result.overflow else {
        throw UltraGridCompatibilityError.invalidField("video.payloadByteCount", Int.max)
    }
    return result.partialValue
}

/// Defines UltraGrid static payload types, clean-room evidence boundaries, and unsupported modes.
public enum UltraGridCompatibility {
    public static let audioPayloadType = UltraGridCompatibilityPayloadType.audio.rawValue
    public static let videoPayloadType = UltraGridCompatibilityPayloadType.video.rawValue
    public static let encryptedVideoPayloadType: UInt8 = 24
    public static let encryptedAudioPayloadType: UInt8 = 25
    public static let fecPayloadType: UInt8 = 22
    public static let videoClockRateHertz = 90_000
    static let maximumRawVideoFrameBytes = 64 * 1_024 * 1_024
    public static let evidenceBoundary = "Swift-native clean-room RTP/MVTP packetization from public UltraGrid "
        + "packet type and RTP payload references. Real UltraGrid interoperability remains PARTIAL "
        + "until measured peer capture evidence exists."
    public static let unsupportedModes: [String] = []

    public static func audioPacket(_ request: UltraGridAudioPacketRequest) throws -> RTPPacket {
        try validateUltraGridPositive(request.channels, "audio.channels")
        try validateUltraGridPositive(request.framesPerPacket, "audio.framesPerPacket")
        let payload = try UltraGridAudioPayload(
            header: UltraGridAudioPayloadHeader(
                substreamID: try uint16(request.channels, "audio.channels"),
                bufferNumber: UInt32(request.sequenceNumber),
                payloadOffset: 0,
                payloadByteCount: UInt32(request.pcmPayload.count),
                quantizationBits: 16,
                sampleRateHertz: try uint32(request.sampleRateHertz, "audio.sampleRateHertz")
            ),
            pcmPayload: request.pcmPayload
        ).encoded()
        return RTPPacket(
            header: RTPPacketHeader(
                payloadType: request.payloadType,
                marker: false,
                sequenceNumber: request.sequenceNumber,
                timestamp: request.timestamp,
                ssrc: request.ssrc
            ),
            payload: payload
        )
    }

    public static func decode(
        _ packet: RTPPacket,
        registry: UltraGridRTPPayloadRegistry = .default,
        encryptionConfiguration: UltraGridEncryptionConfiguration? = nil
    ) throws -> UltraGridCompatibilityDatagram {
        try UltraGridRTPPacketCodec.decode(
            packet,
            registry: registry,
            encryptionConfiguration: encryptionConfiguration
        )
    }

    public static func encryptedAudioPacket(
        _ packet: RTPPacket,
        configuration: UltraGridEncryptionConfiguration,
        // swiftlint:disable:next identifier_name
        iv: Data? = nil
    ) throws -> RTPPacket {
        try encryptedAudioPacket(packet, cipher: UltraGridMediaCipher(configuration), iv: iv)
    }

    public static func encryptedVideoPacket(
        _ packet: RTPPacket,
        configuration: UltraGridEncryptionConfiguration,
        // swiftlint:disable:next identifier_name
        iv: Data? = nil
    ) throws -> RTPPacket {
        try encryptedVideoPacket(packet, cipher: UltraGridMediaCipher(configuration), iv: iv)
    }

    static func encryptedAudioPacket(
        _ packet: RTPPacket,
        cipher: UltraGridMediaCipher,
        // swiftlint:disable:next identifier_name
        iv: Data? = nil
    ) throws -> RTPPacket {
        try encryptedPacket(
            packet,
            encryptedPayloadType: encryptedAudioPayloadType,
            mediaHeaderByteCount: UltraGridAudioPayloadHeader.byteCount,
            cipher: cipher,
            iv: iv
        )
    }

    static func encryptedVideoPacket(
        _ packet: RTPPacket,
        cipher: UltraGridMediaCipher,
        // swiftlint:disable:next identifier_name
        iv: Data? = nil
    ) throws -> RTPPacket {
        try encryptedPacket(
            packet,
            encryptedPayloadType: encryptedVideoPayloadType,
            mediaHeaderByteCount: UltraGridVideoPayloadHeader.byteCount,
            cipher: cipher,
            iv: iv
        )
    }

    private static func encryptedPacket(
        _ input: RTPPacket,
        encryptedPayloadType: UInt8,
        mediaHeaderByteCount: Int,
        cipher: UltraGridMediaCipher,
        // swiftlint:disable:next identifier_name
        iv: Data?
    ) throws -> RTPPacket {
        var packet = input
        packet.payload = Data(input.payload) // rebase so a slice with a non-zero startIndex indexes from 0
        guard packet.payload.count >= mediaHeaderByteCount else {
            throw UltraGridCompatibilityError.truncatedPayload(byteCount: packet.payload.count)
        }
        let mediaHeader = packet.payload[..<mediaHeaderByteCount]
        let plaintext = packet.payload[mediaHeaderByteCount..<packet.payload.count]
        let ciphertext = try cipher.seal(plaintext, mediaHeader, iv)
        var payload = Data(mediaHeader)
        payload.append(UltraGridCryptoPayloadHeader().encoded())
        payload.append(ciphertext)
        return RTPPacket(
            header: RTPPacketHeader(
                payloadType: encryptedPayloadType,
                marker: packet.header.marker,
                sequenceNumber: packet.header.sequenceNumber,
                timestamp: packet.header.timestamp,
                ssrc: packet.header.ssrc
            ),
            payload: payload
        )
    }

    public static func fecParityPacket(
        protecting packets: [RTPPacket],
        sequenceNumber: UInt16,
        timestamp: UInt32,
        ssrc: UInt32
    ) throws -> RTPPacket {
        try UltraGridFECRecovery.parityPacket(
            protecting: packets,
            sequenceNumber: sequenceNumber,
            timestamp: timestamp,
            ssrc: ssrc
        )
    }

    public static func recoverVideoFragments(from packets: [RTPPacket]) throws -> [UltraGridVideoRawFragmentPayload] {
        try UltraGridFECRecovery.recoverVideoFragments(from: packets.map(UltraGridVideoPacket.init))
    }

    public static func reassembleVideoFrame(_ fragments: [UltraGridVideoRawFragmentPayload]) throws -> Data {
        try reassembleRawVideoFrame(fragments).payload
    }

    /// The reassembled `payload` under the header and number of the frame's first raw packet.
    static func receivedVideoFrame(
        _ payload: Data,
        from packets: [UltraGridVideoPacket]
    ) throws -> UltraGridReassembledRawVideoFrame {
        // Told by what was decoded: `--ultragrid-video-payload-type` may give raw video another number.
        guard let first = packets.first(where: { $0.fragment != nil }), let header = first.fragment?.header else {
            throw UltraGridCompatibilityError.reassemblyIncomplete(missing: [0])
        }
        return UltraGridReassembledRawVideoFrame(
            header: header,
            sequenceNumber: first.rtp.header.sequenceNumber,
            timestamp: first.rtp.header.timestamp,
            payload: payload
        )
    }

    private static func reassembleRawVideoFrame(
        _ fragments: [UltraGridVideoRawFragmentPayload]
    ) throws -> (header: UltraGridVideoPayloadHeader, payload: Data) {
        guard let first = fragments.first else {
            throw UltraGridCompatibilityError.reassemblyIncomplete(missing: [0])
        }
        let frameByteCount = Int(first.framePayloadByteCount)
        try validateRawVideoFrameLayout(first.header, frameByteCount: frameByteCount)
        var byOffset: [Int: UltraGridVideoRawFragmentPayload] = [:]
        for fragment in fragments {
            guard fragment.frameID == first.frameID,
                  fragment.framePayloadByteCount == first.framePayloadByteCount,
                  fragment.header.substreamID == first.header.substreamID,
                  fragment.header.width == first.header.width,
                  fragment.header.height == first.header.height,
                  fragment.header.fourCC == first.header.fourCC,
                  fragment.header.interlace == first.header.interlace,
                  fragment.header.frameRateNumerator == first.header.frameRateNumerator,
                  fragment.header.frameRateDenominator == first.header.frameRateDenominator,
                  fragment.header.fd == first.header.fd,
                  fragment.header.fi == first.header.fi else {
                throw UltraGridCompatibilityError.unsupportedMode("mixed-video-fragments")
            }
            byOffset[Int(fragment.payloadOffset)] = fragment
        }
        var output = Data(count: frameByteCount)
        var cursor = 0
        for start in byOffset.keys.sorted() {
            guard start == cursor, let fragment = byOffset[start] else {
                throw UltraGridCompatibilityError.reassemblyIncomplete(missing: [UInt16(clamping: cursor)])
            }
            output.replaceSubrange(start..<start + fragment.fragmentPayload.count, with: fragment.fragmentPayload)
            cursor += fragment.fragmentPayload.count
        }
        guard cursor == frameByteCount else {
            throw UltraGridCompatibilityError.reassemblyIncomplete(missing: [UInt16(clamping: cursor)])
        }
        return (first.header, output)
    }

    private static func validateRawVideoFrameLayout(
        _ header: UltraGridVideoPayloadHeader,
        frameByteCount: Int
    ) throws {
        guard frameByteCount <= maximumRawVideoFrameBytes else {
            throw UltraGridCompatibilityError.invalidField("video.payloadByteCount", frameByteCount)
        }
        let bytesPerPixel: Int
        switch header.fourCC.rawValue {
        case ultraGridRGBAFourCC.rawValue: bytesPerPixel = 4
        case ultraGridRGB24FourCC.rawValue: bytesPerPixel = 3
        default: throw UltraGridCompatibilityError.unsupportedMode("raw-video-fourcc-\(header.fourCC.rawValue)")
        }
        let pixels = Int(header.width).multipliedReportingOverflow(by: Int(header.height))
        guard !pixels.overflow else {
            throw UltraGridCompatibilityError.invalidField("video.geometry", Int.max)
        }
        let expected = pixels.partialValue.multipliedReportingOverflow(by: bytesPerPixel)
        guard !expected.overflow else {
            throw UltraGridCompatibilityError.invalidField("video.payloadByteCount", frameByteCount)
        }
        guard frameByteCount == expected.partialValue else {
            throw UltraGridCompatibilityError.invalidPayloadLength(
                expected: expected.partialValue,
                actual: frameByteCount
            )
        }
    }
}
