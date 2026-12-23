// Coordinates AppExecutionControllerLaunch application state, keeping UI actions and long-running execution in one observable boundary.
import Foundation
import OpenLolaCore

@MainActor
extension AppExecutionController {
    struct AppLaunchRequest {
        var arguments: [String]
        var runningStatus: String
        var dryRunStatus: String
    }
    @discardableResult
    func start(operatorSurface: NativeAppShellOperatorPrototypeState, execute: Bool) -> Bool {
        clearFinishedProcess()
        guard !isRunning else {
            lastError = "A run is already active."
            return false
        }
        lastCommand = []
        replacedEarlierRun = false
        do {
            let request = try launchRequest(operatorSurface: operatorSurface, execute: execute)
            if let preflightArguments = try connectionPreflightArguments(operatorSurface: operatorSurface, execute: execute) {
                try runConnectionPreflight(arguments: preflightArguments, request: request, execute: execute)
                return true
            }
            try launchProcess(
                arguments: request.arguments,
                execute: execute,
                runningStatus: request.runningStatus,
                dryRunStatus: request.dryRunStatus
            )
            return true
        } catch {
            let startError = AppRunFailureMessage.describe(error)
            lastError = startError
            status = "Run failed to start."
            phase = .failedToStart
            if replacedEarlierRun {
                lastRunEnding = .failed
            }
            errorLog = []
            recordError(startError)
            return false
        }
    }
    func launchRequest(
        operatorSurface: NativeAppShellOperatorPrototypeState,
        execute: Bool
    ) throws -> AppLaunchRequest {
        switch operatorSurface.sessionMode.appExecutionRoute {
        case .directMacPeer:
            return try directMacPeerLaunchRequest(operatorSurface: operatorSurface, execute: execute)
        case .windowsLoLa:
            return try windowsLoLaLaunchRequest(operatorSurface: operatorSurface, execute: execute)
        case .externalConnector(let connector):
            return try externalConnectorLaunchRequest(
                operatorSurface: operatorSurface,
                connector: connector,
                execute: execute
            )
        case .unsupportedExternalConnector:
            executionKind = .unsupportedExternalConnector
            externalConnectorReportPath = nil
            throw NativeAppShellSurfaceValidationError.invalidCommandField("sessionMode")
        }
    }
    func directMacPeerLaunchRequest(
        operatorSurface: NativeAppShellOperatorPrototypeState,
        execute: Bool
    ) throws -> AppLaunchRequest {
        let executablePath = try AppExecutablePathResolver.verifiedPath(
            operatorSurface.directPeerCommandFields.executablePath
        )
        settings.execute = execute
        executionKind = .directMacPeer
        externalConnectorReportPath = nil
        return AppLaunchRequest(
            arguments: try settings.supervisorArguments(executablePath: executablePath),
            runningStatus: "Session running.",
            dryRunStatus: "Dry run running."
        )
    }
    func windowsLoLaLaunchRequest(
        operatorSurface: NativeAppShellOperatorPrototypeState,
        execute: Bool
    ) throws -> AppLaunchRequest {
        let executablePath = try AppExecutablePathResolver.verifiedPath(
            operatorSurface.windowsLoLaPeerFields.executablePath
        )
        executionKind = .windowsLoLa
        externalConnectorReportPath = operatorSurface.windowsLoLaPeerFields.outputPath
        return AppLaunchRequest(
            arguments: try operatorSurface.windowsLoLaSessionArguments(
                executablePath: executablePath,
                dryRun: !execute
            ),
            runningStatus: "Session running.",
            dryRunStatus: "Dry run running."
        )
    }
    func externalConnectorLaunchRequest(
        operatorSurface: NativeAppShellOperatorPrototypeState,
        connector: ExternalConnectorKind,
        execute: Bool
    ) throws -> AppLaunchRequest {
        let fields = operatorSurface.externalConnectorFields(connector: connector)
        let executablePath = try AppExecutablePathResolver.verifiedPath(fields.executablePath)
        executionKind = .externalConnector(connector)
        externalConnectorReportPath = fields.outputPath
        return AppLaunchRequest(
            arguments: try operatorSurface.externalConnectorSessionArguments(
                connector: connector,
                executablePath: executablePath,
                dryRun: !execute
            ),
            runningStatus: "Session running.",
            dryRunStatus: "Dry run running."
        )
    }
    func launchProcess(
        arguments: [String],
        execute: Bool,
        runningStatus: String,
        dryRunStatus: String
    ) throws {
        try prepareLaunchState(arguments: arguments, execute: execute)
        try prepareLogFiles()

        do {
            let managedProcess = try startManagedProcess(arguments: arguments) { [weak self] finished in
                Task { @MainActor in
                    self?.finishLaunchedProcess(finished)
                }
            }
            self.process = managedProcess
        } catch {
            self.process = nil
            self.sessionToken = nil
            throw error
        }
        runStartDate = Date()
        status = execute ? runningStatus : dryRunStatus
        phase = execute ? .supervisorRunning : .dryRunRunning
    }
    func prepareLaunchState(arguments: [String], execute: Bool) throws {
        archiveCurrentEvidenceForNextRun()
        replacedEarlierRun = true
        lastCommand = arguments
        startedAt = ISO8601DateFormatter().string(from: Date())
        runCommand = lastCommand
        runStartedAt = startedAt
        lastExitCode = nil
        lastRunEnding = nil
        sessionTokenMayBeRestored = false
        sessionToken = nil
        lastRunWasDryRun = !execute
        resetValidationResult()
        lastError = nil
        errorLog = []
        lastExternalConnectorReport = nil
        lastLatencyMetrics = nil
        lastCaptureReport = nil
        stopWasRequested = false
        runStartDate = nil
        elapsedSeconds = 0
        let nextSessionToken = UUID().uuidString
        if let reportPath = currentRuntimeEvidenceReportPath() {
            try AppRuntimeEvidenceScope.writeSessionToken(nextSessionToken, reportPath: reportPath)
        }
        sessionToken = nextSessionToken
    }
    func finishLaunchedProcess(_ finished: ManagedProcess) {
        guard process === finished else {
            return
        }
        let wasStopRequested = stopWasRequested
        updateElapsedSeconds()
        runStartDate = nil
        lastExitCode = Int(finished.terminationStatus)
        status = finishedStatus(finished.terminationStatus, stopRequested: wasStopRequested)
        phase = finishedPhase(finished.terminationStatus, stopRequested: wasStopRequested)
        finished.closeOutputHandles()
        process = nil
        finishReport(stopRequested: wasStopRequested)
        // Set after finishReport so nothing recorded while finishing replaces the failure explanation.
        if !wasStopRequested {
            recordRunFailure(exitCode: finished.terminationStatus)
        }
        lastRunEnding = wasStopRequested ? .stopped : (phase == .runFailed ? .failed : .completed)
    }
    /// The run succeeded only when the process exited 0 and this run's report records no failure.
    func recordRunFailure(exitCode: Int32) {
        let outcome = currentRunReportOutcome()
        let message: String
        switch outcome {
        case .failed(let cause):
            message = cause
        case .noCurrentReport where exitCode == 0:
            message = "The run ended without a readable report from this run.\nFull log: \(stderrPath)"
        case .succeeded where exitCode == 0:
            return
        case .noCurrentReport, .succeeded:
            message = AppRunFailureMessage.make(
                exitCode: exitCode,
                stderrTail: AppRunFailureMessage.stderrTail(atPath: stderrPath),
                stderrPath: stderrPath
            )
        }
        status = "Run failed."
        phase = .runFailed
        recordError(message)
    }
    func finishedStatus(_ exitCode: Int32, stopRequested: Bool) -> String {
        if stopRequested {
            return "Run stopped."
        }
        return exitCode == 0 ? "Run finished." : "Run failed."
    }
    func finishedPhase(_ exitCode: Int32, stopRequested: Bool) -> AppExecutionPhase {
        if stopRequested {
            return .stopRequested
        }
        return exitCode == 0 ? .runFinished : .runFailed
    }
    func runOneShot(arguments: [String], completion: @MainActor @Sendable @escaping (Int) -> Void) {
        clearFinishedProcess()
        // The run's exit code, dry-run flag and logs stay: a validation reports on that run, it does not replace it.
        lastCommand = arguments
        startedAt = ISO8601DateFormatter().string(from: Date())
        resetValidationResult()
        lastError = nil
        errorLog = []
        do {
            try prepareValidationLogFiles()
            let managedProcess = try startManagedProcess(
                arguments: arguments,
                stdoutPath: validationStdoutPath,
                stderrPath: validationStderrPath
            ) { [weak self] finished in
                Task { @MainActor in
                    guard let self else {
                        completion(1)
                        return
                    }
                    guard self.process === finished else {
                        return
                    }
                    finished.closeOutputHandles()
                    self.process = nil
                    completion(Int(finished.terminationStatus))
                }
            }
            self.process = managedProcess
            status = "Validation running."
            phase = .validationRunning
        } catch {
            self.process = nil
            recordError("Validation launch failed: \(error)")
            status = "Validation failed to start."
            phase = .validationFailed
        }
    }
    func resetValidationResult() {
        lastValidationExitCode = nil
        lastValidationResult = .unknown
        lastValidationFinishedAt = nil
    }

    func startManagedProcess(
        arguments: [String],
        stdoutPath: String? = nil,
        stderrPath: String? = nil,
        terminationHandler: @escaping @Sendable (ManagedProcess) -> Void
    ) throws -> ManagedProcess {
        try ManagedProcessRunner.start(
            executable: arguments[0],
            arguments: Array(arguments.dropFirst()),
            standardOutputPath: stdoutPath ?? self.stdoutPath,
            standardErrorPath: stderrPath ?? self.stderrPath,
            onPrepared: { [weak self] prepared in
                self?.process = prepared
            },
            terminationHandler: terminationHandler
        )
    }

    func prepareLogFiles() throws {
        let directory = URL(fileURLWithPath: stdoutPath).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try AppExecutionLogSnapshot.preserveCurrentLogIfPresent(
            sourcePath: stdoutPath,
            previousPath: previousStdoutPath
        )
        try AppExecutionLogSnapshot.preserveCurrentLogIfPresent(
            sourcePath: stderrPath,
            previousPath: previousStderrPath
        )
        try Data().write(to: URL(fileURLWithPath: stdoutPath))
        try Data().write(to: URL(fileURLWithPath: stderrPath))
    }
    /// Validation writes its own log files, so the logs of the run stay until the next run.
    func prepareValidationLogFiles() throws {
        for path in [validationStdoutPath, validationStderrPath] {
            let url = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
    }
    func clearFinishedProcess() {
        guard process?.isRunning != true else {
            return
        }
        process?.closeOutputHandles()
        process = nil
        stopWasRequested = false
    }
}
