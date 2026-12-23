import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Creates source-only hardening claims and upgrades gates from an output directory without treating fixture files as release proof.
import Foundation

/// Creates deterministic synthetic release-hardening evidence that exercises report validation without claiming physical measurement.
public enum ReleaseHardeningSyntheticSmoke {
    public static func run() -> ReleaseHardeningReport {
        ReleaseHardeningReport(
            identity: ReleaseHardeningReport.Identity(
                id: "m14-release-hardening-synthetic-smoke",
                title: "M14 release hardening synthetic smoke",
                capturedAt: "2026-05-03T00:00:00Z",
                runMode: .synthetic
            ),
            evidence: ReleaseHardeningReport.Evidence(
                publicDocs: cleanReleasePublicDocAudit(),
                claims: releaseHardeningClaims(),
                verificationGates: releaseHardeningVerificationGates(),
                benchmarkComparison: releaseHardeningBenchmarkComparison(),
                packagingReadiness: releaseHardeningPackagingReadiness()
            ),
            outcome: ReleaseHardeningReport.Outcome(
                remainingPartialGates: releaseHardeningRemainingPartialGates(),
                verdict: .partial,
                notes: "Synthetic M14 release ledger; no release PASS claim is made."
            )
        )
    }
}

/// Builds the release-hardening handoff from the reports beside its output.
///
/// It reads and validates those files. It starts no program, so no script, build or audit counts as done.
public enum ReleaseHardeningRunner {
    public static func run(configuration: ReleaseHardeningRunConfiguration) -> ReleaseHardeningReport {
        var report = ReleaseHardeningSyntheticSmoke.run()
        let directory = URL(fileURLWithPath: configuration.outputPath).deletingLastPathComponent()
        let benchmarks = attachedBenchmarkReports(directory)
        let packaging = attachedReport(
            PackagingFieldTestReport.self, "m15-packaging-field.json", id: \.id,
            validator: "validate-packaging-field-report", directory: directory
        )
        report.id = "m14-release-hardening-run"
        report.title = "M14 release hardening handoff"
        report.capturedAt = ISO8601DateFormatter().string(from: Date())
        report.publicDocs.publicDocsAudited = false
        report.publicDocs.cleanRoomRulesReviewed = false
        report.publicDocs.publicationRedactionsReviewed = false
        report.publicDocs.evidenceLabelsPresent = false
        report.packagingReadiness = attachedPackagingReadiness(packaging)
        report.verificationGates = releaseHardeningRunnerVerificationGates(
            benchmarks: benchmarks,
            packaging: packaging
        )
        report.remainingPartialGates = releaseHardeningRunnerRemainingPartialGates(
            benchmarks: benchmarks,
            packaging: packaging
        )
        report.notes = "Bounded M14 handoff for \(configuration.outputPath). Not executed or audited here: "
            + "docs verifier, public docs audit, shellcheck, Swift build and tests, release smoke. "
            + "Final release PASS still needs measured gates."
        return report
    }
}

/// A report file beside the output, as far as this command could check it.
private struct AttachedReport {
    var fileName: String
    var validationCommand: String
    var present: Bool
    /// Set only for a file that decoded and validated.
    var verdict: MeasurementVerdict?
    var id: String?

    var status: String {
        if let verdict { return "\(fileName): \(verdict.rawValue)" }
        return "\(fileName): \(present ? "not a valid report" : "not attached")"
    }
}

private func attachedReport<Report: ReportValidatingArtifact>(
    _ type: Report.Type,
    _ fileName: String,
    id: KeyPath<Report, String>,
    validator: String,
    directory: URL
) -> AttachedReport {
    let url = directory.appendingPathComponent(fileName)
    let report = try? Report.readValidated(from: url)
    return AttachedReport(
        fileName: fileName,
        validationCommand: ".build/debug/open-lola \(validator) \(url.path)",
        present: FileManager.default.fileExists(atPath: url.path),
        verdict: report?.verdict,
        id: report?[keyPath: id]
    )
}

private func attachedBenchmarkReports(_ directory: URL) -> [AttachedReport] {
    [
        attachedReport(
            PerformanceAuditReport.self, "m12-apple-silicon-performance.json", id: \.id,
            validator: "validate-performance-audit-report", directory: directory
        ),
        attachedReport(
            E2EBenchmarkReport.self, "m13-e2e-integrated-benchmark.json", id: \.id,
            validator: "validate-e2e-benchmark-report", directory: directory
        ),
        attachedReport(
            FasterThanLoLaClosureReport.self, "f10-faster-than-lola-closure.json", id: \.id,
            validator: "validate-faster-than-lola-closure", directory: directory
        )
    ]
}

private func attachedPackagingReadiness(_ packaging: AttachedReport) -> ReleasePackagingReadiness {
    var readiness = releaseHardeningPackagingReadiness()
    readiness.packagingReportId = packaging.id ?? "m15-packaging-field-report-required"
    readiness.packagingVerdict = packaging.verdict ?? .partial
    readiness.generatedArtifactsExcluded = false
    readiness.notes = "\(packaging.status). Signing, clean-Mac launch and the exclusion of generated "
        + "artifacts were not checked by this command."
    return readiness
}

private func cleanReleasePublicDocAudit() -> ReleasePublicDocAudit {
    ReleasePublicDocAudit(
        reviewStatus: ReleasePublicDocAudit.ReviewStatus(
            publicDocsAudited: true,
            cleanRoomRulesReviewed: true,
            publicationRedactionsReviewed: true,
            evidenceLabelsPresent: true
        ),
        findings: ReleasePublicDocAudit.Findings(
            forbiddenTokens: [],
            internalEvidenceLinks: [],
            proprietaryLeakage: [],
            unsupportedCompatibilityClaims: [],
            generatedArtifacts: []
        )
    )
}

private func releaseHardeningClaims() -> [ReleaseClaimReference] {
    [
        ReleaseClaimReference(
            claim: "Public release docs are clean-room safe at source-validation level.",
            evidenceKind: .publicDocumentation,
            sourcePath: "docs/release-boundary.md",
            sourceVerdict: .partial,
            notes: "The public docs verifier owns the leakage scan."
        ),
        ReleaseClaimReference(
            claim: "Packaging and clean-Mac readiness remain PARTIAL until measured field evidence exists.",
            evidenceKind: .measuredReport,
            sourcePath: "reports/M15_PACKAGING_FIELD_TEST_2026-05-02.md",
            sourceVerdict: .partial,
            notes: "M15 source validation exists; signing, notarization, Gatekeeper, and clean-Mac evidence are open."
        )
    ]
}

private func releaseHardeningVerificationGates() -> [ReleaseVerificationGate] {
    [
        ReleaseVerificationGate(
            name: "docs verifier",
            kind: .docs,
            command: "bash tools/verify-docs.sh",
            passed: true,
            verdict: .pass,
            notes: "Required public docs and clean-room release surface gate."
        ),
        ReleaseVerificationGate(
            name: "shellcheck",
            kind: .shell,
            command: "shellcheck -x tools/*.sh tools/lib/*.sh",
            passed: false,
            verdict: .partial,
            notes: "Required shell hygiene gate for release scripts."
        ),
        ReleaseVerificationGate(
            name: "swift build",
            kind: .swiftBuild,
            command: "swift build",
            passed: false,
            verdict: .partial,
            notes: "Required SwiftPM build gate."
        ),
        ReleaseVerificationGate(
            name: "release hardening smoke",
            kind: .cliSmoke,
            command: ".build/debug/open-lola release-hardening-synthetic-smoke",
            passed: false,
            verdict: .partial,
            notes: "User-surface probe for the release-hardening ledger."
        )
    ]
}

private func releaseHardeningBenchmarkComparison() -> ReleaseBenchmarkComparison {
    ReleaseBenchmarkComparison(
        selectedProfile: "audio-first field-ready profile",
        m12ReportId: "m12-apple-silicon-performance-required",
        m13ReportId: "m13-e2e-integrated-benchmark-required",
        currentBenchmarkReportId: "f10-faster-than-lola-closure-required",
        comparedWithAcceptedReports: false,
        regressionDetected: false,
        notes: "Measured M12 Apple Silicon, M13 E2E, and F10 benchmark evidence is still required before release PASS."
    )
}

private func releaseHardeningPackagingReadiness() -> ReleasePackagingReadiness {
    ReleasePackagingReadiness(
        packagingReportId: "M15_PACKAGING_FIELD_TEST_2026-05-02",
        packagingVerdict: .partial,
        cleanMacVerdict: .partial,
        signingVerdict: .partial,
        generatedArtifactsExcluded: true,
        notes: "M15 ad-hoc package source validation exists; Developer ID " +
            "signing and clean-Mac launch evidence remain open."
    )
}

private func releaseHardeningRemainingPartialGates() -> [String] {
    ["swift-build-and-test", "regression-benchmark-comparison", "developer-id-notarization", "clean-mac-field-test"]
}

private func releaseHardeningRunnerVerificationGates(
    benchmarks: [AttachedReport],
    packaging: AttachedReport
) -> [ReleaseVerificationGate] {
    var gates = releaseHardeningVerificationGates()
    if let docs = gates.firstIndex(where: { $0.kind == .docs }) {
        gates[docs].passed = false
        gates[docs].verdict = .partial
        gates[docs].notes = "Not executed by this command. Run bash tools/verify-docs.sh."
    }
    return gates + [
        attachedReportGate("benchmark report presence", .benchmark, benchmarks),
        attachedReportGate("packaging report presence", .packaging, [packaging])
    ]
}

/// Passes only when every file validated with verdict pass.
private func attachedReportGate(
    _ name: String,
    _ kind: ReleaseVerificationGateKind,
    _ reports: [AttachedReport]
) -> ReleaseVerificationGate {
    let passed = reports.allSatisfy { $0.verdict == .pass }
    let failed = reports.contains { $0.verdict == .fail }
    return ReleaseVerificationGate(
        name: name,
        kind: kind,
        command: reports.map(\.validationCommand).joined(separator: " && "),
        passed: passed,
        verdict: failed ? .fail : passed ? .pass : .partial,
        notes: "Read and validated beside the output: " + reports.map(\.status).joined(separator: "; ") + "."
    )
}

private func releaseHardeningRunnerRemainingPartialGates(
    benchmarks: [AttachedReport],
    packaging: AttachedReport
) -> [String] {
    var gates = [
        "docs-verifier-not-executed-by-runner",
        "public-docs-audit-not-performed",
        "shellcheck-not-executed-by-runner",
        "swift-build-not-executed-by-runner",
        "swift-test-not-executed-by-runner",
        "release-smoke-not-executed-by-runner",
        "developer-id-notarization",
        "clean-mac-field-test"
    ]
    gates += attachedReportGaps("benchmark-reports", benchmarks)
    gates += attachedReportGaps("packaging-report", [packaging])
    return gates
}

private func attachedReportGaps(_ prefix: String, _ reports: [AttachedReport]) -> [String] {
    var gaps: [String] = []
    if reports.contains(where: { !$0.present }) {
        gaps.append("\(prefix)-not-attached")
    }
    if reports.contains(where: { $0.present && $0.verdict == nil }) {
        gaps.append("\(prefix)-not-valid")
    }
    if reports.contains(where: { $0.verdict != nil && $0.verdict != .pass }) {
        gaps.append("\(prefix)-not-pass")
    }
    return gaps
}
