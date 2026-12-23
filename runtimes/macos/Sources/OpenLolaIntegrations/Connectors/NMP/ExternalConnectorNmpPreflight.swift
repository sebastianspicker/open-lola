import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Performs ExternalConnectorNmpPreflight readiness checks before a run, keeping start-blocking conditions out of the runtime loop.
import Foundation

// swiftlint:disable:next type_name
/// Defines the validated fields for external connector NMP preflight configuration.
public struct ExternalConnectorNmpPreflightConfiguration: Equatable, Sendable {
    public var planPath: String
    public var outputPath: String

    public init(planPath: String, outputPath: String) {
        self.planPath = planPath
        self.outputPath = outputPath
    }

    public static func parse(_ arguments: [String]) throws -> ExternalConnectorNmpPreflightConfiguration {
        let values = try KeyValueArgumentParser.parseValuesCheckingDuplicatesFirst(
            arguments,
            allowed: ["--plan", "--output"],
            unknown: ExternalConnectorSessionError.unknownArgument,
            duplicate: ExternalConnectorSessionError.duplicateArgument,
            missingValue: ExternalConnectorSessionError.missingValue
        )
        return ExternalConnectorNmpPreflightConfiguration(
            planPath: try requiredExternalConnectorValue("--plan", values),
            outputPath: try requiredExternalConnectorValue("--output", values)
        )
    }
}

/// Defines the validated fields for external connector NMP preflight result.
public struct ExternalConnectorNmpPreflightResult: Codable, Equatable, Sendable {
    public var connector: ExternalConnectorKind
    public var preflightCommand: [String]?
    public var report: ExternalConnectorExecutablePreflightReport?
    public var skippedReason: String?
}

/// Records the evidence and outcome for external connector NMP preflight report.
public struct ExternalConnectorNmpPreflightReport: ReportValidatingArtifact, PrettyJSONCodable, Equatable, Sendable {
    public var id: String
    public var capturedAt: String
    public var planID: String
    public var planPath: String
    public var results: [ExternalConnectorNmpPreflightResult]
    public var verdict: MeasurementVerdict
    public var notes: String

    private enum CodingKeys: String, CodingKey {
        case id, capturedAt, planID, planPath, results, verdict, notes
    }

    public func validate() throws {
        try requireExternalConnectorSessionNonEmpty(id, "id")
        try requireExternalConnectorSessionNonEmpty(capturedAt, "capturedAt")
        try requireExternalConnectorSessionNonEmpty(planID, "planID")
        try requireExternalConnectorSessionNonEmpty(planPath, "planPath")
        try requireExternalConnectorSessionNonEmpty(notes, "notes")
        guard !results.isEmpty, Set(results.map(\.connector)).count == results.count else {
            throw ExternalConnectorSessionError.emptyField("results")
        }
        for result in results {
            if let command = result.preflightCommand {
                try requireExternalConnectorSessionNonEmptyList(command, "results.preflightCommand")
                guard command.first == "external-connector-executable-preflight-run" else {
                    throw ExternalConnectorSessionError.emptyField("results.preflightCommand")
                }
                _ = try ExternalConnectorExecutablePreflightConfiguration.parse(Array(command.dropFirst()))
                guard let report = result.report else {
                    throw ExternalConnectorSessionError.emptyField("results.report")
                }
                try report.validate()
            } else {
                try requireExternalConnectorSessionNonEmpty(result.skippedReason ?? "", "results.skippedReason")
            }
        }
        if verdict == .pass, results.contains(where: { $0.report?.verdict == .fail }) {
            throw ExternalConnectorExecutablePreflightError.passWithFailingProbe("nmp-preflight")
        }
        if verdict == .pass, aggregateNmpPreflightVerdict(results) != .pass {
            throw ExternalConnectorExecutablePreflightError.passWithoutPassingProbe
        }
        if verdict == .fail, !results.contains(where: { $0.report?.verdict == .fail }) {
            throw ExternalConnectorExecutablePreflightError.failWithoutFailingProbe
        }
    }
}

extension ExternalConnectorNmpPreflightReport {
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        capturedAt = try container.decode(String.self, forKey: .capturedAt)
        planID = try container.decode(String.self, forKey: .planID)
        planPath = try container.decode(String.self, forKey: .planPath)
        results = try container.decode([ExternalConnectorNmpPreflightResult].self, forKey: .results)
        verdict = try container.decode(MeasurementVerdict.self, forKey: .verdict)
        notes = try container.decode(String.self, forKey: .notes)
        // Earlier files say PASS when no probe ran; they still load, as PARTIAL.
        if verdict == .pass, aggregateNmpPreflightVerdict(results) == .partial {
            verdict = .partial
        }
    }
}

/// Runs connector preflight commands for an NMP plan and records skipped or validated results.
public enum ExternalConnectorNmpPreflightRunner {
    public static func run(
        configuration: ExternalConnectorNmpPreflightConfiguration,
        plan: ExternalConnectorNmpPlanReport,
        cancellation: LoLaSessionCancellation? = nil
    ) throws -> ExternalConnectorNmpPreflightReport {
        try plan.validate()
        let results = try plan.plans.map { try preflightResult($0, cancellation: cancellation) }
        return ExternalConnectorNmpPreflightReport(
            id: "external-connector-nmp-preflight",
            capturedAt: ISO8601DateFormatter().string(from: Date()),
            planID: plan.id,
            planPath: configuration.planPath,
            results: results,
            verdict: aggregateNmpPreflightVerdict(results),
            notes: nmpPreflightNotes()
        )
    }
}

private func preflightResult(
    _ plan: ExternalConnectorConnectionPlanReport,
    cancellation: LoLaSessionCancellation?
) throws -> ExternalConnectorNmpPreflightResult {
    guard let command = plan.preflightCommand else {
        return ExternalConnectorNmpPreflightResult(
            connector: plan.connector,
            preflightCommand: nil,
            report: nil,
            skippedReason: nmpPreflightSkippedReason(plan.connector)
        )
    }
    let configuration = try ExternalConnectorExecutablePreflightConfiguration.parse(Array(command.dropFirst()))
    return ExternalConnectorNmpPreflightResult(
        connector: plan.connector,
        preflightCommand: command,
        report: ExternalConnectorExecutablePreflightRunner.run(
            configuration: configuration, cancellation: cancellation
        ),
        skippedReason: nil
    )
}

private func nmpPreflightNotes() -> String {
    [
        "Runs every connector-scoped executable preflight embedded in an NMP A/V plan.",
        "This is host readiness evidence only, not endpoint interoperability proof."
    ].joined(separator: " ")
}

private func nmpPreflightSkippedReason(_ connector: ExternalConnectorKind) -> String {
    [
        "\(connector.rawValue) uses the internal open-lola connector path;",
        "no external executable preflight is required."
    ].joined(separator: " ")
}

private func aggregateNmpPreflightVerdict(
    _ results: [ExternalConnectorNmpPreflightResult]
) -> MeasurementVerdict {
    let reports = results.compactMap(\.report)
    if reports.contains(where: { $0.verdict == .fail }) {
        return .fail
    }
    // PASS needs a probe that ran; connectors without an external executable have none.
    guard reports.contains(where: { $0.probes.contains(where: \.launched) }),
          reports.allSatisfy({ $0.verdict == .pass }) else {
        return .partial
    }
    return .pass
}
