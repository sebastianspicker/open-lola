import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Defines UltraGrid interoperability packet, frame, or monitor values and conversion helpers so producers and consumers agree on their exchanged representation.
import Foundation

typealias UltraGridMonotonicClock = ExternalConnectorMonotonicClock
typealias UltraGridSystemMonotonicClock = ExternalConnectorSystemMonotonicClock

enum UltraGridCompatibilityDatagramBuilder {
    /// With a clock, audio and video are sent from threads of their own, and `emit` is called from both:
    /// one call at a time, unless `emitsStreamsConcurrently` says that it may be called for both at once.
    /// Returns what went wrong with the video of such a run; its audio went on.
    @discardableResult
    static func forEachDatagram(
        configuration: ExternalConnectorSessionConfiguration,
        mediaProvider: any UltraGridMediaProviding,
        deadline: UltraGridRuntimeDeadline? = nil,
        clock: (any UltraGridMonotonicClock)? = nil,
        cancellation: LoLaSessionCancellation? = nil,
        emitsStreamsConcurrently: Bool = false,
        emit: (UltraGridCompatibilityDatagram) throws -> Void
    ) throws -> String? {
        let profile = try ExternalConnectorMediaProfile.build(configuration: configuration)
        let cipher = try UltraGridCompatibilityRuntimeConfiguration.encryptionConfiguration(configuration)
            .map(UltraGridMediaCipher.init)
        let pacingClock = clock ?? (configuration.usesDurationBoundedRuntime && deadline != nil
            ? UltraGridSystemMonotonicClock()
            : nil)
        return try UltraGridDatagramGenerationContext(
            configuration: configuration,
            mediaProvider: mediaProvider,
            deadline: deadline,
            clock: pacingClock,
            profile: profile,
            cipher: cipher,
            cancellation: cancellation
        ).generate(emitsStreamsConcurrently: emitsStreamsConcurrently, emit: emit)
    }

    static func audioDatagram(
        packetIndex: Int,
        configuration: ExternalConnectorSessionConfiguration,
        mediaProvider: any UltraGridMediaProviding,
        cipher: UltraGridMediaCipher?,
        deadlineNanoseconds: UInt64?,
        lostBlocks: () -> Int = { 0 }
    ) throws -> UltraGridCompatibilityDatagram {
        let audioPayload = try mediaProvider.audioPCM(
            sequenceNumber: packetIndex,
            channels: configuration.channels,
            framesPerPacket: configuration.framesPerPacket,
            deadlineNanoseconds: deadlineNanoseconds
        )
        // Known only now: the numbers of blocks that were lost before this one stay unused.
        let packetIndex = packetIndex + lostBlocks()
        let rtp = try UltraGridCompatibility.audioPacket(UltraGridAudioPacketRequest(
            sequenceNumber: UInt16(truncatingIfNeeded: packetIndex),
            timestamp: UInt32(truncatingIfNeeded: packetIndex &* configuration.framesPerPacket),
            ssrc: 0x4F4C_5541,
            channels: configuration.channels,
            sampleRateHertz: configuration.sampleRateHertz,
            framesPerPacket: configuration.framesPerPacket,
            pcmPayload: audioPayload,
            payloadType: configuration.ultraGridAudioPayloadType
        ))
        let transmittedRTP = try cipher.map {
            try UltraGridCompatibility.encryptedAudioPacket(rtp, cipher: $0)
        } ?? rtp
        return UltraGridCompatibilityDatagram(
            stream: .audio,
            destinationPort: configuration.audioPort,
            rtp: transmittedRTP
        )
    }

    static func mediaPeriodNanoseconds(units: Int, rate: Int) -> UInt64 {
        let product = UInt64(max(1, units)).multipliedReportingOverflow(by: 1_000_000_000)
        let numerator = product.overflow ? UInt64.max : product.partialValue
        return max(1, numerator / UInt64(max(1, rate)))
    }

    static func videoFECDatagram(
        packetIndex: Int,
        packets: [RTPPacket],
        configuration: ExternalConnectorSessionConfiguration
    ) throws -> UltraGridCompatibilityDatagram {
        let fec = try UltraGridCompatibility.fecParityPacket(
            protecting: packets,
            sequenceNumber: packets.last.map { $0.header.sequenceNumber &+ 1 } ?? 0,
            timestamp: videoTimestamp(packetIndex: packetIndex, configuration: configuration),
            ssrc: 0x4F4C_5556
        )
        return UltraGridCompatibilityDatagram(
            stream: .video,
            destinationPort: configuration.videoPort,
            rtp: fec
        )
    }

    static func videoTimestamp(
        packetIndex: Int,
        configuration: ExternalConnectorSessionConfiguration
    ) -> UInt32 {
        UInt32(truncatingIfNeeded: packetIndex &* UltraGridCompatibility.videoClockRateHertz / max(1, configuration.videoFrameRate))
    }
}
