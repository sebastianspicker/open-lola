import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Executes UltraGrid compatibility transport and composes topology, control, media, and verdict evidence.
import Foundation

typealias UltraGridProviderLifecycleLease = ExternalConnectorLifecycleLease

/// Runs an UltraGrid compatibility exchange and assembles topology, control, media, and verdict evidence.
public enum UltraGridCompatibilityRunner {
    /// Sends and receives on the network. A dry run is refused here; the session runner reports one without
    /// running media.
    public static func run(
        configuration: ExternalConnectorSessionConfiguration,
        cancellation: LoLaSessionCancellation = LoLaSessionCancellation()
    ) throws -> UltraGridCompatibilityMediaReport {
        guard !configuration.dryRun else {
            throw ExternalConnectorSessionError.unsupportedRuntimeMode("ultragrid-dry-run-without-media")
        }
        let configuration = try resolvingExternalConnectorPeer(configuration, cancellation: cancellation)
        let mediaProvider: any UltraGridMediaProviding
        if configuration.role.transmits {
            let provider = try UltraGridSessionMediaProvider(
                configuration: transmitProviderConfiguration(for: configuration)
            )
            provider.cancellation = cancellation
            mediaProvider = provider
        } else {
            mediaProvider = UltraGridSyntheticMediaProvider()
        }
        let previewSink: (any RawBGRAPreviewSink)? = configuration.role.receives
            && configuration.mediaMode.hasVideo
            && configuration.videoDisplay == "appkit"
            ? RawBGRAAppKitPreviewWindow()
            : nil
        return try run(
            configuration: configuration,
            transmitter: UltraGridSocketMediaTransmitter(),
            receiver: UltraGridSocketMediaReceiver(),
            mediaProvider: mediaProvider,
            previewSink: previewSink,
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
        transmitter: any UltraGridCompatibilityMediaTransmitting,
        receiver: any UltraGridCompatibilityMediaReceiving,
        mediaProvider: any UltraGridMediaProviding,
        previewSink: (any RawBGRAPreviewSink)? = nil,
        audioPlayout: (any UltraGridReceiveAudioPlayout)? = nil,
        cancellation: LoLaSessionCancellation = LoLaSessionCancellation()
    ) throws -> UltraGridCompatibilityMediaReport {
        let previewAdapter = previewSink.map(UltraGridRawVideoPreviewAdapter.init)
        defer { previewAdapter?.close() }
        let topology = try topologyReport(configuration)
        let control = try UltraGridControlReportBuilder.report(configuration)
        let audioPlayout = try liveAudioPlayout(
            configuration: configuration,
            receiver: receiver,
            injected: audioPlayout
        )
        defer { audioPlayout?.stop() }
        try audioPlayout?.start()
        let lifecycle = mediaProviderLifecycle(configuration: configuration, mediaProvider: mediaProvider)
        try lifecycle?.start()
        let lifecycleLease = UltraGridProviderLifecycleLease(lifecycle)
        let fullDuplex = configuration.role.transmits && configuration.role.receives
        defer {
            if !fullDuplex { lifecycleLease.finish() }
        }
        let payloadRegistry = try UltraGridCompatibilityRuntimeConfiguration.payloadRegistry(configuration)
        let exchange = try runMediaExchange(RuntimeMediaExchangeRequest(
            configuration: configuration,
            transmitter: transmitter,
            receiver: receiver,
            mediaProvider: mediaProvider,
            payloadRegistry: payloadRegistry,
            fullDuplexLifecycleLease: fullDuplex ? lifecycleLease : nil,
            previewAdapter: previewAdapter,
            audioPlayout: audioPlayout,
            durationDeadline: nil,
            clock: nil,
            cancellation: cancellation
        ))
        return try runtimeMediaReport(
            configuration: configuration,
            exchange: exchange,
            topology: topology,
            control: control,
            mediaProvider: mediaProvider,
            previewAdapter: previewAdapter,
            audioPlayout: audioPlayout,
            stopped: cancellation.isCancelled
        )
    }

    private static func runtimeMediaReport(
        configuration: ExternalConnectorSessionConfiguration,
        exchange: RuntimeMediaExchange,
        topology: UltraGridTopologyReport,
        control: UltraGridControlReport,
        mediaProvider: any UltraGridMediaProviding,
        previewAdapter: UltraGridRawVideoPreviewAdapter?,
        audioPlayout: (any UltraGridReceiveAudioPlayout)?,
        stopped: Bool
    ) throws -> UltraGridCompatibilityMediaReport {
        let summary = try exchange.receiveSummary ?? observedReceive(
            configuration: configuration,
            datagrams: configuration.role.receives ? exchange.receivedDatagrams : [],
            previewAdapter: previewAdapter,
            audioPlayout: audioPlayout,
            stopped: stopped
        )
        let analysis = summary.analysis
        var sink = summary.sink
        sink.rejectedMediaCount += exchange.refusals.total - exchange.refusals.foreign
        let evidence = runtimeEvidenceSummary(provider: mediaProvider.providerReport)
        return mediaReport(RuntimeMediaReportContext(
            configuration: configuration,
            datagrams: exchange.reportDatagrams,
            transmittedDatagramCount: exchange.transmittedDatagramCount,
            receivedDatagramCount: exchange.receivedDatagramCount,
            analysis: analysis,
            topology: topology,
            control: control,
            provider: mediaProvider.providerReport,
            sink: sink,
            observedEvidenceClasses: evidence.observed,
            missingEvidenceClassesForPass: evidence.missingForPass,
            runtimeError: runtimeError(
                configuration: configuration,
                expectedReceiveCount: exchange.expectedReceiveCount,
                receivedDatagramCount: exchange.receivedDatagramCount,
                analysis: analysis,
                sink: sink,
                stopped: stopped,
                videoSendFailure: exchange.videoSendFailure,
                tallies: summary.tallies,
                refusals: exchange.refusals
            ),
            // Nothing was generated before the stop, so nothing failed to be sent.
            stoppedBeforeTransmission: stopped && exchange.attemptedDatagramCount == 0,
            refusals: exchange.refusals,
            senderTakeoverCount: exchange.senderTakeoverCount,
            totals: exchange.totals,
            tallies: summary.tallies
        ))
    }

    /// For receivers that hand back every datagram instead of observing them as they arrive.
    private static func observedReceive(
        configuration: ExternalConnectorSessionConfiguration,
        datagrams: [UltraGridCompatibilityDatagram],
        previewAdapter: UltraGridRawVideoPreviewAdapter?,
        audioPlayout: (any UltraGridReceiveAudioPlayout)?,
        stopped: Bool
    ) throws -> UltraGridIncrementalReceiveSummary {
        let observer = UltraGridIncrementalReceiveObserver(
            cipher: try UltraGridCompatibilityRuntimeConfiguration.encryptionConfiguration(configuration)
                .map(UltraGridMediaCipher.init),
            previewAdapter: previewAdapter,
            audioPlayout: audioPlayout,
            countsBoundaryFramesSeparately: configuration.usesDurationBoundedRuntime
        )
        for datagram in datagrams { observer.record(datagram) }
        return observer.finish(stopped: stopped)
    }

}
