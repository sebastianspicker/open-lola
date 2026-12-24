// Coordinates AppExecutionController application state, keeping UI actions and long-running execution in one observable boundary.
import Foundation
import Observation
import OpenLolaCore

@MainActor
@Observable
final class AppExecutionController {
    var armedForExecution = false
    var settings: NativeAppShellExecutionSettings
    static let idleStatus = "Idle."
    var status = AppExecutionController.idleStatus
    var phase: AppExecutionPhase = .idle
    var lastCommand: [String] = []
    var stdoutPath: String
    var stderrPath: String
    var previousStdoutPath: String
    var previousStderrPath: String
    var validationStdoutPath: String
    var validationStderrPath: String
    var lastExitCode: Int?
    /// How the last run ended; nil while it runs and when this app has not seen it end.
    var lastRunEnding: AppRunEnding?
    var lastValidationExitCode: Int?
    var lastValidationResult: AppValidationResult = .unknown
    var lastValidationFinishedAt: String?
    var lastRunWasDryRun = false
    var lastReport: NativeAppShellExecutionReport?
    var lastExternalConnectorReport: ExternalConnectorSessionReport?
    var lastLatencyMetrics: AppLatencyHeroMetrics?
    var lastCaptureReport: LoLaCompatibilityCaptureReport?
    var lastError: String?
    var errorLog: [String] = []
    var elapsedSeconds = 0
    var sessionToken: String?
    var previousRunEvidence: [AppRunEvidenceSnapshot] = []

    @ObservationIgnored var process: ManagedProcess?
    @ObservationIgnored var startedAt: String?
    /// Command and start of the last run; `lastCommand` and `startedAt` also describe a validation.
    @ObservationIgnored var runCommand: [String]?
    @ObservationIgnored var runStartedAt: String?
    /// False while a start has not touched what the earlier run left.
    @ObservationIgnored var replacedEarlierRun = false
    /// When the running session was launched; nil when none runs. Validating and preflight do not count.
    @ObservationIgnored var runStartDate: Date?
    @ObservationIgnored var stopWasRequested = false
    @ObservationIgnored var executionKind: AppExecutionKind = .directMacPeer
    @ObservationIgnored var externalConnectorReportPath: String?
    /// True until this app starts a run or drops its evidence; only then may a token left on disk be taken over.
    @ObservationIgnored var sessionTokenMayBeRestored = true

    init(settings: NativeAppShellExecutionSettings = NativeAppShellExecutionSettings()) {
        self.settings = settings
        let logURLs = AppExecutionDefaultLogURLs.make()
        self.stdoutPath = logURLs.stdout.path
        self.stderrPath = logURLs.stderr.path
        self.previousStdoutPath = logURLs.previousStdout.path
        self.previousStderrPath = logURLs.previousStderr.path
        self.validationStdoutPath = logURLs.validationStdout.path
        self.validationStderrPath = logURLs.validationStderr.path
    }

    var isRunning: Bool {
        process?.isRunning == true
    }

    /// True while a real run is in progress, also while it is being stopped. A dry run, a validation and a
    /// connection check are no runs.
    var isRunLive: Bool {
        isRunning && runStartDate != nil && !lastRunWasDryRun
    }

    var hasValidatedRuntimeEvidence: Bool {
        AppRuntimeEvidenceScope.hasValidatedRuntimeEvidence(
            executionKind: executionKind,
            validationExitCode: lastValidationExitCode,
            directPeerLatencyMetrics: lastLatencyMetrics,
            externalConnectorReport: lastExternalConnectorReport,
            reportPath: currentRuntimeEvidenceReportPath(),
            currentSessionToken: sessionToken
        )
    }

    var lastValidationSummary: String {
        guard let lastValidationFinishedAt else {
            return "No validation run yet"
        }
        return "Last validated \(lastValidationFinishedAt): \(lastValidationResult.displayTitle)"
    }

    /// Whole seconds between the two dates, so time the Mac slept is counted.
    static func elapsedSeconds(start: Date, now: Date) -> Int {
        max(0, Int(now.timeIntervalSince(start)))
    }

    /// Leaves the last value standing once the run has ended.
    func updateElapsedSeconds(now: Date = Date()) {
        guard let runStartDate else {
            return
        }
        elapsedSeconds = Self.elapsedSeconds(start: runStartDate, now: now)
    }

    func runElapsedTimer() async {
        while !Task.isCancelled {
            updateElapsedSeconds()
            do {
                try await Task.sleep(for: .seconds(1))
            } catch {
                return
            }
        }
    }

    func dryRun(operatorSurface: NativeAppShellOperatorPrototypeState) {
        start(operatorSurface: operatorSurface, execute: false)
    }

    @discardableResult
    func startArmed(operatorSurface: NativeAppShellOperatorPrototypeState) -> Bool {
        guard armedForExecution else {
            lastError = "Execution is not armed."
            status = "Execution blocked."
            phase = .failedToStart
            return false
        }
        return start(operatorSurface: operatorSurface, execute: true)
    }

    func validationReadiness(
        _ kind: AppExecutionKind,
        reportPath: String
    ) -> AppValidationReadiness {
        if isRunning {
            return .running
        }
        let trimmedPath = reportPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty, FileManager.default.fileExists(atPath: trimmedPath) else {
            return .missingReport(trimmedPath.isEmpty ? "unset" : trimmedPath)
        }
        switch AppRuntimeEvidenceScope.sessionTokenMatchResult(
            reportPath: trimmedPath,
            currentSessionToken: sessionToken ?? restorableSessionToken(reportPath: trimmedPath)
        ) {
        case .match:
            break
        case .mismatch, .absent:
            return .staleReport(trimmedPath)
        case .staleReport:
            return .staleReport(trimmedPath)
        case .readError(let error):
            return .evidenceReadError("Session token unreadable for \(trimmedPath): \(error)")
        }
        return .ready
    }

    /// The token a run of this app left beside `reportPath`, so its report can be validated after a restart.
    func restorableSessionToken(reportPath: String) -> String? {
        sessionTokenMayBeRestored ? AppRuntimeEvidenceScope.storedSessionToken(reportPath: reportPath) : nil
    }

    func stop() {
        armedForExecution = false
        guard let process else {
            return
        }
        stopWasRequested = true
        // Keep the run token: the stopped run's partial report must stay validatable and reviewable.
        // The supervisor stops its peers on SIGTERM; SIGKILL it only after its own worst-case stop time for this mode.
        let stopMode: DirectPeerTwoPeerRunExecutionMode = executionKind == .directMacPeer ? settings.executionMode : .local
        process.terminate(gracePeriod: AppExecutionStopGracePolicy.gracePeriod(for: stopMode))
        status = "Stop requested."
        phase = .stopRequested
    }

    func tearDown() {
        if isRunning {
            stop()
        }
    }

    func invalidateRuntimeEvidenceAfterConfigurationChange() {
        guard process == nil, !isRunning, phase != .validationRunning else {
            return
        }
        armedForExecution = false
        let hadValidationOrEvidence = lastValidationExitCode != nil
            || lastValidationResult != .unknown
            || lastValidationFinishedAt != nil
            || lastLatencyMetrics != nil
            || lastExternalConnectorReport != nil
            || lastCaptureReport != nil
        guard hadValidationOrEvidence else {
            return
        }
        resetValidationResult()
        lastLatencyMetrics = nil
        lastExternalConnectorReport = nil
        lastCaptureReport = nil
        lastError = nil
        sessionToken = nil
        sessionTokenMayBeRestored = false
        status = "Configuration changed. Revalidate before starting."
        phase = .idle
    }

    func canOpenLogFile(_ path: String) -> Bool {
        AppExecutionLogFileOpener.canOpen(path)
    }

    func openLogFile(_ path: String) {
        if let error = AppExecutionLogFileOpener.open(path) {
            recordError(error)
            return
        }
    }

    func archiveCurrentEvidenceForNextRun() {
        guard let snapshot = AppRunEvidenceSnapshot.make(from: self) else {
            return
        }
        previousRunEvidence.insert(snapshot, at: 0)
        if previousRunEvidence.count > AppRunEvidenceSnapshot.ringLimit {
            previousRunEvidence.removeLast(previousRunEvidence.count - AppRunEvidenceSnapshot.ringLimit)
        }
    }

}
