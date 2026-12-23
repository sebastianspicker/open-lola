import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Executes JackTrip compatibility transport and composes media, topology, handshake, and verdict evidence.
import Foundation

private struct JackTripMediaRunContext {
    let configuration: ExternalConnectorSessionConfiguration
    let transmitter: any JackTripCompatibilityMediaTransmitting
    let receiver: any JackTripCompatibilityMediaReceiving
    let audioProvider: any JackTripAudioFrameProviding
    let fullDuplexLifecycleLease: JackTripProviderLifecycleLease?
    let clock: (any JackTripMonotonicClock)?
    let cancellation: LoLaSessionCancellation
}

private struct JackTripMediaReportContext {
    let configuration: ExternalConnectorSessionConfiguration
    let media: JackTripRunMediaResult
    let topology: JackTripTopologyReport
    let tcpHandshake: JackTripTCPHandshakeReport
    let provider: ExternalConnectorMediaProviderReport
    let analysis: JackTripReceiveAnalysis
    let runtimeError: String?
    let zeroSuccessfulTransmission: Bool
    let sink: ExternalConnectorMediaSinkReport
    let observedEvidenceClasses: [ExternalConnectorEvidenceClass]
    let missingEvidenceClassesForPass: [ExternalConnectorEvidenceClass]
}

/// Runs a JackTrip compatibility exchange and assembles transport, media, and verdict evidence.
public enum JackTripCompatibilityRunner {
    private static let jackTripMediaReportNotes =
        "Swift-native JackTrip audio packetization was exercised for the bounded session. "
        + "Provider selection, topology state, header mode, transport mode, plugin mode, "
        + "payload encoding, and TCP hub handshake modeling are recorded separately; "
        + "redundancy and stop-control evidence remain visible."

    /// The native runner owns only the UDP socket path.  The other selections
    /// remain available for deterministic dry-run protocol-model tests.
    private static func validateNativeSocketModes(
        _ configuration: ExternalConnectorSessionConfiguration
    ) throws {
        try JackTripNativeSocketModeValidator.validate(configuration)
    }

    /// Sends and receives on the network. A dry run is refused here; the session runner reports one without
    /// running media.
    public static func run(
        configuration: ExternalConnectorSessionConfiguration,
        cancellation: LoLaSessionCancellation = LoLaSessionCancellation()
    ) throws -> JackTripCompatibilityMediaReport {
        guard !configuration.dryRun else {
            throw ExternalConnectorSessionError.unsupportedRuntimeMode("jacktrip-dry-run-without-media")
        }
        let configuration = try resolvingExternalConnectorPeer(configuration, cancellation: cancellation)
        let providerConfiguration = transmitProviderConfiguration(for: configuration)
        let audioProvider: any JackTripAudioFrameProviding
        if configuration.role.transmits {
            let provider = try JackTripSessionAudioFrameProvider(configuration: providerConfiguration)
            provider.cancellation = cancellation
            audioProvider = provider
        } else {
            audioProvider = JackTripSyntheticAudioFrameProvider()
        }
        return try run(
            configuration: configuration,
            transmitter: JackTripSocketMediaTransmitter(),
            receiver: JackTripSocketMediaReceiver(),
            audioProvider: audioProvider,
            cancellation: cancellation
        )
    }

    static func transmitProviderConfiguration(
        for configuration: ExternalConnectorSessionConfiguration
    ) -> ExternalConnectorSessionConfiguration {
        guard configuration.role == .txRx else { return configuration }
        var providerConfiguration = configuration
        providerConfiguration.role = .tx
        providerConfiguration.audioPlayback = nil
        return providerConfiguration
    }

    public static func run(
        configuration: ExternalConnectorSessionConfiguration,
        transmitter: any JackTripCompatibilityMediaTransmitting,
        receiver: any JackTripCompatibilityMediaReceiving,
        audioProvider: any JackTripAudioFrameProviding
    ) throws -> JackTripCompatibilityMediaReport {
        try run(
            configuration: configuration,
            transmitter: transmitter,
            receiver: receiver,
            audioProvider: audioProvider,
            clock: nil
        )
    }

    static func run(
        configuration: ExternalConnectorSessionConfiguration,
        transmitter: any JackTripCompatibilityMediaTransmitting,
        receiver: any JackTripCompatibilityMediaReceiving,
        audioProvider: any JackTripAudioFrameProviding,
        clock: (any JackTripMonotonicClock)? = nil,
        audioPlayout: (any JackTripReceiveAudioPlayout)? = nil,
        cancellation: LoLaSessionCancellation = LoLaSessionCancellation()
    ) throws -> JackTripCompatibilityMediaReport {
        try validateNativeSocketModes(configuration)
        let lifecycle = configuration.role.transmits
            ? audioProvider as? any JackTripAudioProviderLifecycle
            : nil
        let topology = try topologyReport(configuration)
        let tcpHandshake = tcpHandshakeReport()
        try lifecycle?.start()
        let lifecycleLease = JackTripProviderLifecycleLease(lifecycle)
        let fullDuplex = configuration.role.transmits && configuration.role.receives
        defer {
            if !fullDuplex { lifecycleLease.finish() }
        }
        let media = try runMedia(
            configuration: configuration,
            transmitter: transmitter,
            receiver: receiver,
            audioProvider: audioProvider,
            fullDuplexLifecycleLease: fullDuplex ? lifecycleLease : nil,
            clock: clock,
            audioPlayout: audioPlayout,
            cancellation: cancellation
        )
        return makeMediaReport(
            configuration: configuration,
            stopped: cancellation.isCancelled,
            media: media,
            topology: topology,
            tcpHandshake: tcpHandshake,
            audioProvider: audioProvider
        )
    }

    private static func runMedia(
        configuration: ExternalConnectorSessionConfiguration,
        transmitter: any JackTripCompatibilityMediaTransmitting,
        receiver: any JackTripCompatibilityMediaReceiving,
        audioProvider: any JackTripAudioFrameProviding,
        fullDuplexLifecycleLease: JackTripProviderLifecycleLease?,
        clock: (any JackTripMonotonicClock)?,
        audioPlayout: (any JackTripReceiveAudioPlayout)?,
        cancellation: LoLaSessionCancellation
    ) throws -> JackTripRunMediaResult {
        // Without a receiving role the sink opens no playout and stays empty.
        let receiveAudioSink = try JackTripReceiveAudioSink(
            configuration: configuration, playout: configuration.role.receives ? audioPlayout : nil
        )
        try receiveAudioSink.start()
        defer { receiveAudioSink.stop() }
        let context = JackTripMediaRunContext(
            configuration: configuration,
            transmitter: transmitter,
            receiver: receiver,
            audioProvider: audioProvider,
            fullDuplexLifecycleLease: fullDuplexLifecycleLease,
            clock: clock,
            cancellation: cancellation
        )
        if configuration.role.transmits, configuration.role.receives {
            return try runFullDuplexMedia(context, receiveAudioSink: receiveAudioSink)
        }
        if configuration.role.transmits {
            return try runTransmittingMedia(context, receiveAudioSink: receiveAudioSink)
        }
        return try runReceivingMedia(context, receiveAudioSink: receiveAudioSink)
    }

    private static func runFullDuplexMedia(
        _ context: JackTripMediaRunContext,
        receiveAudioSink: JackTripReceiveAudioSink
    ) throws -> JackTripRunMediaResult {
        var generated: [JackTripCompatibilityDatagram] = []
        let expectedReceiveCount = expectedDatagramCount(context.configuration)
        let deadlineNanoseconds = context.configuration.usesDurationBoundedRuntime
            ? jackTripExchangeDeadlineNanoseconds(timeoutSeconds: context.configuration.durationSeconds)
            : nil
        let exchange = try context.receiver.receiveWhileBound(
            try receiveRequest(
                configuration: context.configuration,
                expectedReceiveCount: expectedReceiveCount,
                exchangeDeadlineNanoseconds: deadlineNanoseconds,
                audioSink: receiveAudioSink,
                cancellation: context.cancellation
            ),
            transmit: {
                defer { context.fullDuplexLifecycleLease?.finish() }
                return try transmitGeneratedMedia(
                    context,
                    deadlineNanoseconds: deadlineNanoseconds,
                    generated: &generated
                )
            }
        )
        return makeRunMediaResult(
            generated: generated,
            transmitted: exchange.transmitted,
            receiveResult: exchange.received,
            expectedReceiveCount: expectedReceiveCount,
            receiveAudioSink: receiveAudioSink
        )
    }

    private static func runTransmittingMedia(
        _ context: JackTripMediaRunContext,
        receiveAudioSink: JackTripReceiveAudioSink
    ) throws -> JackTripRunMediaResult {
        var generated: [JackTripCompatibilityDatagram] = []
        let deadlineNanoseconds = context.configuration.usesDurationBoundedRuntime
            ? jackTripExchangeDeadlineNanoseconds(timeoutSeconds: context.configuration.durationSeconds)
            : nil
        let transmitted = try transmitGeneratedMedia(
            context,
            deadlineNanoseconds: deadlineNanoseconds,
            generated: &generated
        )
        return makeRunMediaResult(
            generated: generated,
            transmitted: transmitted,
            receiveResult: JackTripCompatibilityReceiveResult(datagrams: []),
            expectedReceiveCount: 0,
            receiveAudioSink: receiveAudioSink
        )
    }

    private static func runReceivingMedia(
        _ context: JackTripMediaRunContext,
        receiveAudioSink: JackTripReceiveAudioSink
    ) throws -> JackTripRunMediaResult {
        let expectedReceiveCount = expectedDatagramCount(context.configuration)
        let receiveResult = try context.receiver.receive(
            try receiveRequest(
                configuration: context.configuration,
                expectedReceiveCount: context.configuration.usesDurationBoundedRuntime ? 0 : expectedReceiveCount,
                audioSink: receiveAudioSink,
                cancellation: context.cancellation
            )
        )
        return makeRunMediaResult(
            generated: [],
            transmitted: 0,
            receiveResult: receiveResult,
            expectedReceiveCount: expectedReceiveCount,
            receiveAudioSink: receiveAudioSink
        )
    }

    private static func transmitGeneratedMedia(
        _ context: JackTripMediaRunContext,
        deadlineNanoseconds: UInt64? = nil,
        generated: inout [JackTripCompatibilityDatagram]
    ) throws -> Int {
        try context.transmitter.transmitGenerated(
            localHost: context.configuration.localHost,
            peer: transmitPeer(context.configuration)
        ) { emit in
            try forEachDatagram(
                configuration: context.configuration,
                audioProvider: context.audioProvider,
                deadlineNanoseconds: deadlineNanoseconds,
                clock: context.clock ?? (context.configuration.usesDurationBoundedRuntime
                    ? JackTripSystemMonotonicClock()
                    : nil),
                cancellation: context.cancellation
            ) { datagram in
                retainGeneratedEvidence(datagram, in: &generated)
                try emit(datagram)
            }
        }
    }

    private static func makeRunMediaResult(
        generated: [JackTripCompatibilityDatagram],
        transmitted: Int,
        receiveResult: JackTripCompatibilityReceiveResult,
        expectedReceiveCount: Int,
        receiveAudioSink: JackTripReceiveAudioSink
    ) -> JackTripRunMediaResult {
        // A receiver that hands its datagrams back instead of feeding the sink as they arrive.
        if !receiveAudioSink.didConsumeDatagrams {
            receiveResult.datagrams.forEach(receiveAudioSink.consume)
        }
        return JackTripRunMediaResult(
            generated: generated,
            transmitted: transmitted,
            received: receiveResult.datagrams,
            receivedDatagramCount: receiveResult.receivedDatagramCount,
            stopControlDatagramCount: receiveResult.stopControlDatagramCount,
            rejectedDatagramCount: receiveResult.rejectedDatagramCount ?? 0,
            expectedReceiveCount: expectedReceiveCount,
            sink: receiveAudioSink.summary(),
            refusals: receiveResult.refusals,
            senderTakeoverCount: receiveResult.senderTakeoverCount
        )
    }

    private static func receiveRequest(
        configuration: ExternalConnectorSessionConfiguration,
        expectedReceiveCount: Int,
        exchangeDeadlineNanoseconds: UInt64? = nil,
        audioSink: JackTripReceiveAudioSink? = nil,
        cancellation: LoLaSessionCancellation
    ) throws -> JackTripMediaReceiveRequest {
        let headerTemplate = try emptyHeaderTemplate(configuration)
        var request = JackTripMediaReceiveRequest(
            expectedDatagrams: expectedReceiveCount,
            localHost: configuration.localHost,
            peer: receivePeer(configuration),
            audioPort: configuration.audioPort,
            headerMode: configuration.jackTrip.packetHeaderMode,
            emptyHeaderTemplate: headerTemplate,
            timeoutSeconds: configuration.durationSeconds,
            exchangeDeadlineNanoseconds: exchangeDeadlineNanoseconds,
            runUntilDeadline: configuration.usesDurationBoundedRuntime
        ).attaching(audioSink: audioSink)
        request.cancellation = cancellation
        return request
    }

    private static func makeMediaReport(
        configuration: ExternalConnectorSessionConfiguration,
        stopped: Bool,
        media: JackTripRunMediaResult,
        topology: JackTripTopologyReport,
        tcpHandshake: JackTripTCPHandshakeReport,
        audioProvider: any JackTripAudioFrameProviding
    ) -> JackTripCompatibilityMediaReport {
        let zeroSuccessfulTransmission = configuration.role.transmits
            && configuration.mediaPacketCount > 0
            && media.transmitted == 0
            && !(stopped && media.generated.isEmpty)
        let received = media.sink
        let sink = received.report
        let runtimeError = receiveError(configuration: configuration, media: media, received: received, stopped: stopped)
            ?? (zeroSuccessfulTransmission ? "no JackTrip UDP audio datagrams were successfully transmitted" : nil)
        let observedEvidenceClasses = audioProvider.providerReport.observedEvidenceClasses
        let missingEvidenceClassesForPass = ExternalConnectorEvidenceClass.missingRuntimePassEvidence(
            observed: observedEvidenceClasses
        )
        let context = JackTripMediaReportContext(
            configuration: configuration,
            media: media,
            topology: topology,
            tcpHandshake: tcpHandshake,
            provider: audioProvider.providerReport,
            analysis: received.analysis,
            runtimeError: runtimeError,
            zeroSuccessfulTransmission: zeroSuccessfulTransmission,
            sink: sink,
            observedEvidenceClasses: observedEvidenceClasses,
            missingEvidenceClassesForPass: missingEvidenceClassesForPass
        )
        return JackTripCompatibilityMediaReport(fields: makeMediaReportFields(context))
    }

    private static func makeMediaReportFields(
        _ context: JackTripMediaReportContext
    ) -> JackTripCompatibilityMediaReportFields {
        let learnedPeer = learnedPeer(from: context.media.received)
        var fields = JackTripCompatibilityMediaReportFields()
        fields.id = "jacktrip-\(context.configuration.role.rawValue)-media"
        fields.capturedAt = ISO8601DateFormatter().string(from: Date())
        fields.role = context.configuration.role
        fields.datagrams = context.configuration.role.receives ? context.media.received : context.media.generated
        fields.transmittedDatagramCount = context.media.transmitted
        fields.receivedDatagramCount = context.media.receivedDatagramCount
        fields.stopControlDatagramCount = context.media.stopControlDatagramCount
        fields.rejectedDatagramCount = context.media.rejectedDatagramCount
        fields.redundancyRecoveredPacketCount = context.analysis.redundancyRecovered
        // A fixed count also misses what never arrived after the last number.
        fields.packetLossCount = context.runtimeError == nil || context.configuration.usesDurationBoundedRuntime
            ? context.analysis.missing
            : max(context.analysis.missing, context.media.expectedReceiveCount - context.media.receivedDatagramCount)
        fields.rejectedForeignDatagramCount = context.media.refusals?.foreign
        fields.senderTakeoverCount = context.media.senderTakeoverCount
        fields.duplicatePacketCount = context.analysis.duplicates
        fields.outOfOrderPacketCount = context.analysis.outOfOrder
        fields.learnedPeerHost = learnedPeer.host
        fields.learnedPeerPort = learnedPeer.port
        fields.topology = context.topology
        fields.tcpHandshake = context.tcpHandshake
        fields.provider = context.provider
        fields.sink = context.sink
        fields.observedEvidenceClasses = context.observedEvidenceClasses
        fields.missingEvidenceClassesForPass = context.missingEvidenceClassesForPass
        fields.realLinkTransmitted = !context.configuration.dryRun && context.media.transmitted > 0
        fields.verdict = context.runtimeError == nil ? .partial : .fail
        fields.runtimeError = context.runtimeError
        fields.notes = jackTripMediaReportNotes
            + (context.zeroSuccessfulTransmission
                ? " No UDP audio datagram was successfully sent, so the runtime verdict is FAIL."
                : "")
        return fields
    }

    /// A run bounded by its duration is judged by what it could use; a fixed count must be complete.
    private static func receiveError(
        configuration: ExternalConnectorSessionConfiguration,
        media: JackTripRunMediaResult,
        received: JackTripReceiveSinkSummary,
        stopped: Bool
    ) -> String? {
        if configuration.usesDurationBoundedRuntime, !configuration.dryRun, configuration.role.receives {
            let errors = ExternalConnectorReceiveJudgement.errors(
                connector: "JackTrip",
                durationSeconds: configuration.durationSeconds,
                receivedDatagramCount: media.receivedDatagramCount,
                refusals: media.refusals ?? ExternalConnectorRefusals(),
                streams: [.init(
                    unit: "audio blocks",
                    expected: received.expectedBlocks,
                    usable: received.usableBlocks,
                    minimumSample: ExternalConnectorReceiveJudgement.minimumAudioSample(configuration)
                )],
                stopped: stopped
            )
            return errors.isEmpty ? nil : errors.joined(separator: "; ")
        }
        // A stopped session has not failed to receive what there was no time for.
        return countError(
            role: configuration.role,
            receivedCount: media.receivedDatagramCount,
            expectedReceiveCount: media.expectedReceiveCount,
            durationBoundedRuntime: configuration.usesDurationBoundedRuntime || stopped
        ) ?? rejectedSinkError(received.report)
    }

    private static func countError(
        role: ExternalConnectorSessionRole,
        receivedCount: Int,
        expectedReceiveCount: Int,
        durationBoundedRuntime: Bool
    ) -> String? {
        guard role.receives, !durationBoundedRuntime, receivedCount < expectedReceiveCount else {
            return nil
        }
        return "received \(receivedCount) of \(expectedReceiveCount) expected JackTrip UDP audio datagrams"
    }

    private static func rejectedSinkError(_ sink: ExternalConnectorMediaSinkReport) -> String? {
        guard sink.rejectedMediaCount > 0 else { return nil }
        return "JackTrip receive playout rejected \(sink.rejectedMediaCount) media packet(s)"
    }

    private static func emptyHeaderTemplate(
        _ configuration: ExternalConnectorSessionConfiguration
    ) throws -> JackTripDefaultHeader? {
        guard configuration.jackTrip.packetHeaderMode == .empty else {
            return nil
        }
        return try JackTripDefaultHeader(
            timestampMicroseconds: 1,
            sequenceNumber: 0,
            bufferSizeSamples: try uint16(configuration.framesPerPacket, "framesPerPacket"),
            sampleRate: try JackTripSampleRate(hertz: configuration.sampleRateHertz),
            bitResolution: try JackTripBitResolution(bits: configuration.jackTrip.bitResolutionBits),
            incomingChannelsFromNetwork: try uint8(configuration.channels, "channels"),
            outgoingChannelsToNetwork: JackTripCompatibility.matchingOutgoingChannelSentinel
        )
    }

    private static func expectedDatagramCount(
        _ configuration: ExternalConnectorSessionConfiguration
    ) -> Int {
        // Each media packet produces one UDP datagram; redundancy is carried in that datagram's packet list.
        configuration.mediaPacketCount
    }

    static func forEachDatagram(
        configuration: ExternalConnectorSessionConfiguration,
        audioProvider: any JackTripAudioFrameProviding,
        deadlineNanoseconds: UInt64? = nil,
        opusEncoderFactory: @escaping (Int) throws -> OpusCELTLowDelayEncoder = { try OpusCELTLowDelayEncoder(channelCount: $0) },
        clock: (any JackTripMonotonicClock)? = nil,
        cancellation: LoLaSessionCancellation? = nil,
        emit: (JackTripCompatibilityDatagram) throws -> Void
    ) throws {
        let pacingClock = clock ?? (configuration.usesDurationBoundedRuntime
            && deadlineNanoseconds != nil ? JackTripSystemMonotonicClock() : nil)
        try JackTripDatagramGenerator.forEachDatagram(
            JackTripDatagramGenerationRequest(
            configuration: configuration,
            audioProvider: audioProvider,
            deadlineNanoseconds: deadlineNanoseconds,
            opusEncoderFactory: opusEncoderFactory,
            clock: pacingClock,
            cancellation: cancellation
            ),
            emit: emit
        )
    }

    private static func retainGeneratedEvidence(
        _ datagram: JackTripCompatibilityDatagram,
        in generated: inout [JackTripCompatibilityDatagram]
    ) {
        guard generated.count < JackTripMediaReceiveRequest.maximumRetainedGeneratedEvidenceDatagrams else {
            return
        }
        generated.append(datagram)
    }

}
