import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Holds private JackTrip runner helpers that keep packet generation and runtime policy independently testable.
import Foundation

typealias JackTripProviderLifecycleLease = ExternalConnectorLifecycleLease

typealias JackTripMonotonicClock = ExternalConnectorMonotonicClock
typealias JackTripSystemMonotonicClock = ExternalConnectorSystemMonotonicClock

enum JackTripNativeSocketModeValidator {
    static func validate(_ configuration: ExternalConnectorSessionConfiguration) throws {
        guard !configuration.dryRun else { return }
        try validateTransport(configuration)
        try validateAudioBackend(configuration)
        try validatePluginMode(configuration)
        try validateTopology(configuration)
        try validateReceivePayload(configuration)
    }

    private static func validateTransport(_ configuration: ExternalConnectorSessionConfiguration) throws {
        guard configuration.jackTrip.transportMode == .udp else {
            throw ExternalConnectorSessionError.unsupportedRuntimeMode(
                "jacktrip-native-transport-\(configuration.jackTrip.transportMode.rawValue)"
            )
        }
    }

    private static func validateAudioBackend(_ configuration: ExternalConnectorSessionConfiguration) throws {
        guard configuration.jackTrip.audioBackend != .jackGraph else {
            throw ExternalConnectorSessionError.unsupportedRuntimeMode(
                "jacktrip-native-audio-backend-jack-graph"
            )
        }
    }

    private static func validatePluginMode(_ configuration: ExternalConnectorSessionConfiguration) throws {
        guard configuration.jackTrip.pluginMode == .disabled else {
            throw ExternalConnectorSessionError.unsupportedRuntimeMode(
                "jacktrip-native-plugin-\(configuration.jackTrip.pluginMode.rawValue)"
            )
        }
    }

    private static func validateTopology(_ configuration: ExternalConnectorSessionConfiguration) throws {
        guard configuration.jackTrip.topologyMode == .directPeer else {
            throw ExternalConnectorSessionError.unsupportedRuntimeMode("jacktrip-native-hub-topology-unwired")
        }
        guard configuration.jackTrip.topologyRole == .direct else {
            throw ExternalConnectorSessionError.unsupportedRuntimeMode("jacktrip-native-hub-topology-unwired")
        }
        guard configuration.jackTrip.hubTCPHandshakeMode == .none else {
            throw ExternalConnectorSessionError.unsupportedRuntimeMode("jacktrip-native-hub-topology-unwired")
        }
    }

    private static func validateReceivePayload(_ configuration: ExternalConnectorSessionConfiguration) throws {
        guard !configuration.role.receives || configuration.jackTrip.payloadEncoding != .opusCELTLowDelay else {
            throw ExternalConnectorSessionError.unsupportedRuntimeMode(
                "jacktrip-native-opus-rx-playout-unwired"
            )
        }
    }
}

private struct JackTripDatagramGenerationContext {
    let configuration: ExternalConnectorSessionConfiguration
    let sampleRate: JackTripSampleRate
    let bitResolution: JackTripBitResolution
    let channels: UInt8
    let frames: UInt16
    let redundancy: Int
    let opusEncoder: OpusCELTLowDelayEncoder?
    let packetPeriodNanoseconds: UInt64
    /// The wall clock at the start; the time stamps count on from it with the samples.
    let startMicroseconds: UInt64

    init(
        configuration: ExternalConnectorSessionConfiguration,
        opusEncoderFactory: (Int) throws -> OpusCELTLowDelayEncoder
    ) throws {
        if configuration.jackTrip.packetHeaderMode == .empty,
           configuration.jackTrip.redundancy != 1 {
            throw ExternalConnectorSessionError.unsupportedRuntimeMode("jacktrip-empty-header-redundancy")
        }
        _ = try ExternalConnectorMediaProfile.build(configuration: configuration)
        self.configuration = configuration
        sampleRate = try JackTripSampleRate(hertz: configuration.sampleRateHertz)
        bitResolution = try Self.bitResolution(for: configuration)
        channels = try uint8(configuration.channels, "channels")
        frames = try uint16(configuration.framesPerPacket, "framesPerPacket")
        redundancy = max(1, configuration.jackTrip.redundancy)
        opusEncoder = try Self.opusEncoder(for: configuration, factory: opusEncoderFactory)
        packetPeriodNanoseconds = Self.packetPeriodNanoseconds(for: configuration)
        startMicroseconds = UInt64(max(0, Date().timeIntervalSince1970) * 1_000_000)
    }

    func packet(
        at packetIndex: Int,
        audioProvider: any JackTripAudioFrameProviding,
        deadlineNanoseconds: UInt64?,
        lostBlocks: () -> Int = { 0 }
    ) throws -> JackTripAudioPacket {
        if !configuration.usesDurationBoundedRuntime {
            try ensureDeadlineHasNotExpired(deadlineNanoseconds, before: "audio capture")
        }
        let interleaved = try audioProvider.interleavedInt16PCM(
            sequenceNumber: packetIndex,
            channels: configuration.channels,
            frames: configuration.framesPerPacket,
            deadlineNanoseconds: deadlineNanoseconds
        )
        // Known only now: the numbers of blocks that were lost before this one stay unused.
        let packetIndex = packetIndex + lostBlocks()
        let timestamp = jackTripTimestampMicroseconds(
            start: startMicroseconds,
            packetIndex: packetIndex,
            framesPerPacket: configuration.framesPerPacket,
            sampleRateHertz: configuration.sampleRateHertz
        )
        let planar = try jackTripPayload(
            configuration: configuration,
            interleavedLittleEndianInt16PCM: interleaved,
            packetIndex: packetIndex,
            bitResolution: bitResolution,
            timestampMicroseconds: timestamp,
            opusEncoder: opusEncoder
        )
        return try JackTripAudioPacket(
            header: JackTripDefaultHeader(
                timestampMicroseconds: timestamp,
                sequenceNumber: UInt16(packetIndex & 0xffff),
                bufferSizeSamples: frames,
                sampleRate: sampleRate,
                bitResolution: bitResolution,
                incomingChannelsFromNetwork: channels,
                outgoingChannelsToNetwork: JackTripCompatibility.matchingOutgoingChannelSentinel
            ),
            planarAudioPayload: planar
        )
    }

    func datagram(containing packets: [JackTripAudioPacket]) -> JackTripCompatibilityDatagram {
        JackTripCompatibilityDatagram(
            destinationPort: configuration.peerAudioPort ?? configuration.audioPort,
            headerMode: configuration.jackTrip.packetHeaderMode,
            packets: packets
        )
    }

    private static func bitResolution(
        for configuration: ExternalConnectorSessionConfiguration
    ) throws -> JackTripBitResolution {
        if configuration.jackTrip.payloadEncoding == .opusCELTLowDelay {
            return .bit32
        }
        return try JackTripBitResolution(bits: configuration.jackTrip.bitResolutionBits)
    }

    private static func opusEncoder(
        for configuration: ExternalConnectorSessionConfiguration,
        factory: (Int) throws -> OpusCELTLowDelayEncoder
    ) throws -> OpusCELTLowDelayEncoder? {
        guard configuration.jackTrip.payloadEncoding == .opusCELTLowDelay else {
            return nil
        }
        return try factory(configuration.channels)
    }

    private static func packetPeriodNanoseconds(
        for configuration: ExternalConnectorSessionConfiguration
    ) -> UInt64 {
        let frames = UInt64(max(1, configuration.framesPerPacket))
        let product = frames.multipliedReportingOverflow(by: 1_000_000_000)
        let numerator = product.overflow ? UInt64.max : product.partialValue
        return max(1, numerator / UInt64(max(1, configuration.sampleRateHertz)))
    }
}

struct JackTripDatagramGenerationRequest {
    let configuration: ExternalConnectorSessionConfiguration
    let audioProvider: any JackTripAudioFrameProviding
    let deadlineNanoseconds: UInt64?
    let opusEncoderFactory: (Int) throws -> OpusCELTLowDelayEncoder
    let clock: (any JackTripMonotonicClock)?
    var cancellation: LoLaSessionCancellation?
}

/// The newest packets, as many as one datagram repeats, newest first.
struct JackTripRedundancyWindow {
    private let depth: Int
    private(set) var packets: [JackTripAudioPacket] = []

    init(depth: Int) {
        self.depth = max(1, depth)
    }

    mutating func add(_ packet: JackTripAudioPacket) {
        packets.insert(packet, at: 0)
        if packets.count > depth { packets.removeLast(packets.count - depth) }
    }
}

enum JackTripDatagramGenerator {
    static func forEachDatagram(
        _ request: JackTripDatagramGenerationRequest,
        emit: (JackTripCompatibilityDatagram) throws -> Void
    ) throws {
        let context = try JackTripDatagramGenerationContext(
            configuration: request.configuration,
            opusEncoderFactory: request.opusEncoderFactory
        )
        guard let clock = request.clock else {
            try sendUnpaced(request, context: context, emit: emit)
            return
        }
        try runOnExternalConnectorAudioThread(name: "open-lola.jacktrip.audio-send") {
            try sendPaced(request, context: context, clock: clock, emit: emit)
        }
    }

    private static func sendUnpaced(
        _ request: JackTripDatagramGenerationRequest,
        context: JackTripDatagramGenerationContext,
        emit: (JackTripCompatibilityDatagram) throws -> Void
    ) throws {
        var window = JackTripRedundancyWindow(depth: context.redundancy)
        let packetCount = request.configuration.usesDurationBoundedRuntime
            && request.deadlineNanoseconds != nil ? Int.max : request.configuration.mediaPacketCount
        var packetIndex = 0
        while packetIndex < packetCount, request.cancellation?.isCancelled != true,
              !deadlineHasExpired(request.deadlineNanoseconds) {
            guard let packet = try packet(at: packetIndex, request: request, context: context),
                  !deadlineHasExpired(request.deadlineNanoseconds) else { return }
            window.add(packet)
            try emit(context.datagram(containing: window.packets))
            packetIndex += 1
        }
    }

    private static func sendPaced(
        _ request: JackTripDatagramGenerationRequest,
        context: JackTripDatagramGenerationContext,
        clock: any JackTripMonotonicClock,
        emit: (JackTripCompatibilityDatagram) throws -> Void
    ) throws {
        var window = JackTripRedundancyWindow(depth: context.redundancy)
        let device = (request.audioProvider as? ExternalConnectorDevicePacedAudio)
            .flatMap { $0.devicePacesAudio ? $0 : nil }
        var pacer = ExternalConnectorSlotPacer(
            start: clock.nowNanoseconds(),
            period: context.packetPeriodNanoseconds,
            count: request.configuration.usesDurationBoundedRuntime && request.deadlineNanoseconds != nil
                ? Int.max : request.configuration.mediaPacketCount,
            deadline: request.deadlineNanoseconds,
            catchUp: externalConnectorLongestCatchUpNanoseconds,
            devicePaced: device != nil
        )
        device?.discardCapturedAudio()
        while let slot = try pacer.nextSlot(clock: clock, cancellation: request.cancellation) {
            let next = try packet(at: slot.index, request: request, context: context) {
                let lost = device?.takeLostAudioBlocks() ?? 0
                pacer.leaveOut(lost)
                return lost
            }
            guard let packet = next else { return }
            guard slot.isOpen(at: clock.nowNanoseconds()) else { continue }
            window.add(packet)
            try emit(context.datagram(containing: window.packets))
        }
    }

    /// Nil once the session is over: a stop or the deadline ended a wait of the source.
    private static func packet(
        at packetIndex: Int,
        request: JackTripDatagramGenerationRequest,
        context: JackTripDatagramGenerationContext,
        lostBlocks: () -> Int = { 0 }
    ) throws -> JackTripAudioPacket? {
        do {
            return try context.packet(
                at: packetIndex,
                audioProvider: request.audioProvider,
                deadlineNanoseconds: request.deadlineNanoseconds,
                lostBlocks: lostBlocks
            )
        } catch is ExternalConnectorSessionStopped {
            return nil
        } catch {
            // A source may give up at the deadline; a fixed count that runs out of time has failed.
            guard request.configuration.usesDurationBoundedRuntime,
                  deadlineHasExpired(request.deadlineNanoseconds) else { throw error }
            return nil
        }
    }
}

private func deadlineHasExpired(_ deadlineNanoseconds: UInt64?) -> Bool {
    guard let deadlineNanoseconds else { return false }
    return DispatchTime.now().uptimeNanoseconds >= deadlineNanoseconds
}

private func ensureDeadlineHasNotExpired(_ deadlineNanoseconds: UInt64?, before operation: String) throws {
    guard let deadlineNanoseconds, DispatchTime.now().uptimeNanoseconds >= deadlineNanoseconds else {
        return
    }
    throw ExternalConnectorSessionError.socketFailed("JackTrip exchange deadline expired before \(operation)")
}
