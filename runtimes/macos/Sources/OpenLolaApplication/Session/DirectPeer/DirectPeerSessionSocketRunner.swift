import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Coordinates direct-peer session execution and its result lifecycle, keeping runtime side effects separate from protocol values and validation policy.
import Darwin
import Dispatch
import Foundation

/// Runs DirectPeerSessionSocketRunner while keeping its stateful execution separate from report validation.
public enum DirectPeerSessionSocketRunner {
    /// Runs one audio-only peer; a set `stopRequest` ends the packet exchange early with a PARTIAL report naming the signal.
    public static func runManualAddress(
        configuration: DirectPeerSessionManualRunConfiguration,
        onReady: (() -> Void)?,
        stopRequest: DirectPeerSessionStopRequest? = nil
    ) throws -> DirectPeerSessionReport {
        var context = try makeManualSocketRunContext(configuration)
        context.stopRequest = stopRequest
        defer {
            context.runner.shutdown(reason: "manual-address socket run complete")
            context.control.close()
        }
        let resourceRecorder = DirectPeerSessionResourceRecorder()
        resourceRecorder.start(attachingTo: &context.runner)
        defer { resourceRecorder.sampler.stop() }
        onReady?()

        try runManualRole(configuration.role, context: &context)
        var report = try manualAddressReport(configuration: configuration, context: context)
        resourceRecorder.finish(&report, runner: context.runner)
        if let stopRequest {
            report = stopRequest.annotating(report)
        }
        try report.validate()
        return report
    }

    private static func makeManualSocketRunContext(
        _ configuration: DirectPeerSessionManualRunConfiguration
    ) throws -> DirectPeerManualSocketRunContext {
        let validatedPacketCount = try validateManualRunConfiguration(configuration)
        let control = try DirectPeerSessionControlSocket.bindIPv4(
            host: configuration.localHost,
            port: configuration.controlPort,
            receiveTimeoutSeconds: configuration.timeoutSeconds
        )
        do {
            let runner = try PeerSessionRunner.boundIPv4(PeerSessionIPv4BindingRequest(
                peerID: configuration.localPeerID,
                remotePeerID: configuration.remotePeerID,
                localHost: configuration.localHost,
                controlEndpoint: control.endpoint,
                audioPort: configuration.audioPort,
                videoPort: configuration.videoPort,
                metricsPort: configuration.metricsPort,
                audioChannelCount: configuration.audioChannelCount,
                dscp: configuration.dscp
            ))
            return DirectPeerManualSocketRunContext(
                packetCount: validatedPacketCount,
                control: control,
                runner: runner,
                remoteControl: SessionNetworkEndpoint(
                    host: configuration.remoteHost,
                    port: configuration.remoteControlPort
                )
            )
        } catch {
            control.close()
            throw error
        }
    }

    private static func validateManualRunConfiguration(
        _ configuration: DirectPeerSessionManualRunConfiguration
    ) throws -> Int {
        let validatedPacketCount = try directPeerValidatedPacketCount(configuration.packetCount)
        guard configuration.audioChannelCount > 0 else {
            throw DirectPeerSessionSocketRunnerError.invalidAudioChannelCount(
                configuration.audioChannelCount
            )
        }
        guard configuration.timeoutSeconds > 0 else {
            throw DirectPeerSessionSocketRunnerError.invalidTimeoutSeconds(
                configuration.timeoutSeconds
            )
        }
        guard configuration.timeoutSeconds <= directPeerMaximumTimeoutSeconds else {
            throw DirectPeerSessionSocketRunnerError.invalidTimeoutSeconds(
                configuration.timeoutSeconds
            )
        }
        try configuration.validateManualNetworkShape()
        return validatedPacketCount
    }

    private static func runManualRole(
        _ role: DirectPeerSessionManualRole,
        context: inout DirectPeerManualSocketRunContext
    ) throws {
        var setup = DirectPeerSetupExchange(control: context.control, remote: context.remoteControl, role: role)
        switch role {
        case .initiator:
            try runManualInitiator(
                runner: &context.runner,
                setup: &setup,
                packetCount: context.packetCount,
                stopRequest: context.stopRequest
            )
        case .responder:
            try runManualResponder(
                runner: &context.runner,
                setup: &setup,
                packetCount: context.packetCount,
                stopRequest: context.stopRequest
            )
        }
    }

    private static func manualAddressReport(
        configuration: DirectPeerSessionManualRunConfiguration,
        context: DirectPeerManualSocketRunContext
    ) throws -> DirectPeerSessionReport {
        DirectPeerSessionReport(
            id: "m06-direct-p2p-\(configuration.role.rawValue)-\(Int(Date().timeIntervalSince1970))",
            capturedAt: ISO8601DateFormatter().string(from: Date()),
            configuration: try requireDirectPeerSessionConfiguration(context.runner.acceptedConfiguration),
            metrics: manualAddressMetrics(context),
            verdict: .partial,
            notes: "Manual-address direct P2P run exchanged control JSON over UDP and routed UDP media "
                + "between configured endpoints. PASS still requires direct-LAN two-machine packet capture, "
                + "DSCP, and physical audio evidence."
        )
    }

    private static func manualAddressMetrics(
        _ context: DirectPeerManualSocketRunContext
    ) -> DirectPeerSessionReportMetrics {
        DirectPeerSessionReportMetrics(
            traffic: manualAddressTrafficMetrics(context),
            control: manualAddressControlMetrics(context),
            remote: .init(),
            remoteResources: .init()
        )
    }

    private static func manualAddressTrafficMetrics(
        _ context: DirectPeerManualSocketRunContext
    ) -> DirectPeerSessionReportMetrics.Traffic {
        let transportMetrics = context.runner.transportMetrics()
        return .init(
            controlMessagesSent: context.runner.metrics.controlMessagesSent,
            packetsSent: context.runner.metrics.mediaPacketsSent,
            packetsReceived: context.runner.metrics.mediaPacketsReceived,
            packetsLost: transportMetrics.packetsLost,
            jitterMicroseconds: transportMetrics.jitterMicroseconds,
            audioPacketsRouted: context.runner.metrics.audioPacketsRouted,
            videoPacketsRouted: context.runner.metrics.videoPacketsRouted,
            recoveryEvents: context.runner.metrics.recoveryEvents
        )
    }

    private static func manualAddressControlMetrics(
        _ context: DirectPeerManualSocketRunContext
    ) -> DirectPeerSessionReportMetrics.Control {
        .init(
            audioPayloadsSentOnControlChannel: context.runner.metrics.audioPayloadsSentOnControlChannel,
            controlDatagramsSent: context.control.sentDatagrams,
            controlDatagramsReceived: context.control.receivedDatagrams,
            audioMetadataMessagesSent: context.runner.metrics.audioMetadataMessagesSent,
            audioMetadataMessagesReceived: context.runner.metrics.audioMetadataMessagesReceived,
            timingProbePacketsSent: context.runner.metrics.timingProbePacketsSent,
            timingProbePacketsReceived: context.runner.metrics.timingProbePacketsReceived,
            timingProbeMaxAgeMicroseconds: context.runner.metrics.timingProbeMaxAgeMicroseconds
        )
    }

    private static func runManualInitiator(
        runner: inout PeerSessionRunner,
        setup: inout DirectPeerSetupExchange,
        packetCount: Int,
        stopRequest: DirectPeerSessionStopRequest?
    ) throws {
        try completeInitiatorControlHandshake(runner: &runner, setup: &setup) { try $0.makeSessionProposal() }
        try finishManualSocketSession(
            runner: &runner,
            setup: &setup,
            packetCount: packetCount,
            stopRequest: stopRequest
        )
    }

    private static func runManualResponder(
        runner: inout PeerSessionRunner,
        setup: inout DirectPeerSetupExchange,
        packetCount: Int,
        stopRequest: DirectPeerSessionStopRequest?
    ) throws {
        try completeResponderControlHandshake(runner: &runner, setup: &setup)
        try finishManualSocketSession(
            runner: &runner,
            setup: &setup,
            packetCount: packetCount,
            stopRequest: stopRequest
        )
    }

    private static func finishManualSocketSession(
        runner: inout PeerSessionRunner,
        setup: inout DirectPeerSetupExchange,
        packetCount: Int,
        stopRequest: DirectPeerSessionStopRequest?
    ) throws {
        try publishAndExchangeAudioMetadata(runner: &runner, setup: &setup)
        try startAndExchangeMediaStart(runner: &runner, setup: &setup)
        try exchangeTimingProbe(runner: &runner)
        try exchangeAudioPackets(runner: &runner, packetCount: packetCount, stopRequest: stopRequest)
    }

}
