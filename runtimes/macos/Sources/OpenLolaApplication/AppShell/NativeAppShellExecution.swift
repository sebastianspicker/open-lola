import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Builds native-shell execution paths, validates run settings, and records command outcomes.
import Foundation
import OpenLolaContracts

/// Builds default run, plan, supervisor-report, and preflight-report paths for native execution.
public enum NativeAppShellExecutionPaths {
    public static func defaultRunDirectory() -> String {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base.appendingPathComponent("OpenLoLa", isDirectory: true)
            .appendingPathComponent("MacToMac", isDirectory: true)
            .path
    }

    /// Directory for connector session reports, a sibling of the run directory so it survives a reboot.
    public static func defaultConnectorOutputDirectory() -> String {
        URL(fileURLWithPath: defaultRunDirectory(), isDirectory: true)
            .deletingLastPathComponent()
            .appendingPathComponent("Connectors", isDirectory: true)
            .path
    }

    /// Default report path for a connector session, named `fileName`, inside `defaultConnectorOutputDirectory()`.
    public static func defaultConnectorOutputPath(fileName: String) -> String {
        URL(fileURLWithPath: defaultConnectorOutputDirectory(), isDirectory: true)
            .appendingPathComponent(fileName)
            .path
    }

    public static func defaultPlanPath() -> String {
        URL(fileURLWithPath: defaultRunDirectory(), isDirectory: true)
            .appendingPathComponent("plan.json")
            .path
    }

    public static func defaultSupervisorReportPath() -> String {
        URL(fileURLWithPath: defaultRunDirectory(), isDirectory: true)
            .appendingPathComponent("supervisor.json")
            .path
    }

    public static func defaultConnectionPreflightReportPath() -> String {
        URL(fileURLWithPath: defaultRunDirectory(), isDirectory: true)
            .appendingPathComponent("connection-preflight.json")
            .path
    }
}

/// Defines failures reported when native app shell execution validation error cannot continue.
public enum NativeAppShellExecutionValidationError: Error, Equatable, Sendable {
    case emptyField(String)
    case nonPositiveField(String)
    case invalidSupervisorExecutable(String)
    case sshModeMissingTarget(String)
    case preflightReportMissing(String)
    case sshFallbackRequiresExplicitSelection
    case sshFallbackMissingReason
    case passWithoutSuccessfulExit
    case passWithoutValidatedReport
}

/// Defines the validated fields for native app shell execution settings.
public struct NativeAppShellExecutionSettings: Codable, Equatable, Sendable {
    public var planPath: String
    public var supervisorReportPath: String
    public var executionMode: DirectPeerTwoPeerRunExecutionMode
    public var execute: Bool
    /// Stored for legacy decoding only; runs use `effectiveRequirePreflight`.
    public var requirePreflight: Bool
    public var connectionPreflightReportPath: String
    public var sshFallbackExplicitlySelected: Bool
    public var sshFallbackReason: String
    /// nil uses the supervisor's default for the execution mode.
    public var readinessDelayMilliseconds: Int?
    public var macASSH: String
    public var macBSSH: String
    public var macAWorkingDirectory: String
    public var macBWorkingDirectory: String
    public var sshExecutable: String
    public var scpExecutable: String

    public init() {
        planPath = NativeAppShellExecutionPaths.defaultPlanPath()
        supervisorReportPath = NativeAppShellExecutionPaths.defaultSupervisorReportPath()
        executionMode = .local
        execute = false
        requirePreflight = true
        connectionPreflightReportPath = NativeAppShellExecutionPaths.defaultConnectionPreflightReportPath()
        sshFallbackExplicitlySelected = false
        sshFallbackReason = ""
        readinessDelayMilliseconds = nil
        macASSH = "mac-a.local"
        macBSSH = "mac-b.local"
        macAWorkingDirectory = ""
        macBWorkingDirectory = ""
        sshExecutable = "/usr/bin/ssh"
        scpExecutable = "/usr/bin/scp"
    }

    /// The preflight requirement a run will actually use: only two-Mac (ssh) runs need one; local runs skip it.
    public var effectiveRequirePreflight: Bool {
        executionMode == .ssh
    }

    private var effectiveReadinessDelayMilliseconds: Int {
        readinessDelayMilliseconds
            ?? DirectPeerTwoPeerRunPreflight.defaultReadinessDelayMilliseconds(executionMode: executionMode)
    }

    public func validate() throws {
        try requireNativeAppExecutionNonEmpty(planPath, "planPath")
        try requireNativeAppExecutionNonEmpty(supervisorReportPath, "supervisorReportPath")
        if let readinessDelayMilliseconds {
            try requireNativeAppExecutionPositive(readinessDelayMilliseconds, "readinessDelayMilliseconds")
        }
        if execute || effectiveRequirePreflight {
            guard !connectionPreflightReportPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw NativeAppShellExecutionValidationError.preflightReportMissing("connectionPreflightReportPath")
            }
        }
        if executionMode == .ssh {
            guard sshFallbackExplicitlySelected else {
                throw NativeAppShellExecutionValidationError.sshFallbackRequiresExplicitSelection
            }
            guard !sshFallbackReason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw NativeAppShellExecutionValidationError.sshFallbackMissingReason
            }
            try requireNativeAppExecutionNonEmpty(macASSH, "macASSH")
            try requireNativeAppExecutionNonEmpty(macBSSH, "macBSSH")
            try requireNativeAppExecutionNonEmpty(sshExecutable, "sshExecutable")
            try requireNativeAppExecutionNonEmpty(scpExecutable, "scpExecutable")
            try DirectPeerTwoPeerRunPathPolicy.validateSSHRunArtifactPath(
                URL(fileURLWithPath: planPath).deletingLastPathComponent().path
            )
        }
    }

    public func supervisorArguments(executablePath: String) throws -> [String] {
        try validate()
        try validateSupervisorExecutablePath(executablePath)
        var arguments = [
            executablePath,
            "direct-p2p-two-peer-local-run",
            "--plan", planPath,
            "--output", supervisorReportPath,
            "--execute", execute ? "true" : "false",
            "--execution-mode", executionMode.rawValue,
            "--readiness-delay-ms", "\(effectiveReadinessDelayMilliseconds)",
            "--require-preflight", effectiveRequirePreflight ? "true" : "false"
        ]
        if execute || effectiveRequirePreflight {
            arguments += ["--connection-preflight-report", connectionPreflightReportPath]
        }
        if executionMode == .local {
            arguments += ["--executable", executablePath]
        }
        if executionMode == .ssh {
            arguments += sshSupervisorArguments()
        }
        return arguments
    }

    private func sshSupervisorArguments() -> [String] {
        var arguments = [
            "--mac-a-ssh", macASSH,
            "--mac-b-ssh", macBSSH,
            "--ssh-executable", sshExecutable,
            "--scp-executable", scpExecutable,
            "--ssh-fallback-explicit", sshFallbackExplicitlySelected ? "true" : "false",
            "--ssh-fallback-reason", sshFallbackReason
        ]
        if !macAWorkingDirectory.isEmpty {
            arguments += ["--mac-a-workdir", macAWorkingDirectory]
        }
        if !macBWorkingDirectory.isEmpty {
            arguments += ["--mac-b-workdir", macBWorkingDirectory]
        }
        return arguments
    }

    public func validatorArguments(executablePath: String) throws -> [String] {
        try validate()
        try validateSupervisorExecutablePath(executablePath)
        return [
            executablePath,
            "validate-direct-p2p-two-peer-local-run-report",
            supervisorReportPath
        ]
    }
}

private func validateSupervisorExecutablePath(_ executablePath: String) throws {
    try requireNativeAppExecutionNonEmpty(executablePath, "executablePath")
    guard URL(fileURLWithPath: executablePath).lastPathComponent == "open-lola" else {
        throw NativeAppShellExecutionValidationError.invalidSupervisorExecutable(executablePath)
    }
}

/// Records the evidence and outcome for native app shell execution report.
public struct NativeAppShellExecutionReport: Codable, Equatable, Sendable {
    public struct Lifecycle: Equatable, Sendable {
        public let id: String
        public let command: [String]
        public let startedAt: String
        public let finishedAt: String?
        public let exitCode: Int?
        public let stopRequested: Bool

        public init(
            id: String = "native-app-shell-execution",
            command: [String],
            startedAt: String,
            finishedAt: String? = nil,
            exitCode: Int? = nil,
            stopRequested: Bool = false
        ) {
            self.id = id
            self.command = command
            self.startedAt = startedAt
            self.finishedAt = finishedAt
            self.exitCode = exitCode
            self.stopRequested = stopRequested
        }
    }

    public struct Artifacts: Equatable, Sendable {
        public let stdoutPath: String
        public let stderrPath: String

        public init(stdoutPath: String, stderrPath: String) {
            self.stdoutPath = stdoutPath
            self.stderrPath = stderrPath
        }
    }

    public struct Validation: Equatable, Sendable {
        public let command: [String]
        public let exitCode: Int?

        public init(command: [String] = [], exitCode: Int? = nil) {
            self.command = command
            self.exitCode = exitCode
        }
    }

    public struct Outcome: Equatable, Sendable {
        public let verdict: MeasurementVerdict
        public let notes: String

        public init(verdict: MeasurementVerdict = .partial, notes: String) {
            self.verdict = verdict
            self.notes = notes
        }
    }

    public var id: String
    public var command: [String]
    public var startedAt: String
    public var finishedAt: String?
    public var exitCode: Int?
    public var stdoutPath: String
    public var stderrPath: String
    public var stopRequested: Bool
    public var validatorCommand: [String]
    public var validationExitCode: Int?
    public var verdict: MeasurementVerdict
    public var notes: String

    public init(lifecycle: Lifecycle, artifacts: Artifacts, validation: Validation = .init(), outcome: Outcome) {
        id = lifecycle.id
        command = lifecycle.command
        startedAt = lifecycle.startedAt
        finishedAt = lifecycle.finishedAt
        exitCode = lifecycle.exitCode
        stdoutPath = artifacts.stdoutPath
        stderrPath = artifacts.stderrPath
        stopRequested = lifecycle.stopRequested
        validatorCommand = validation.command
        validationExitCode = validation.exitCode
        verdict = outcome.verdict
        notes = outcome.notes
    }
}

private func requireNativeAppExecutionNonEmpty(_ value: String, _ field: String) throws {
    if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        throw NativeAppShellExecutionValidationError.emptyField(field)
    }
}

private func requireNativeAppExecutionPositive(_ value: Int, _ field: String) throws {
    if value <= 0 {
        throw NativeAppShellExecutionValidationError.nonPositiveField(field)
    }
}
