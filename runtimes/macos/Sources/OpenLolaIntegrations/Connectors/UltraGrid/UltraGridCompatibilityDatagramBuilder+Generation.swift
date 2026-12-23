import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Keeps UltraGrid packet generation state grouped, and builds the packets of one video frame.
import Foundation

struct UltraGridDatagramGenerationContext {
    let configuration: ExternalConnectorSessionConfiguration
    let mediaProvider: any UltraGridMediaProviding
    let deadline: UltraGridRuntimeDeadline?
    let clock: (any UltraGridMonotonicClock)?
    let profile: ExternalConnectorMediaProfile
    let cipher: UltraGridMediaCipher?
    var cancellation: LoLaSessionCancellation?

    func generate(
        emitsStreamsConcurrently: Bool,
        emit: (UltraGridCompatibilityDatagram) throws -> Void
    ) throws -> String? {
        do {
            if let clock {
                return try generatePaced(clock: clock, emitsStreamsConcurrently: emitsStreamsConcurrently, emit: emit)
            }
            try generateUnpaced(emit: emit)
        } catch is ExternalConnectorSessionStopped {
            // The stop ended a wait of the media provider.
        }
        return nil
    }

    /// Asked between frames only, so that a stop leaves no half frame behind.
    private var isStopped: Bool { cancellation?.isCancelled ?? false }

    private func generateUnpaced(emit: (UltraGridCompatibilityDatagram) throws -> Void) throws {
        var nextVideoSequenceNumber: UInt16 = 0
        for packetIndex in 0..<packetCount {
            guard !deadlineHasExpired, !isStopped else { return }
            try emitAudio(packetIndex: packetIndex, emit: emit)
            nextVideoSequenceNumber = try emitVideo(
                packetIndex: packetIndex, sequenceStart: nextVideoSequenceNumber, emit: emit
            )
        }
    }

    var packetCount: Int {
        configuration.usesDurationBoundedRuntime && deadline != nil ? Int.max : configuration.mediaPacketCount
    }

    var deadlineHasExpired: Bool { deadline?.hasExpired ?? false }

    func emitAudio(
        packetIndex: Int,
        emit: (UltraGridCompatibilityDatagram) throws -> Void
    ) throws {
        guard profile.audioEnabled else { return }
        guard !deadlineHasExpired else { return }
        let datagram = try audioDatagram(packetIndex: packetIndex)
        guard !deadlineHasExpired else { return }
        try emit(datagram)
    }

    func audioDatagram(
        packetIndex: Int,
        lostBlocks: () -> Int = { 0 }
    ) throws -> UltraGridCompatibilityDatagram {
        try UltraGridCompatibilityDatagramBuilder.audioDatagram(
            packetIndex: packetIndex, configuration: configuration, mediaProvider: mediaProvider,
            cipher: cipher, deadlineNanoseconds: deadline?.deadlineNanoseconds,
            lostBlocks: lostBlocks
        )
    }

    func emitVideo(
        packetIndex: Int,
        sequenceStart: UInt16,
        emit: (UltraGridCompatibilityDatagram) throws -> Void
    ) throws -> UInt16 {
        guard profile.videoEnabled else { return sequenceStart }
        guard !deadlineHasExpired else { return sequenceStart }
        var sequence = sequenceStart
        try UltraGridVideoDatagramGenerator(context: self).emit(
            packetIndex: packetIndex, sequence: &sequence,
            waitDeadlineNanoseconds: deadline?.deadlineNanoseconds, emit: emit
        )
        return sequence
    }
}

private struct UltraGridVideoPacketRequest {
    let frame: Data
    let packetIndex: Int
    let sequenceStart: UInt16
    let fragmentIndex: Int
    let fragmentBytes: Int
    let fragmentCount: Int
}

struct UltraGridVideoDatagramGenerator {
    let context: UltraGridDatagramGenerationContext

    /// Fetches, packetizes and emits one frame. `sequence` moves past the frame's packets before the first
    /// one leaves, so a frame that fails halfway uses up its numbers. False when the session ended first.
    @discardableResult
    func emit(
        packetIndex: Int,
        sequence: inout UInt16,
        waitDeadlineNanoseconds: UInt64?,
        emit: (UltraGridCompatibilityDatagram) throws -> Void
    ) throws -> Bool {
        guard !context.deadlineHasExpired else { return false }
        let frame = try videoFrame(packetIndex: packetIndex, waitDeadlineNanoseconds: waitDeadlineNanoseconds)
        guard !context.deadlineHasExpired else { return false }
        let packets = try videoPackets(frame: frame, packetIndex: packetIndex, sequenceStart: sequence)
        let count = packets.count + (context.configuration.ultraGridFECMode == .singleParity ? 1 : 0)
        sequence &+= UInt16(truncatingIfNeeded: count)
        try self.emit(packets: packets, packetIndex: packetIndex, datagramEmitter: emit)
        return true
    }

    private func videoFrame(packetIndex: Int, waitDeadlineNanoseconds: UInt64?) throws -> Data {
        let sourceFrame = try context.mediaProvider.videoFrame(
            frameID: packetIndex, width: context.configuration.videoWidth, height: context.configuration.videoHeight,
            bitsPerPixel: context.configuration.videoBitsPerPixel, deadlineNanoseconds: waitDeadlineNanoseconds
        )
        guard !context.deadlineHasExpired else { return Data() }
        return try ultraGridRawVideoWireFrame(
            sourcePayload: sourceFrame,
            width: context.configuration.videoWidth,
            height: context.configuration.videoHeight,
            bitsPerPixel: context.configuration.videoBitsPerPixel
        )
    }

    private func videoPackets(frame: Data, packetIndex: Int, sequenceStart: UInt16) throws -> [RTPPacket] {
        let fragmentBytes = ultraGridVideoFragmentByteCount
        let fragmentCount = (frame.count + fragmentBytes - 1) / fragmentBytes
        return try (0..<fragmentCount).map { fragmentIndex in
            try videoPacket(UltraGridVideoPacketRequest(
                frame: frame, packetIndex: packetIndex, sequenceStart: sequenceStart,
                fragmentIndex: fragmentIndex, fragmentBytes: fragmentBytes, fragmentCount: fragmentCount
            ))
        }
    }

    private func videoPacket(_ request: UltraGridVideoPacketRequest) throws -> RTPPacket {
        let offset = request.fragmentIndex * request.fragmentBytes
        let end = min(request.frame.count, offset + request.fragmentBytes)
        let payload = try UltraGridVideoRawFragmentPayload(
            header: videoHeader(packetIndex: request.packetIndex, offset: offset, frameByteCount: request.frame.count),
            fragmentPayload: Data(request.frame[offset..<end])
        ).encoded()
        return RTPPacket(header: RTPPacketHeader(
            payloadType: context.configuration.ultraGridVideoPayloadType, marker: request.fragmentIndex == request.fragmentCount - 1,
            sequenceNumber: request.sequenceStart &+ UInt16(truncatingIfNeeded: request.fragmentIndex),
            timestamp: UltraGridCompatibilityDatagramBuilder.videoTimestamp(packetIndex: request.packetIndex, configuration: context.configuration),
            ssrc: 0x4F4C_5556
        ), payload: payload)
    }

    private func videoHeader(packetIndex: Int, offset: Int, frameByteCount: Int) throws -> UltraGridVideoPayloadHeader {
        UltraGridVideoPayloadHeader(
            bufferNumber: UInt32(truncatingIfNeeded: packetIndex) & UltraGridPayloadHeaderPacking.bufferNumberMask,
            payloadOffset: UInt32(offset), payloadByteCount: UInt32(frameByteCount),
            geometry: UltraGridVideoPayloadGeometry(
                width: try uint16(context.configuration.videoWidth, "video.width"),
                height: try uint16(context.configuration.videoHeight, "video.height"),
                fourCC: try ultraGridRawVideoFourCC(bitsPerPixel: context.configuration.videoBitsPerPixel)
            ),
            timing: UltraGridVideoPayloadTiming(frameRateNumerator: try uint16(context.configuration.videoFrameRate, "video.frameRate"))
        )
    }

    private func emit(
        packets: [RTPPacket],
        packetIndex: Int,
        datagramEmitter: (UltraGridCompatibilityDatagram) throws -> Void
    ) throws {
        for packet in packets {
            guard !context.deadlineHasExpired else { return }
            let transmitted = try context.cipher.map { try UltraGridCompatibility.encryptedVideoPacket(packet, cipher: $0) } ?? packet
            guard !context.deadlineHasExpired else { return }
            try datagramEmitter(UltraGridCompatibilityDatagram(stream: .video, destinationPort: context.configuration.videoPort, rtp: transmitted))
        }
        guard context.configuration.ultraGridFECMode == .singleParity else { return }
        guard !context.deadlineHasExpired else { return }
        try datagramEmitter(UltraGridCompatibilityDatagramBuilder.videoFECDatagram(
            packetIndex: packetIndex, packets: packets, configuration: context.configuration
        ))
    }
}
