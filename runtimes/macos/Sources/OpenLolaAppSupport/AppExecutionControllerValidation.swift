// Validates AppExecutionControllerValidation acceptance rules, keeping failure policy close to its contract rather than the runtime path.
import Foundation
import OpenLolaCore

@MainActor
extension AppExecutionController {
    func validateReport(operatorSurface: NativeAppShellOperatorPrototypeState) {
        guard process == nil, !isRunning, phase != .validationRunning else {
            lastError = "Cannot validate while a run is active."
            return
        }
        resetValidationResult()
        lastCommand = []
        stopWasRequested = false
        guard requireValidationReadiness(operatorSurface: operatorSurface) else {
            return
        }
        do {
            let arguments = try prepareValidationContext(operatorSurface: operatorSurface)
            if sessionToken == nil, let path = currentRuntimeEvidenceReportPath() {
                sessionToken = restorableSessionToken(reportPath: path)
            }
            runOneShot(arguments: arguments) { [weak self] exitCode in
                self?.finishValidation(exitCode: exitCode)
            }
        } catch {
            lastError = AppRunFailureMessage.describe(error)
            status = "Validation unavailable."
            phase = .validationFailed
        }
    }
    func validationReadiness(operatorSurface: NativeAppShellOperatorPrototypeState) -> AppValidationReadiness {
        switch operatorSurface.sessionMode.appExecutionRoute {
        case .directMacPeer:
            return validationReadiness(.directMacPeer, reportPath: settings.supervisorReportPath)
        case .windowsLoLa:
            return validationReadiness(.windowsLoLa, reportPath: operatorSurface.windowsLoLaPeerFields.outputPath)
        case .externalConnector(let connector):
            return validationReadiness(
                .externalConnector(connector),
                reportPath: operatorSurface.externalConnectorFields(connector: connector).outputPath
            )
        case .unsupportedExternalConnector(let reason):
            return .unsupported(reason)
        }
    }
    func requireValidationReadiness(operatorSurface: NativeAppShellOperatorPrototypeState) -> Bool {
        applyValidationReadiness(validationReadiness(operatorSurface: operatorSurface))
    }
    func applyValidationReadiness(_ readiness: AppValidationReadiness) -> Bool {
        if readiness.isReady {
            return true
        }
        lastError = readiness.unavailableMessage
        status = "Validation unavailable."
        phase = .validationFailed
        return false
    }
    func prepareValidationContext(operatorSurface: NativeAppShellOperatorPrototypeState) throws -> [String] {
        switch operatorSurface.sessionMode.appExecutionRoute {
        case .directMacPeer:
            executionKind = .directMacPeer
            externalConnectorReportPath = nil
            return try settings.validatorArguments(
                executablePath: AppExecutablePathResolver.verifiedPath(
                    operatorSurface.directPeerCommandFields.executablePath
                )
            )
        case .windowsLoLa:
            let resolvedWindowsExecutable = try AppExecutablePathResolver.verifiedPath(
                operatorSurface.windowsLoLaPeerFields.executablePath
            )
            executionKind = .windowsLoLa
            externalConnectorReportPath = operatorSurface.windowsLoLaPeerFields.outputPath
            return try operatorSurface.windowsLoLaValidatorArguments(executablePath: resolvedWindowsExecutable)
        case .externalConnector(let connector):
            let fields = operatorSurface.externalConnectorFields(connector: connector)
            let resolvedExecutable = try AppExecutablePathResolver.verifiedPath(fields.executablePath)
            executionKind = .externalConnector(connector)
            externalConnectorReportPath = fields.outputPath
            return try operatorSurface.externalConnectorValidatorArguments(
                connector: connector,
                executablePath: resolvedExecutable
            )
        case .unsupportedExternalConnector:
            executionKind = .unsupportedExternalConnector
            externalConnectorReportPath = nil
            throw NativeAppShellSurfaceValidationError.invalidCommandField("sessionMode")
        }
    }
    /// Three outcomes: passed, completed with partial evidence, and failed. A stopped validation is none of them.
    func finishValidation(exitCode: Int) {
        if stopWasRequested {
            stopWasRequested = false
            finishReport(stopRequested: lastRunEnding == .stopped)
            status = "Validation stopped."
            phase = .stopRequested
            return
        }
        lastValidationExitCode = exitCode
        lastValidationFinishedAt = ISO8601DateFormatter().string(from: Date())
        finishReport(stopRequested: lastRunEnding == .stopped, validationExitCode: exitCode)
        guard exitCode == 0 else {
            failValidation(
                status: "Validation failed.",
                message: AppRunFailureMessage.make(
                    subject: "Validation failed",
                    exitCode: Int32(exitCode),
                    stderrTail: AppRunFailureMessage.stderrTail(atPath: validationStderrPath),
                    stderrPath: validationStderrPath
                )
            )
            return
        }
        guard hasValidatedRuntimeEvidence || currentRunReportOutcome() == .succeeded else {
            failValidation(status: "Validation evidence incomplete.", message: validationEvidenceErrorMessage())
            return
        }
        switch lastRunEnding {
        case .failed:
            lastValidationResult = .partial
            status = "Report valid. The run failed."
            phase = .runFailed
            recordError("The run this report belongs to failed.\nFull log: \(stderrPath)")
        case .stopped:
            lastValidationResult = .partial
            status = "Report valid. The run was stopped before it completed."
            phase = .stopRequested
        case .completed, nil:
            finishValidRunValidation()
        }
    }

    private func finishValidRunValidation() {
        if hasValidatedRuntimeEvidence {
            lastValidationResult = .passed
            status = "Validation passed."
            phase = .validationPassed
            return
        }
        lastValidationResult = .partial
        phase = .validationPartial
        if currentReportIsDryRun {
            status = "Report valid. Dry run: nothing was executed."
        } else {
            let lead = lastRunEnding == .completed ? "Completed." : "Report valid."
            status = "\(lead) Partial evidence: \(partialEvidenceReason)"
        }
    }

    private func failValidation(status failure: String, message: String) {
        lastValidationResult = .failed
        status = failure
        phase = .validationFailed
        recordError(message)
    }

    private var currentReportIsDryRun: Bool {
        if case .directMacPeer = executionKind {
            guard let path = currentRuntimeEvidenceReportPath(),
                  let report = try? DirectPeerTwoPeerLocalRunReport.readValidated(fromPath: path) else {
                return false
            }
            return !report.executed
        }
        return lastExternalConnectorReport?.dryRun == true
    }

    /// The reason the current report gives for not being a PASS.
    private var partialEvidenceReason: String {
        if case .directMacPeer = executionKind {
            if let reason = lastLatencyMetrics?.evidenceStatusMessage {
                return reason
            }
            let path = currentRuntimeEvidenceReportPath() ?? ""
            return (try? DirectPeerTwoPeerLocalRunReport.readValidated(fromPath: path))?.notes
                ?? "no measured peer evidence"
        }
        return lastExternalConnectorReport?.runtimeEvidenceStatusMessage ?? "no measured endpoint evidence"
    }
    func validationEvidenceErrorMessage() -> String {
        switch executionKind {
        case .directMacPeer:
            return directMacPeerValidationEvidenceErrorMessage()
        case .windowsLoLa:
            return externalConnectorValidationEvidenceErrorMessage()
        case .externalConnector:
            return externalConnectorValidationEvidenceErrorMessage()
        case .unsupportedExternalConnector:
            return "Unsupported external connector route cannot be launched from this app."
        }
    }
    func directMacPeerValidationEvidenceErrorMessage() -> String {
        let evidenceState = AppRuntimeEvidenceScope.hasValidatedRuntimeEvidenceState(
            executionKind: executionKind,
            validationExitCode: lastValidationExitCode,
            directPeerLatencyMetrics: lastLatencyMetrics,
            externalConnectorReport: lastExternalConnectorReport,
            reportPath: currentRuntimeEvidenceReportPath(),
            currentSessionToken: sessionToken
        )
        if case .tokenReadError(let error) = evidenceState {
            return "Validated supervisor session token unreadable: \(error)"
        }
        if evidenceState == .staleReport {
            return "Validated supervisor report is older than the current session token: "
            + settings.supervisorReportPath
        }
        if let metrics = lastLatencyMetrics, metrics.isPartial {
            return "Supervisor evidence incomplete: \(metrics.evidenceStatusMessage ?? "partial peer reports")"
        }
        return "Validated supervisor report missing or unreadable: \(settings.supervisorReportPath)"
    }
    func externalConnectorValidationEvidenceErrorMessage() -> String {
        if let report = lastExternalConnectorReport {
            return "External connector evidence incomplete: \(report.runtimeEvidenceStatusMessage)"
        }
        return "Validated external connector report missing or unreadable: \(externalConnectorReportPath ?? "unset")"
    }
    func executablePathFromCommand() throws -> String {
        guard let executablePath = lastCommand.first else {
            throw AppExecutablePathResolutionError(
                resolution: .unavailable(path: "unset", reason: "no verified command has been prepared")
            )
        }
        return executablePath
    }
    func validatorArgumentsFromCurrentExecution() throws -> [String] {
        switch executionKind {
        case .directMacPeer:
            return try settings.validatorArguments(executablePath: executablePathFromCommand())
        case .windowsLoLa:
            return [
                try executablePathFromCommand(),
                "validate-external-connector-session-report",
                externalConnectorReportPath ?? ""
            ]
        case .externalConnector:
            return [
                try executablePathFromCommand(),
                "validate-external-connector-session-report",
                externalConnectorReportPath ?? ""
            ]
        case .unsupportedExternalConnector:
            return []
        }
    }
}
