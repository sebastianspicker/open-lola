// Finalizes app execution reports, refreshes connector or capture artifacts, and records terminal errors at the UI-controller boundary.
import Foundation
import OpenLolaCore

@MainActor
extension AppExecutionController {
    func finishReport(stopRequested: Bool = false, validationExitCode: Int? = nil) {
        let validatorCommand: [String]
        do {
            validatorCommand = try validatorArgumentsFromCurrentExecution()
        } catch {
            validatorCommand = []
            recordError(AppRunFailureMessage.describe(error))
        }
        refreshExternalConnectorReport()
        let effectiveValidationExitCode = validationExitCode ?? lastValidationExitCode
        let directPeerLatencyMetrics = AppRuntimeEvidenceScope.directPeerSupervisorMetrics(
            executionKind: executionKind,
            validationExitCode: effectiveValidationExitCode,
            supervisorReportPath: settings.supervisorReportPath,
            currentSessionToken: sessionToken
        )
        let report = AppExecutionReportAssembler.make(AppExecutionReportDraft(
            command: runCommand ?? lastCommand,
            startedAt: runStartedAt ?? startedAt ?? ISO8601DateFormatter().string(from: Date()),
            exitCode: lastExitCode,
            stdoutPath: stdoutPath,
            stderrPath: stderrPath,
            stopRequested: stopRequested,
            validatorCommand: validatorCommand,
            validationExitCode: effectiveValidationExitCode,
            verdict: executionReportVerdict(
                validationExitCode: effectiveValidationExitCode,
                directPeerLatencyMetrics: directPeerLatencyMetrics
            ),
            notes: executionNotes
        ))
        lastReport = report
        lastLatencyMetrics = directPeerLatencyMetrics
        refreshCaptureReport()
        clearFinishedProcess()
    }
    func executionReportVerdict(
        validationExitCode: Int?,
        directPeerLatencyMetrics: AppLatencyHeroMetrics?
    ) -> MeasurementVerdict {
        guard validationExitCode == 0 else {
            return .partial
        }
        switch executionKind {
        case .directMacPeer:
            return directPeerLatencyMetrics?.supervisorVerdict ?? .partial
        case .windowsLoLa:
            return lastExternalConnectorReport?.verdict ?? .partial
        case .externalConnector:
            return lastExternalConnectorReport?.verdict ?? .partial
        case .unsupportedExternalConnector:
            return .partial
        }
    }
    func refreshExternalConnectorReport() {
        let loadedReport = AppExecutionReportLoader.externalConnectorReport(
            executionKind: executionKind,
            path: externalConnectorReportPath
        )
        lastExternalConnectorReport = loadedReport.report
        if let error = loadedReport.errorMessage {
            recordError(error)
        }
    }
    var executionNotes: String {
        switch executionKind {
        case .directMacPeer:
            return "App-supervised CLI execution. Real-world PASS remains gated by measured two-Mac evidence."
        case .windowsLoLa:
            return "App-supervised LoLa connector execution. "
            + "Real-world PASS remains gated by measured endpoint evidence."
        case .externalConnector(let connector):
            return "App-supervised \(connector.rawValue) connector execution. "
            + "Real-world PASS remains gated by measured endpoint evidence."
        case .unsupportedExternalConnector:
            return "External connector mode is selectable for planning only; this app did not launch it."
        }
    }
    func refreshCaptureReport() {
        let loadedReport = AppExecutionReportLoader.captureReport(
            executionKind: executionKind,
            supervisorReportPath: settings.supervisorReportPath
        )
        lastCaptureReport = loadedReport.report
        if let error = loadedReport.errorMessage {
            recordError(error)
        }
    }
    func currentRuntimeEvidenceReportPath() -> String? {
        switch executionKind {
        case .directMacPeer:
            return settings.supervisorReportPath
        case .windowsLoLa:
            return externalConnectorReportPath
        case .externalConnector:
            return externalConnectorReportPath
        case .unsupportedExternalConnector:
            return nil
        }
    }
    /// What the report written by the current run says; a report left by an earlier run does not count.
    func currentRunReportOutcome() -> AppRunReportOutcome {
        guard let path = currentRuntimeEvidenceReportPath(),
              FileManager.default.fileExists(atPath: path),
              AppRuntimeEvidenceScope.sessionTokenMatchResult(
                  reportPath: path,
                  currentSessionToken: sessionToken
              ) == .match else {
            return .noCurrentReport
        }
        if case .directMacPeer = executionKind {
            guard let report = try? DirectPeerTwoPeerLocalRunReport.readValidated(fromPath: path) else {
                return .noCurrentReport
            }
            return AppRunReportOutcome(supervisor: report)
        }
        guard let report = lastExternalConnectorReport else {
            return .noCurrentReport
        }
        return AppRunReportOutcome(connector: report)
    }
    func recordError(_ message: String) {
        errorLog.append(message)
        lastError = message
    }
}

enum AppRunReportOutcome: Equatable {
    case noCurrentReport
    case succeeded
    /// The first cause the report names.
    case failed(String)

    init(supervisor report: DirectPeerTwoPeerLocalRunReport) {
        if let peer = report.processResults.first(where: { ($0.exitCode ?? 0) != 0 }) {
            var message = "Peer \(peer.peerID) failed with exit code \(peer.exitCode ?? 0)."
            if let path = peer.stderrPath {
                // The peer's own last lines name the cause; the report itself names only a refusal.
                var lines = AppRunFailureMessage.lastLines(of: AppRunFailureMessage.stderrTail(atPath: path))
                if lines.isEmpty, let reason = peer.refusalReason {
                    lines = ["The other peer refused the session: \(reason)"]
                }
                message += lines.map { "\n" + $0 }.joined() + "\nFull log: \(path)"
            }
            self = .failed(message)
        } else if report.verdict == .fail {
            self = .failed(report.notes)
        } else {
            self = .succeeded
        }
    }

    init(connector report: ExternalConnectorSessionReport) {
        if let runtimeError = report.runtimeError {
            self = .failed(runtimeError)
        } else if report.verdict == .fail {
            self = .failed(report.outcome?.reason ?? report.notes)
        } else {
            self = .succeeded
        }
    }
}
