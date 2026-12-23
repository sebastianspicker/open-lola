import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Audits licenses, notices, manifests, hygiene, and public documentation so an open-source release pass requires every named repository obligation.
import Foundation
/// Defines the finite classification values recorded by open-source release readiness artifacts for deterministic validation and report interpretation.
public enum OpenSourceReleaseRequirementKind: String, Codable, CaseIterable, Equatable, Sendable {
    case sourceLicense
    case documentationLicense
    case thirdPartyNotices
    case fixtureProvenance
    case releaseAllowlist
    case internalEvidenceExclusion
    case externalSwiftDependencies
    case reviewerSignoff
    case publicReleaseApproval
}
/// Captures structured result required to validate, interpret, and reproduce an open-source release-readiness result.
public struct OpenSourceReleaseRequirement: Codable, Equatable, Sendable {
    public var kind: OpenSourceReleaseRequirementKind
    public var sourcePath: String
    public var present: Bool
    public var finalized: Bool
    public var releaseBlocking: Bool
    public var notes: String
    public init(
        kind: OpenSourceReleaseRequirementKind,
        sourcePath: String,
        present: Bool,
        finalized: Bool,
        releaseBlocking: Bool,
        notes: String
    ) {
        self.kind = kind
        self.sourcePath = sourcePath
        self.present = present
        self.finalized = finalized
        self.releaseBlocking = releaseBlocking
        self.notes = notes
    }
}
// swiftlint:disable:next type_name
/// Describes failures that prevent open-source release readiness inputs or evidence from satisfying the required validation invariants.
public enum OpenSourceReleaseReadinessValidationError: Error, Equatable, Sendable,
    ValidationEmptyFieldError,
    ValidationEmptyListError,
    ValidationMalformedFieldError {
    case emptyField(String)
    case emptyList(String)
    case malformedField(String)
    case duplicateRequirement(OpenSourceReleaseRequirementKind)
    case missingRequirement(OpenSourceReleaseRequirementKind)
    case partialWithoutBlockers
    case passWithBlockers
    case passWithUnreadyRequirement(OpenSourceReleaseRequirementKind)
}
/// Captures report contents required to validate, interpret, and reproduce an open-source release-readiness result.
public struct OpenSourceReleaseReadinessReport: ReportValidatingArtifact, PrettyJSONCodable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var capturedAt: String
    public var requirements: [OpenSourceReleaseRequirement]
    public var blockers: [String]
    public var verdict: MeasurementVerdict
    public var notes: String
    public init(
        id: String,
        title: String,
        capturedAt: String,
        requirements: [OpenSourceReleaseRequirement],
        blockers: [String],
        verdict: MeasurementVerdict,
        notes: String
    ) {
        self.id = id
        self.title = title
        self.capturedAt = capturedAt
        self.requirements = requirements
        self.blockers = blockers
        self.verdict = verdict
        self.notes = notes
    }
    public func validate() throws {
        try OpenSourceReleaseReadinessValidator.requireNonEmpty(id, "id")
        try OpenSourceReleaseReadinessValidator.requireNonEmpty(title, "title")
        try OpenSourceReleaseReadinessValidator.requireNonEmpty(capturedAt, "capturedAt")
        try OpenSourceReleaseReadinessValidator.requireISO8601Date(capturedAt, "capturedAt")
        try OpenSourceReleaseReadinessValidator.requireNonEmpty(notes, "notes")
        try validateRequirements()
        try validateBlockers()
        try validatePartialVerdict()
        try validatePassVerdict()
    }
    private func validateRequirements() throws {
        guard !requirements.isEmpty else {
            throw OpenSourceReleaseReadinessValidationError.emptyList("requirements")
        }
        var seen: Set<OpenSourceReleaseRequirementKind> = []
        for requirement in requirements {
            guard seen.insert(requirement.kind).inserted else {
                throw OpenSourceReleaseReadinessValidationError.duplicateRequirement(requirement.kind)
            }
            try OpenSourceReleaseReadinessValidator.requireNonEmpty(requirement.sourcePath, "requirements.sourcePath")
            try OpenSourceReleaseReadinessValidator.requireNonEmpty(requirement.notes, "requirements.notes")
        }
        for requiredKind in OpenSourceReleaseRequirementKind.allCases where !seen.contains(requiredKind) {
            throw OpenSourceReleaseReadinessValidationError.missingRequirement(requiredKind)
        }
    }
    private func validateBlockers() throws {
        for blocker in blockers {
            try OpenSourceReleaseReadinessValidator.requireNonEmpty(blocker, "blockers")
        }
    }
    private func validatePartialVerdict() throws {
        if verdict == .partial, blockers.isEmpty {
            throw OpenSourceReleaseReadinessValidationError.partialWithoutBlockers
        }
    }
    private func validatePassVerdict() throws {
        try VerdictValidationPolicy.validatePass(verdict) {
            try VerdictValidationPolicy.passForbids(
                !blockers.isEmpty,
                OpenSourceReleaseReadinessValidationError.passWithBlockers
            )
            for requirement in requirements
where !requirement.present || !requirement.finalized || requirement.releaseBlocking {
                try VerdictValidationPolicy.passForbids(
                    true,
                    OpenSourceReleaseReadinessValidationError.passWithUnreadyRequirement(requirement.kind)
                )
            }
        }
    }
}
// swiftlint:disable:next type_name
/// Captures run configuration required to validate, interpret, and reproduce an open-source release-readiness result.
public struct OpenSourceReleaseReadinessRunConfiguration: Codable, Equatable, Sendable {
    public let outputPath: String
    public init(outputPath: String) {
        self.outputPath = outputPath
    }
    public static func parse(_ arguments: [String]) throws -> OpenSourceReleaseReadinessRunConfiguration {
        let values = try KeyValueArgumentParser.parseValues(
            arguments,
            allowed: ["--output"],
            unknown: OpenSourceReleaseReadinessRunConfigurationError.unknownArgument,
            duplicate: OpenSourceReleaseReadinessRunConfigurationError.duplicateArgument,
            missingValue: OpenSourceReleaseReadinessRunConfigurationError.missingValue
        )
        let outputPath = try KeyValueArgumentParser.requiredString(
            "--output",
            values,
            missing: OpenSourceReleaseReadinessRunConfigurationError.missingRequiredArgument
        )
        return OpenSourceReleaseReadinessRunConfiguration(outputPath: outputPath)
    }
}
// swiftlint:disable:next type_name
/// Describes failures that prevent open-source release readiness inputs or evidence from satisfying the required validation invariants.
public enum OpenSourceReleaseReadinessRunConfigurationError: Error, Equatable, Sendable {
    case missingRequiredArgument(String)
    case missingValue(String)
    case unknownArgument(String)
    case duplicateArgument(String)
}

/// Runs the open-source release readiness evaluation from supplied artifacts while retaining their measurement provenance in the resulting report.
public enum OpenSourceReleaseReadinessRunner {
    public static func run(
        configuration: OpenSourceReleaseReadinessRunConfiguration,
        repositoryRoot: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    ) -> OpenSourceReleaseReadinessReport {
        let requirements = makeRequirements(repositoryRoot: repositoryRoot)
        let blockers = requirements
            .filter(\.releaseBlocking)
            .map { "\($0.kind.rawValue): \($0.notes)" }
        return OpenSourceReleaseReadinessReport(
            id: "open-source-release-readiness-current",
            title: "Open-source release readiness preflight",
            capturedAt: ISO8601DateFormatter().string(from: Date()),
            requirements: requirements,
            blockers: blockers,
            verdict: blockers.isEmpty ? .pass : .partial,
            notes: "Source-level release preflight for \(configuration.outputPath); " +
"it does not choose licenses or approve publication."
        )
    }

    private static func makeRequirements(repositoryRoot: URL) -> [OpenSourceReleaseRequirement] {
        let inputs = ReleaseReadinessInputs(repositoryRoot: repositoryRoot)
        return licenseRequirements(inputs)
            + releaseBoundaryRequirements(inputs)
            + signoffRequirements(inputs)
    }

    private static func licenseRequirements(_ inputs: ReleaseReadinessInputs) -> [OpenSourceReleaseRequirement] {
        [
            requirement(
                .sourceLicense,
                inputs.license,
                ready: !containsReleaseDraftMarker(inputs.license.contents)
                    && !inputs.license.contents.contains("no final open-source license"),
                notes: "Root license must be a final grant, not the current pending placeholder."
            ),
            requirement(
                .documentationLicense,
                inputs.legalOverview,
                ready: !containsReleaseDraftMarker(inputs.legalOverview.contents)
                    && inputs.legalOverview.contents.contains(
                        "First-party Open LoLa source code and documentation are licensed under"
                    ),
                notes: "The legal overview must state the finalized license for first-party documentation."
            ),
            requirement(
                .thirdPartyNotices,
                inputs.notices,
                ready: !containsReleaseDraftMarker(inputs.notices.contents),
                notes: "Notice packet must be final against the selected release allowlist."
            ),
            signoffRequirement(
                .fixtureProvenance,
                inputs.releaseManifest,
                roles: ["provenance"],
                notes: "Fixture provenance must be confirmed before fixtures are included."
            )
        ]
    }

    private static func releaseBoundaryRequirements(
        _ inputs: ReleaseReadinessInputs
    ) -> [OpenSourceReleaseRequirement] {
        let manifest = inputs.releaseManifest.contents
        let exclusions = releaseDocumentedExclusions(inputs.boundaryPolicy.contents)
        let policyNote = inputs.boundaryPolicy.problem.map { " \($0)" } ?? ""
        return [
            requirement(
                .releaseAllowlist,
                inputs.releaseManifest,
                ready: inputs.boundaryPolicy.problem == nil
                    && !exclusions.isEmpty
                    && manifest.contains("from a top-level allowlist")
                    && manifest.contains(releaseBoundaryPolicyPath),
                notes: "Release candidates must be allowlist-generated, not raw-checkout archives: the manifest "
                    + "says so and names \(releaseBoundaryPolicyPath), which has a "
                    + "[documented-release-exclusion] section." + policyNote
            ),
            requirement(
                .internalEvidenceExclusion,
                inputs.releaseManifest,
                ready: inputs.boundaryPolicy.problem == nil
                    && releaseInternalExclusions.allSatisfy(exclusions.contains)
                    && manifest.contains("## Exclude")
                    && manifest.contains("private, internal, reverse-engineering, research and local archive material")
                    && manifest.contains(releaseBoundaryPolicyPath),
                notes: "Internal evidence, generated analysis, and unclear media/captures must stay excluded: by "
                    + "the manifest's Exclude list and by \(releaseInternalExclusions.joined(separator: ", ")) "
                    + "in the policy." + policyNote
            ),
            requirement(
                .externalSwiftDependencies,
                inputs.packageManifest,
                ready: !inputs.packageManifest.contents.contains(".package("),
                notes: "SwiftPM manifest must stay free of external package dependencies until license review is rerun."
            )
        ]
    }

    private static func signoffRequirements(_ inputs: ReleaseReadinessInputs) -> [OpenSourceReleaseRequirement] {
        [
            signoffRequirement(
                .reviewerSignoff,
                inputs.releaseManifest,
                roles: ["maintainer", "legal", "clean-room", "release"],
                notes: "Maintainer, legal, clean-room, and release reviewer signoff must be recorded."
            ),
            requirement(
                .publicReleaseApproval,
                inputs.releaseManifest,
                ready: releaseManifestIsApproved(inputs.releaseManifest.contents),
                notes: "Public release approval needs the line VERDICT: PASS, and no other VERDICT line, "
                    + "in the release manifest."
            )
        ]
    }

    /// Met only when the manifest has a sign-off line with a name and a date for every role.
    private static func signoffRequirement(
        _ kind: OpenSourceReleaseRequirementKind,
        _ manifest: ReleaseSourceFile,
        roles: [String],
        notes: String
    ) -> OpenSourceReleaseRequirement {
        let missing = roles.filter { !releaseManifestHasSignoff(manifest.contents, role: $0) }
        let wanted = missing.map { "Sign-off \($0): Name, YYYY-MM-DD" }.joined(separator: "; ")
        return requirement(
            kind,
            manifest,
            ready: missing.isEmpty,
            notes: missing.isEmpty
                ? notes
                : "\(notes) A person adds to \(manifest.path), each on a line of its own: \(wanted)."
        )
    }

    private static func requirement(
        _ kind: OpenSourceReleaseRequirementKind,
        _ file: ReleaseSourceFile,
        ready: Bool,
        notes: String
    ) -> OpenSourceReleaseRequirement {
        let finalized = file.problem == nil && ready
        return OpenSourceReleaseRequirement(
            kind: kind,
            sourcePath: file.path,
            present: file.exists,
            finalized: finalized,
            releaseBlocking: !finalized,
            notes: file.problem.map { "\(notes) \($0)" } ?? notes
        )
    }
}
