import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Orchestrates NMP plan generation, executable preflight, and endpoint runs so their artifacts share one side-specific workflow report.
import Foundation

// swiftlint:disable:next type_name
/// Defines the validated fields for external connector NMP workflow configuration.
public struct ExternalConnectorNmpWorkflowConfiguration: Equatable, Sendable {
    public var outputPath: String
    public var planPath: String
    public var preflightPath: String
    public var endpointRunPath: String
    public var side: ExternalConnectorConnectionSide
    public var dryRunOverride: Bool?
    public var planConfiguration: ExternalConnectorNmpPlanConfiguration

    public static func parse(_ arguments: [String]) throws -> ExternalConnectorNmpWorkflowConfiguration {
        let values = try parseExternalConnectorKeyValueArguments(arguments, allowed: nmpWorkflowArguments)
        let outputPath = try requiredExternalConnectorValue("--output", values)
        let runDirectory = values["--run-dir"] ?? defaultRunDirectory(forOutputPath: outputPath)
        let directory = normalizedRunDirectory(runDirectory)
        let side = try nmpWorkflowSide(values)
        let planPath = "\(directory)/nmp-plan.json"
        let preflightPath = "\(directory)/nmp-preflight.json"
        let endpointRunPath = "\(directory)/nmp-\(side.rawValue)-endpoint-run.json"
        return try ExternalConnectorNmpWorkflowConfiguration(
            outputPath: outputPath,
            planPath: planPath,
            preflightPath: preflightPath,
            endpointRunPath: endpointRunPath,
            side: side,
            dryRunOverride: optionalExternalConnectorBoolean("--dry-run", values),
            planConfiguration: ExternalConnectorNmpPlanConfiguration.parse(nmpWorkflowPlanArguments(
                values,
                planPath: planPath,
                runDirectory: runDirectory
            ))
        )
    }
}

private let nmpWorkflowArguments = nmpPlanArguments.union(["--side", "--dry-run"])

private func nmpWorkflowSide(_ values: [String: String]) throws -> ExternalConnectorConnectionSide {
    let sideText = try requiredExternalConnectorValue("--side", values)
    guard let side = ExternalConnectorConnectionSide(rawValue: sideText) else {
        throw ExternalConnectorSessionError.invalidConnectionSide(sideText)
    }
    return side
}

/// Records the evidence and outcome for external connector NMP workflow report.
public struct ExternalConnectorNmpWorkflowReport: ReportValidatingArtifact, PrettyJSONCodable, Equatable, Sendable {
    public var id: String
    public var capturedAt: String
    public var planPath: String
    public var preflightPath: String
    public var endpointRunPath: String
    public var side: ExternalConnectorConnectionSide
    public var plan: ExternalConnectorNmpPlanReport
    public var preflight: ExternalConnectorNmpPreflightReport
    public var endpointRun: ExternalConnectorNmpEndpointRunReport
    public var verdict: MeasurementVerdict
    public var notes: String

    public func validate() throws {
        try requireExternalConnectorSessionNonEmpty(id, "id")
        try requireExternalConnectorSessionNonEmpty(capturedAt, "capturedAt")
        try requireExternalConnectorSessionNonEmpty(planPath, "planPath")
        try requireExternalConnectorSessionNonEmpty(preflightPath, "preflightPath")
        try requireExternalConnectorSessionNonEmpty(endpointRunPath, "endpointRunPath")
        try requireExternalConnectorSessionNonEmpty(notes, "notes")
        try plan.validate()
        try preflight.validate()
        try endpointRun.validate()
        guard preflight.planID == plan.id, endpointRun.planID == plan.id else {
            throw ExternalConnectorSessionError.emptyField("planID")
        }
        guard preflight.planPath == planPath, endpointRun.planPath == planPath else {
            throw ExternalConnectorSessionError.emptyField("planPath")
        }
        guard endpointRun.side == side else {
            throw ExternalConnectorSessionError.emptyField("side")
        }
        guard verdict != .pass else {
            throw ExternalConnectorValidationError.realWorldPassNotAllowed
        }
        if verdict == .fail, preflight.verdict != .fail, endpointRun.verdict != .fail {
            throw ExternalConnectorExecutablePreflightError.failWithoutFailingProbe
        }
    }
}

/// Coordinates NMP plan, preflight, and endpoint-run artifacts into one workflow report.
public enum ExternalConnectorNmpWorkflowRunner {
    /// `willRunEndpoints` is called before the first endpoint starts, so plan and preflight can be kept
    /// even when the endpoint run does not finish.
    public static func run(
        configuration: ExternalConnectorNmpWorkflowConfiguration,
        willRunEndpoints: (ExternalConnectorNmpPlanReport, ExternalConnectorNmpPreflightReport) throws -> Void
            = { _, _ in },
        cancellation: LoLaSessionCancellation = LoLaSessionCancellation()
    ) throws -> ExternalConnectorNmpWorkflowReport {
        let plan = try ExternalConnectorNmpPlanRunner.run(configuration: configuration.planConfiguration)
        let preflight = try ExternalConnectorNmpPreflightRunner.run(
            configuration: ExternalConnectorNmpPreflightConfiguration(
                planPath: configuration.planPath,
                outputPath: configuration.preflightPath
            ),
            plan: plan,
            cancellation: cancellation
        )
        try willRunEndpoints(plan, preflight)
        let endpointRun = try ExternalConnectorNmpEndpointRunRunner.run(
            configuration: ExternalConnectorNmpEndpointRunConfiguration(
                planPath: configuration.planPath,
                outputPath: configuration.endpointRunPath,
                side: configuration.side,
                dryRunOverride: configuration.dryRunOverride
            ),
            plan: plan,
            preflight: preflight,
            cancellation: cancellation
        )
        return ExternalConnectorNmpWorkflowReport(
            id: "external-connector-nmp-\(configuration.side.rawValue)-workflow",
            capturedAt: ISO8601DateFormatter().string(from: Date()),
            planPath: configuration.planPath,
            preflightPath: configuration.preflightPath,
            endpointRunPath: configuration.endpointRunPath,
            side: configuration.side,
            plan: plan,
            preflight: preflight,
            endpointRun: endpointRun,
            verdict: aggregateNmpWorkflowVerdict(preflight: preflight, endpointRun: endpointRun),
            notes: nmpWorkflowNotes()
        )
    }
}

private func nmpWorkflowPlanArguments(
    _ values: [String: String],
    planPath: String,
    runDirectory: String
) -> [String] {
    var arguments = [
        "--local-host", values["--local-host"] ?? "",
        "--remote-host", values["--remote-host"] ?? "",
        "--output", planPath,
        "--run-dir", runDirectory
    ]
    let optionalKeys = [
        "--connectors", "--ultragrid-executable", "--jacktrip-executable",
        "--jacktrip-video-executable", "--media", "--control-transport",
        "--duration-seconds", "--channels", "--sample-rate", "--frames",
        "--video-width", "--video-height", "--video-fps", "--video-bpp",
        "--audio-capture", "--audio-playback", "--video-capture",
        "--video-display", "--session-id",
        "--media-packets"
    ]
    for key in optionalKeys {
        if let value = values[key] {
            arguments += [key, value]
        }
    }
    return arguments
}

private func nmpWorkflowNotes() -> String {
    [
        "Single-command NMP A/V workflow: builds the LoLa, MVTP/UltraGrid, and JackTrip plan,",
        "runs host executable preflight, then runs the selected endpoint side or both sides",
        "with any preflight-discovered external executable paths.",
        "PASS remains blocked until real peers, executable identities,",
        "and measured bidirectional media evidence exist."
    ].joined(separator: " ")
}

private func aggregateNmpWorkflowVerdict(
    preflight: ExternalConnectorNmpPreflightReport,
    endpointRun: ExternalConnectorNmpEndpointRunReport
) -> MeasurementVerdict {
    if preflight.verdict == .fail || endpointRun.verdict == .fail {
        return .fail
    }
    return .partial
}
