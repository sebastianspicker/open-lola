import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Binds UltraGrid media transport, coordinates paired transmit and receive, and records runtime outcomes.
import Foundation

extension UltraGridCompatibilityRunner {
    struct RuntimeMediaAnalysis {
        var lost: Int
        var duplicates: Int
        var outOfOrder: Int
        var ssrcChanges: Int
        var timestampRegressions: Int
        var jitterLikeArrivalDeltaChanges: Int
        var videoFrameReassemblyFailures: Int
        var videoFrameRecoveryFailed: Bool
    }

    struct RuntimeMediaExchange {
        var expectedReceiveCount: Int
        var transmittedDatagramCount: Int
        var receivedDatagrams: [UltraGridCompatibilityDatagram]
        var receivedDatagramCount: Int
        var reportDatagrams: [UltraGridCompatibilityDatagram]
        var receiveSummary: UltraGridIncrementalReceiveSummary?
        var refusals = ExternalConnectorRefusals()
        var senderTakeoverCount = 0
        var totals: UltraGridStreamTotals?
        var attemptedDatagramCount = 0
        var videoSendFailure: String?
    }

    struct RuntimeEvidenceSummary {
        var observed: [ExternalConnectorEvidenceClass]
        var missingForPass: [ExternalConnectorEvidenceClass]
    }

    struct RuntimeMediaReportContext {
        var configuration: ExternalConnectorSessionConfiguration
        var datagrams: [UltraGridCompatibilityDatagram]
        var transmittedDatagramCount: Int
        var receivedDatagramCount: Int
        var analysis: RuntimeMediaAnalysis
        var topology: UltraGridTopologyReport
        var control: UltraGridControlReport
        var provider: ExternalConnectorMediaProviderReport
        var sink: ExternalConnectorMediaSinkReport
        var observedEvidenceClasses: [ExternalConnectorEvidenceClass]
        var missingEvidenceClassesForPass: [ExternalConnectorEvidenceClass]
        var runtimeError: String?
        var stoppedBeforeTransmission = false
        var refusals = ExternalConnectorRefusals()
        var senderTakeoverCount = 0
        var totals: UltraGridStreamTotals?
        var tallies = UltraGridReceiveTallies()
    }

    struct RuntimeMediaExchangeRequest {
        var configuration: ExternalConnectorSessionConfiguration
        var transmitter: any UltraGridCompatibilityMediaTransmitting
        var receiver: any UltraGridCompatibilityMediaReceiving
        var mediaProvider: any UltraGridMediaProviding
        var payloadRegistry: UltraGridRTPPayloadRegistry
        var fullDuplexLifecycleLease: UltraGridProviderLifecycleLease?
        var previewAdapter: UltraGridRawVideoPreviewAdapter?
        var audioPlayout: (any UltraGridReceiveAudioPlayout)?
        var durationDeadline: UltraGridRuntimeDeadline?
        var clock: (any UltraGridMonotonicClock)?
        var cancellation: LoLaSessionCancellation?
    }

    static func mediaProviderLifecycle(
        configuration: ExternalConnectorSessionConfiguration,
        mediaProvider: any UltraGridMediaProviding
    ) -> (any UltraGridMediaProviderLifecycle)? {
        configuration.role.transmits
            ? mediaProvider as? any UltraGridMediaProviderLifecycle
            : nil
    }

    static func runtimeEvidenceSummary(
        provider: ExternalConnectorMediaProviderReport
    ) -> RuntimeEvidenceSummary {
        RuntimeEvidenceSummary(
            observed: provider.observedEvidenceClasses,
            missingForPass: ExternalConnectorEvidenceClass.missingRuntimePassEvidence(
                observed: provider.observedEvidenceClasses
            )
        )
    }

    static func runMediaExchange(_ request: RuntimeMediaExchangeRequest) throws -> RuntimeMediaExchange {
        try UltraGridRuntimeMediaExchangeContext(
            configuration: request.configuration,
            transmitter: request.transmitter,
            receiver: request.receiver,
            mediaProvider: request.mediaProvider,
            payloadRegistry: request.payloadRegistry,
            fullDuplexLifecycleLease: request.fullDuplexLifecycleLease,
            previewAdapter: request.previewAdapter,
            audioPlayout: request.audioPlayout,
            durationDeadline: request.durationDeadline,
            clock: request.clock,
            cancellation: request.cancellation
        ).run()
    }

    static func expectedReceiveDatagramCount(_ configuration: ExternalConnectorSessionConfiguration) throws -> Int {
        let profile = try ExternalConnectorMediaProfile.build(configuration: configuration)
        var perPacket = 0
        if profile.audioEnabled { perPacket += 1 }
        if profile.videoEnabled {
            let frameBytes = try ultraGridRawVideoWireFrameByteCount(
                width: configuration.videoWidth,
                height: configuration.videoHeight,
                bitsPerPixel: configuration.videoBitsPerPixel
            )
            let fragmentBytes = ultraGridVideoFragmentByteCount
            let fragments = (frameBytes + fragmentBytes - 1) / fragmentBytes
            perPacket += fragments + (configuration.ultraGridFECMode == .singleParity ? 1 : 0)
        }
        return perPacket * configuration.mediaPacketCount
    }

    static func receiveRequest(
        configuration: ExternalConnectorSessionConfiguration,
        expectedReceiveCount: Int,
        payloadRegistry: UltraGridRTPPayloadRegistry,
        deadlineNanoseconds: UInt64? = nil,
        previewAdapter: UltraGridRawVideoPreviewAdapter? = nil,
        audioPlayout: (any UltraGridReceiveAudioPlayout)? = nil
    ) throws -> UltraGridMediaReceiveRequest {
        let encryptionConfiguration = try UltraGridCompatibilityRuntimeConfiguration
            .encryptionConfiguration(configuration)
        var request = UltraGridMediaReceiveRequest(
            expectedDatagrams: expectedReceiveCount,
            localHost: configuration.localHost,
            peer: receivePeer(configuration),
            audioPort: configuration.audioPort,
            videoPort: configuration.videoPort,
            payloadRegistry: payloadRegistry,
            encryptionConfiguration: encryptionConfiguration,
            timeoutSeconds: configuration.durationSeconds,
            deadlineNanoseconds: deadlineNanoseconds,
            runUntilDeadline: configuration.usesDurationBoundedRuntime
        )
        request.previewAdapter = previewAdapter
        request.audioPlayout = audioPlayout
        return request
    }

    static func runtimeError(
        configuration: ExternalConnectorSessionConfiguration,
        expectedReceiveCount: Int,
        receivedDatagramCount: Int,
        analysis: RuntimeMediaAnalysis,
        sink: ExternalConnectorMediaSinkReport,
        stopped: Bool = false,
        videoSendFailure: String? = nil,
        tallies: UltraGridReceiveTallies = UltraGridReceiveTallies(),
        refusals: ExternalConnectorRefusals = ExternalConnectorRefusals()
    ) -> String? {
        if configuration.usesDurationBoundedRuntime, !configuration.dryRun, configuration.role.receives {
            let errors = ExternalConnectorReceiveJudgement.errors(
                connector: "UltraGrid",
                durationSeconds: configuration.durationSeconds,
                receivedDatagramCount: receivedDatagramCount,
                refusals: refusals,
                streams: receiveStreams(configuration, tallies),
                stopped: stopped
            ) + [videoSendFailure].compactMap { $0 }
            return errors.isEmpty ? nil : errors.joined(separator: "; ")
        }
        let errors = [
            // A stopped session has not failed to receive what there was no time for.
            stopped ? nil : receiveCountError(
                configuration: configuration,
                expectedReceiveCount: expectedReceiveCount,
                receivedDatagramCount: receivedDatagramCount,
                sink: sink
            ),
            rejectedSinkError(sink),
            videoRecoveryError(analysis),
            videoReassemblyError(analysis),
            videoSendFailure
        ].compactMap { $0 }
        return errors.isEmpty ? nil : errors.joined(separator: "; ")
    }

    private static func receiveStreams(
        _ configuration: ExternalConnectorSessionConfiguration,
        _ tallies: UltraGridReceiveTallies
    ) -> [ExternalConnectorReceiveJudgement.Stream] {
        var streams: [ExternalConnectorReceiveJudgement.Stream] = []
        if configuration.mediaMode.hasAudio {
            streams.append(.init(
                unit: "audio blocks",
                expected: tallies.audioBlocksExpected,
                usable: tallies.audioBlocksUsable,
                minimumSample: ExternalConnectorReceiveJudgement.minimumAudioSample(configuration)
            ))
        }
        if configuration.mediaMode.hasVideo {
            streams.append(.init(
                unit: "video frames",
                expected: tallies.videoFramesExpected,
                usable: tallies.videoFramesUsable
            ))
        }
        return streams
    }

    static func rejectedSinkError(_ sink: ExternalConnectorMediaSinkReport) -> String? {
        guard sink.rejectedMediaCount > 0 else { return nil }
        return "UltraGrid receive playout rejected \(sink.rejectedMediaCount) media packet(s)"
    }

    static func receiveCountError(
        configuration: ExternalConnectorSessionConfiguration,
        expectedReceiveCount: Int,
        receivedDatagramCount: Int,
        sink: ExternalConnectorMediaSinkReport
    ) -> String? {
        guard configuration.role.receives,
              !configuration.usesDurationBoundedRuntime,
              receivedDatagramCount < expectedReceiveCount,
              !fecRecoveredVideo(configuration: configuration, sink: sink) else {
            return nil
        }
        return "received \(receivedDatagramCount) of \(expectedReceiveCount) expected UltraGrid RTP/MVTP datagrams"
    }

    static func fecRecoveredVideo(
        configuration: ExternalConnectorSessionConfiguration,
        sink: ExternalConnectorMediaSinkReport
    ) -> Bool {
        configuration.ultraGridFECMode != .none
            && configuration.mediaMode == .video
            && sink.videoFrameCount > 0
    }

    static func videoRecoveryError(_ analysis: RuntimeMediaAnalysis) -> String? {
        analysis.videoFrameRecoveryFailed
            ? "UltraGrid video fragment recovery failed before frame reassembly"
            : nil
    }

    static func videoReassemblyError(_ analysis: RuntimeMediaAnalysis) -> String? {
        guard !analysis.videoFrameRecoveryFailed,
              analysis.videoFrameReassemblyFailures > 0 else {
            return nil
        }
        return "UltraGrid video frame reassembly failed for \(analysis.videoFrameReassemblyFailures) frame(s)"
    }

    static func mediaReport(_ context: RuntimeMediaReportContext) -> UltraGridCompatibilityMediaReport {
        UltraGridRuntimeMediaReportBuilder(context: context).report()
    }

    /// A configured peer limits the sender in every topology role.
    static func receivePeer(_ configuration: ExternalConnectorSessionConfiguration) -> String {
        return configuration.peer.isEmpty ? "0.0.0.0" : configuration.peer
    }

    static func topologyReport(
        _ configuration: ExternalConnectorSessionConfiguration
    ) throws -> UltraGridTopologyReport {
        let peerRequired = ultraGridPeerRequired(configuration)
        guard !peerRequired || !configuration.peer.isEmpty else {
            throw ExternalConnectorSessionError.connectorRequiresPeerForTx(.mvtpUltraGrid)
        }
        let state: UltraGridTopologyState
        let notes: String
        switch (configuration.ultraGridTopologyMode, configuration.ultraGridTopologyRole) {
        case (.directPeer, .direct):
            state = .directPeerReady
            notes = "Direct UltraGrid peer topology; bounded runtime evidence remains PARTIAL " +
                "until measured peer route evidence exists."
        case (.serverClient, .server):
            state = .serverListening
            notes = "Server-client UltraGrid topology; server endpoint listens for a client " +
                "source and does not claim NAT traversal evidence."
        case (.serverClient, .client):
            state = .clientReady
            notes = "Server-client UltraGrid topology; client endpoint requires a configured " +
                "server peer and remains PARTIAL without field route evidence."
        default:
            throw ExternalConnectorSessionError.unsupportedRuntimeMode(
                "ultragrid-topology-\(configuration.ultraGridTopologyMode.rawValue)-" +
                    "\(configuration.ultraGridTopologyRole.rawValue)"
            )
        }
        return UltraGridTopologyReport(
            mode: configuration.ultraGridTopologyMode,
            role: configuration.ultraGridTopologyRole,
            state: state,
            peerRequired: peerRequired,
            peerConfigured: !configuration.peer.isEmpty,
            localHost: configuration.localHost,
            peer: configuration.peer,
            notes: notes
        )
    }
}
