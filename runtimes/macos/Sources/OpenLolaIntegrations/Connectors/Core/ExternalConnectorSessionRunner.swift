import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Parses session commands, validates connector settings, and dispatches the selected runtime path.
import Foundation

/// Owns the execution lifecycle for external connector session.
public enum ExternalConnectorSessionRunner {
    /// Cancelling `cancellation` ends the session early; it then ends as it would at its deadline.
    public static func run(
        configuration: ExternalConnectorSessionConfiguration,
        cancellation: LoLaSessionCancellation = LoLaSessionCancellation()
    ) throws -> ExternalConnectorSessionReport {
        try run(
            configuration: configuration,
            processRunner: RealExternalConnectorProcessRunner(),
            cancellation: cancellation
        )
    }

        static func run(
        configuration: ExternalConnectorSessionConfiguration,
        processRunner: any ExternalConnectorProcessRunning,
        loLaControlReady: (@Sendable () -> Void)? = nil,
        cancellation: LoLaSessionCancellation = LoLaSessionCancellation()
    ) throws -> ExternalConnectorSessionReport {
        var plan = try ExternalConnectorLaunchPlan.build(configuration: configuration)
        let capturedAt = ISO8601DateFormatter().string(from: Date())
        let diagnosticLoLaMedia = makeDiagnosticLoLaMediaSessionEvidence(configuration)

        if configuration.dryRun {
            return makeDryRunReport(
                configuration: configuration,
                plan: plan,
                capturedAt: capturedAt,
                diagnosticLoLaMedia: diagnosticLoLaMedia
            )
        }

        var configuration = configuration
        if plan.launchKind == .internalUltraGridMvtp || plan.launchKind == .internalJackTripAudio {
            // Resolved before a device, a camera, a window or a child process is opened.
            do {
                configuration = try resolvingExternalConnectorPeer(configuration, cancellation: cancellation)
                plan.peer = configuration.peer
            } catch {
                return makeUnresolvedPeerReport(
                    configuration: configuration, capturedAt: capturedAt, plan: plan,
                    error: error, stopReason: cancellation.reason
                )
            }
        }

        switch plan.launchKind {
        case .internalLoLaControl, .internalLoLaControlUdp:
            return try runLoLaControlSession(
                configuration: configuration,
                capturedAt: capturedAt,
                plan: plan,
                diagnosticLoLaMedia: diagnosticLoLaMedia,
                loLaControlReady: loLaControlReady,
                cancellation: cancellation
            )
        case .internalUltraGridMvtp:
            return runUltraGridMvtpSession(
                configuration: configuration,
                capturedAt: capturedAt,
                plan: plan,
                cancellation: cancellation.makeChild()
            )
        case .internalJackTripAudio:
            return runJackTripAudioSession(
                configuration: configuration,
                capturedAt: capturedAt,
                plan: plan,
                processRunner: processRunner,
                cancellation: cancellation.makeChild()
            )
        case .externalProcess:
            // Only stored reports name this launch kind; no plan builder makes it.
            throw ExternalConnectorSessionError.unsupportedRuntimeMode("external-process-launch")
        }
    }

}

private func makeDiagnosticLoLaMediaSessionEvidence(
        _ configuration: ExternalConnectorSessionConfiguration
    ) -> LoLaCompatibilityMediaSessionReport? {
        do {
            return try makeLoLaMediaSessionEvidence(configuration, allowRealMedia: false)
        } catch {
            return loLaMediaRuntimeFailureReport(configuration: configuration, error: error)
        }
    }

private func makeDryRunReport(
        configuration: ExternalConnectorSessionConfiguration,
        plan: ExternalConnectorLaunchPlan,
        capturedAt: String,
        diagnosticLoLaMedia: LoLaCompatibilityMediaSessionReport?
    ) -> ExternalConnectorSessionReport {
        { () -> ExternalConnectorSessionReport in
  var input = ExternalConnectorSessionReportInput(
    id: "external-connector-\(configuration.connector.rawValue)-\(configuration.role.rawValue)-dry-run",
    capturedAt: capturedAt,
    connector: configuration.connector,
    role: configuration.role,
    dryRun: true,
    plan: plan,
    verdict: .partial,
    notes: "Dry run only. The connector plan is protocol-aware, but no endpoint was launched or observed."
  )
  input.process = nil
  input.auxiliaryProcesses = []
  input.lolaControl = nil
  input.lolaMedia = diagnosticLoLaMedia
  return ExternalConnectorSessionReport(input)
}()
    }

private func runLoLaControlSession(
        configuration: ExternalConnectorSessionConfiguration,
        capturedAt: String,
        plan: ExternalConnectorLaunchPlan,
        diagnosticLoLaMedia: LoLaCompatibilityMediaSessionReport?,
        loLaControlReady: (@Sendable () -> Void)?,
        cancellation: LoLaSessionCancellation
    ) throws -> ExternalConnectorSessionReport {
 var attempt = try runLoLaControlExchangeAttempt(
configuration: configuration,
onReceiveReady: loLaControlReady,
cancellation: cancellation
)
if attempt.isStopped {
return stoppedLoLaControlSessionReport(
context: LoLaControlSessionReportContext(
configuration: configuration,
capturedAt: capturedAt,
plan: plan,
attempt: attempt
),
diagnosticLoLaMedia: diagnosticLoLaMedia
)
}
if let runtimeError = attempt.runtimeError {
let context = LoLaControlSessionReportContext(
configuration: configuration,
capturedAt: capturedAt,
plan: plan,
attempt: attempt
)
return failedLoLaControlSessionReport(
context: context,
diagnosticLoLaMedia: diagnosticLoLaMedia,
runtimeError: runtimeError
)
}
        let retryResponderMonitor = LoLaControlRetryResponderMonitor()
        let startedRetryResponder = shouldStartLoLaControlRetryResponder(configuration: configuration)
            ? startLoLaControlRetryResponder(
                configuration: configuration,
                terminalSession: attempt.terminalSession,
                monitor: retryResponderMonitor
            )
            : nil
        let lolaMedia: LoLaCompatibilityMediaSessionReport?
        do {
            lolaMedia = try makeLoLaMediaSessionEvidence(
                configuration,
                allowRealMedia: true,
                cancellation: attempt.terminalSession?.cancellation
            )
        } catch {
            lolaMedia = loLaMediaRuntimeFailureReport(configuration: configuration, error: error)
        }
        let mediaRuntimeError = lolaMediaRuntimeError(lolaMedia)
// Read before finish(), which records its own "session ended" cancellation.
let stopReason = attempt.terminalSession?.cancellation.reason
let cleanupRuntimeError = attempt.terminalSession?.finish(exchange: &attempt.exchange)
// The control port is free only once the responder has closed its socket; a next session binds it.
_ = retryResponderMonitor.loopRunning.wait(timeout: .now() + 1)
let retryResponder = startedRetryResponder.map(retryResponderMonitor.annotate)
let runtimeError = lolaCombinedRuntimeError([
mediaRuntimeError,
retryResponder?.runtimeError,
cleanupRuntimeError
])
let context = LoLaControlSessionReportContext(
configuration: configuration,
capturedAt: capturedAt,
plan: plan,
attempt: attempt
)
return successfulLoLaControlSessionReport(
context: context,
retryResponder: retryResponder,
lolaMedia: lolaMedia,
runtimeError: runtimeError,
stopReason: stopReason
)
}

private struct LoLaControlSessionReportContext {
 let configuration: ExternalConnectorSessionConfiguration
 let capturedAt: String
 let plan: ExternalConnectorLaunchPlan
 let attempt: LoLaControlExchangeAttempt
}

private func failedLoLaControlSessionReport(
    context: LoLaControlSessionReportContext,
    diagnosticLoLaMedia: LoLaCompatibilityMediaSessionReport?,
    runtimeError: String
) -> ExternalConnectorSessionReport {
 let configuration = context.configuration
return { () -> ExternalConnectorSessionReport in
  var input = ExternalConnectorSessionReportInput(
    id: "external-connector-lola-\(configuration.role.rawValue)-control-fail",
    capturedAt: context.capturedAt,
    connector: configuration.connector,
    role: configuration.role,
    dryRun: false,
    plan: context.plan,
    verdict: .fail,
    notes: appendLoLaControlNetworkPreflightNote(
            "LoLa control \(configuration.controlTransport.rawValue.uppercased()) was attempted, "
                + "and the partial sent/received control exchange was recorded before failure."
                + (diagnosticLoLaMedia == nil
                    ? "" : " Source-level A/V media envelope evidence is still attached for diagnostics."),
            configuration: configuration
        )
  )
  input.process = nil
  input.auxiliaryProcesses = []
  input.lolaControl = context.attempt.exchange
  input.lolaMedia = diagnosticLoLaMedia
  input.runtimeError = runtimeError
  input.outcome = .from(runtimeError: runtimeError, stopReason: nil)
  return ExternalConnectorSessionReport(input)
}()
}
/// The operator stopped the session before the peer and this side had agreed: no failure, and no media.
private func stoppedLoLaControlSessionReport(
    context: LoLaControlSessionReportContext,
    diagnosticLoLaMedia: LoLaCompatibilityMediaSessionReport?
) -> ExternalConnectorSessionReport {
    let configuration = context.configuration
    var input = ExternalConnectorSessionReportInput(
        id: "external-connector-lola-\(configuration.role.rawValue)-control-stopped",
        capturedAt: context.capturedAt,
        connector: configuration.connector,
        role: configuration.role,
        dryRun: false,
        plan: context.plan,
        verdict: .partial,
        notes: "The session was stopped before the LoLa control handshake completed; the partial exchange "
            + "is recorded and no media was started."
    )
    input.lolaControl = context.attempt.exchange
    input.lolaMedia = diagnosticLoLaMedia
    input.outcome = .from(runtimeError: nil, stopReason: externalConnectorOperatorStopReason)
    return ExternalConnectorSessionReport(input)
}

private func successfulLoLaControlSessionReport(
    context: LoLaControlSessionReportContext,
    retryResponder: LoLaControlRetryResponderReport?,
    lolaMedia: LoLaCompatibilityMediaSessionReport?,
    runtimeError: String?,
    stopReason: String?
) -> ExternalConnectorSessionReport {
 let configuration = context.configuration
return { () -> ExternalConnectorSessionReport in
  var input = ExternalConnectorSessionReportInput(
    id: "external-connector-lola-\(configuration.role.rawValue)-control-run",
    capturedAt: context.capturedAt,
    connector: configuration.connector,
    role: configuration.role,
    dryRun: false,
    plan: context.plan,
    verdict: runtimeError == nil ? .partial : .fail,
    notes: appendLoLaControlNetworkPreflightNote(
            "LoLa control \(configuration.controlTransport.rawValue.uppercased()) was exercised "
                + "from local reverse-engineering facts and source-level A/V media envelope "
                + "evidence was attached. Media byte compatibility remains PARTIAL until "
                + "captured Windows LoLa packets validate the payload grammar.",
            configuration: configuration
        )
  )
  input.process = nil
  input.auxiliaryProcesses = []
  input.lolaControl = context.attempt.exchange
  input.lolaControlRetryResponder = retryResponder
  input.lolaMedia = lolaMedia
  input.runtimeError = runtimeError
  input.outcome = .from(runtimeError: runtimeError, stopReason: stopReason)
  return ExternalConnectorSessionReport(input)
}()
}

private func runUltraGridMvtpSession(
        configuration: ExternalConnectorSessionConfiguration,
        capturedAt: String,
        plan: ExternalConnectorLaunchPlan,
        cancellation: LoLaSessionCancellation
    ) -> ExternalConnectorSessionReport {
        let ultraGridMedia: UltraGridCompatibilityMediaReport
        do {
            ultraGridMedia = try UltraGridCompatibilityRunner.run(
                configuration: configuration,
                cancellation: cancellation
            )
        } catch {
            return { () -> ExternalConnectorSessionReport in
  var input = ExternalConnectorSessionReportInput(
    id: "external-connector-mvtp-ultragrid-\(configuration.role.rawValue)-native-fail",
    capturedAt: capturedAt,
    connector: configuration.connector,
    role: configuration.role,
    dryRun: false,
    plan: plan,
    verdict: .fail,
    notes: "Swift-native UltraGrid RTP/MVTP runtime failed before bounded media evidence could be "
                    + "recorded."
  )
  input.process = nil
  input.auxiliaryProcesses = []
  input.lolaControl = nil
  input.ultraGridMedia = nil
  input.runtimeError = String(describing: error)
  input.outcome = .from(runtimeError: input.runtimeError, stopReason: nil)
  return ExternalConnectorSessionReport(input)
}()
        }
        return { () -> ExternalConnectorSessionReport in
  var input = ExternalConnectorSessionReportInput(
    id: "external-connector-mvtp-ultragrid-\(configuration.role.rawValue)-native-run",
    capturedAt: capturedAt,
    connector: configuration.connector,
    role: configuration.role,
    dryRun: false,
    plan: plan,
    verdict: ultraGridMedia.verdict,
    notes: "Swift-native UltraGrid RTP/MVTP media was exercised for the bounded session. PASS still "
                + "requires measured UltraGrid peer evidence, route evidence, and audio/video timing "
                + "evidence."
  )
  input.process = nil
  input.auxiliaryProcesses = []
  input.lolaControl = nil
  input.ultraGridMedia = ultraGridMedia
  input.runtimeError = ultraGridMedia.runtimeError
  input.outcome = .from(runtimeError: input.runtimeError, stopReason: cancellation.reason)
  return ExternalConnectorSessionReport(input)
}()
    }

private final class ExternalAuxiliaryProcessResultBox: @unchecked Sendable {
    var results: [ExternalConnectorProcessResult] = [] // written before group.leave, read after group.wait
}

private func runJackTripAudioSession(
        configuration: ExternalConnectorSessionConfiguration,
        capturedAt: String,
        plan: ExternalConnectorLaunchPlan,
        processRunner: any ExternalConnectorProcessRunning,
        cancellation: LoLaSessionCancellation
    ) -> ExternalConnectorSessionReport {
        let jackTripMedia: JackTripCompatibilityMediaReport
        if let identityError = jackTripAuxiliaryVideoIdentityError(plan, cancellation: cancellation) {
            return failedJackTripAudioSessionReport(
                configuration: configuration,
                capturedAt: capturedAt,
                plan: plan,
                auxiliaryProcesses: [],
                runtimeError: identityError
            )
        }
        // Auxiliary (video) processes and native audio overlap in time; both are joined before reporting.
        let auxiliaryBox = ExternalAuxiliaryProcessResultBox()
        let auxiliaryGroup = DispatchGroup()
        let auxiliaryCancellation = cancellation.makeChild()
        auxiliaryGroup.enter()
        DispatchQueue.global().async {
            auxiliaryBox.results = runExternalAuxiliaryProcessGroup(
                plan: plan,
                durationSeconds: configuration.durationSeconds,
                processRunner: processRunner,
                cancellation: auxiliaryCancellation
            )
            auxiliaryGroup.leave()
        }
        // A stop, or the peer's stop packet, ends the video together with the audio.
        let nativeResult = Result {
            try JackTripCompatibilityRunner.run(configuration: configuration, cancellation: cancellation)
        }
        // Without audio the session is over; the picture must not run on until its planned end.
        if case .failure = nativeResult {
            auxiliaryCancellation.cancel(reason: "the audio of the session failed")
        }
        auxiliaryGroup.wait()
        let auxiliaryProcesses = auxiliaryBox.results
        do {
            jackTripMedia = try nativeResult.get()
        } catch {
            let auxiliaryRuntimeError = externalAuxiliaryProcessRuntimeError(auxiliaryProcesses)
            let errors = [
                String(describing: error),
                auxiliaryRuntimeError
            ].compactMap { $0 }
            return failedJackTripAudioSessionReport(
                configuration: configuration,
                capturedAt: capturedAt,
                plan: plan,
                auxiliaryProcesses: auxiliaryProcesses,
                runtimeError: errors.joined(separator: "; ")
            )
        }
        let auxiliaryRuntimeError = externalAuxiliaryProcessRuntimeError(auxiliaryProcesses)
let runtimeError = [
jackTripMedia.runtimeError,
auxiliaryRuntimeError
].compactMap { $0 }.joined(separator: "; ")
let context = JackTripSessionReportContext(
configuration: configuration,
capturedAt: capturedAt,
plan: plan,
auxiliaryProcesses: auxiliaryProcesses,
stopReason: cancellation.reason
)
return successfulJackTripAudioSessionReport(
context: context,
jackTripMedia: jackTripMedia,
runtimeError: runtimeError
)
}

// A Python `uv` earlier on PATH must fail the run before the audio session starts, not after it.
private func jackTripAuxiliaryVideoIdentityError(
    _ plan: ExternalConnectorLaunchPlan,
    cancellation: LoLaSessionCancellation
) -> String? {
    for auxiliary in plan.auxiliaryProcesses {
        let probe = runExternalConnectorExecutableProbe(
            executable: auxiliary.executable, arguments: ["-h"], cancellation: cancellation
        )
        // A probe that the stop cut short says nothing about the executable; nothing is launched any more.
        guard !cancellation.isCancelled else { return nil }
        let identity = detectedExternalConnectorExecutableIdentity(probe)
        if identity != .ultraGrid {
            let detected = probe.terminatedAfterDuration
                ? "no answer to -h within the probe timeout" : "detected \(identity.rawValue)"
            return "auxiliary video executable \(auxiliary.executable) is not UltraGrid uv "
                + "(\(detected)); pass the absolute UltraGrid uv path with --video-executable"
        }
    }
    return nil
}

private func failedJackTripAudioSessionReport(
    configuration: ExternalConnectorSessionConfiguration,
    capturedAt: String,
    plan: ExternalConnectorLaunchPlan,
    auxiliaryProcesses: [ExternalConnectorProcessResult],
    runtimeError: String
) -> ExternalConnectorSessionReport {
    { () -> ExternalConnectorSessionReport in
  var input = ExternalConnectorSessionReportInput(
    id: "external-connector-jacktrip-\(configuration.role.rawValue)-native-fail",
    capturedAt: capturedAt,
    connector: configuration.connector,
    role: configuration.role,
    dryRun: false,
    plan: plan,
    verdict: .fail,
    notes: "Swift-native JackTrip UDP audio runtime failed before bounded media evidence could be "
            + "recorded."
  )
  input.process = nil
  input.auxiliaryProcesses = auxiliaryProcesses
  input.lolaControl = nil
  input.jackTripMedia = nil
  input.runtimeError = runtimeError
  input.outcome = .from(runtimeError: runtimeError, stopReason: nil)
  return ExternalConnectorSessionReport(input)
}()
}

private struct JackTripSessionReportContext {
let configuration: ExternalConnectorSessionConfiguration
let capturedAt: String
let plan: ExternalConnectorLaunchPlan
let auxiliaryProcesses: [ExternalConnectorProcessResult]
let stopReason: String?
}

private func successfulJackTripAudioSessionReport(
    context: JackTripSessionReportContext,
    jackTripMedia: JackTripCompatibilityMediaReport,
    runtimeError: String
) -> ExternalConnectorSessionReport {
let configuration = context.configuration
return { () -> ExternalConnectorSessionReport in
  var input = ExternalConnectorSessionReportInput(
    id: "external-connector-jacktrip-\(configuration.role.rawValue)-native-run",
    capturedAt: context.capturedAt,
    connector: configuration.connector,
    role: configuration.role,
    dryRun: false,
    plan: context.plan,
    verdict: runtimeError.isEmpty ? jackTripMedia.verdict : .fail,
    notes: "Swift-native JackTrip UDP audio was exercised for the bounded session. PASS still "
            + "requires measured JackTrip peer evidence, route evidence, and audio timing evidence."
  )
  input.process = nil
  input.auxiliaryProcesses = context.auxiliaryProcesses
  input.lolaControl = nil
  input.jackTripMedia = jackTripMedia
  input.runtimeError = runtimeError.isEmpty ? nil : runtimeError
  input.outcome = .from(runtimeError: input.runtimeError, stopReason: context.stopReason)
  return ExternalConnectorSessionReport(input)
}()
}
