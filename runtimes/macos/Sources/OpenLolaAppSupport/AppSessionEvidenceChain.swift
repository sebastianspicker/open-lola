// Renders AppSessionEvidenceChain in the operator interface, keeping SwiftUI presentation distinct from execution and persistence state.
import SwiftUI

// MARK: - Model

/// How far a stage got. Only a validated report turns green.
enum AppSessionEvidenceChainTone: Equatable {
    case source, planned, observed, validated, neutral
}

/// One stage on the way from seen devices to a validated report.
struct AppSessionEvidenceChainStage: Identifiable, Equatable {
    var id: String
    var title: String
    var state: String
    var note: String
    var tone: AppSessionEvidenceChainTone
    /// True only for a report that passed validation.
    var isPassed: Bool = false
}

// MARK: - Policy (testable)

/// Builds evidence-chain stages from simple execution-like inputs (no heavy imports).
enum AppSessionEvidenceChainPolicy {
    // swiftlint:disable:next function_parameter_count
    static func stages(
        readinessConfigured: Bool,
        sessionState: AppSessionState,
        hasValidatedRuntimeEvidence: Bool,
        lastExitCode: Int?,
        lastValidationExitCode: Int?,
        isRunning: Bool,
        packetEvidenceAvailable: Bool,
        sourceState: String = "Capability",
        sourceNote: String = "Which devices this Mac has. This measures nothing.",
        plannedRouteNote: String = "Set for the next run."
    ) -> [AppSessionEvidenceChainStage] {
        [
            make("source", "Devices", sourceState, sourceNote, .source),
            planned(configured: readinessConfigured, routeNote: plannedRouteNote),
            observed(
                sessionState: sessionState,
                isRunning: isRunning,
                lastExitCode: lastExitCode,
                hasValidated: hasValidatedRuntimeEvidence
            ),
            validated(
                hasValidated: hasValidatedRuntimeEvidence,
                lastValidationExitCode: lastValidationExitCode,
                sessionState: sessionState,
                packetEvidenceAvailable: packetEvidenceAvailable
            )
        ]
    }

    private static func make(
        _ id: String,
        _ title: String,
        _ state: String,
        _ note: String,
        _ tone: AppSessionEvidenceChainTone,
        isPassed: Bool = false
    ) -> AppSessionEvidenceChainStage {
        .init(id: id, title: title, state: state, note: note, tone: tone, isPassed: isPassed)
    }

    private static func planned(configured: Bool, routeNote: String) -> AppSessionEvidenceChainStage {
        configured
            ? make("planned", "Plan", "Complete", routeNote, .planned)
            : make("planned", "Plan", "Setup required", "Choose devices and the other end first.", .neutral)
    }

    private static func observed(
        sessionState: AppSessionState,
        isRunning: Bool,
        lastExitCode: Int?,
        hasValidated: Bool
    ) -> AppSessionEvidenceChainStage {
        let active: Set<AppSessionState> = [.connecting, .supervisorRunning, .dryRunRunning, .validating]
        if isRunning || active.contains(sessionState) {
            return make("observed", "Run", "Running", "The session process is active. Meters show only this Mac.", .observed)
        }
        if sessionState == .error {
            return make("observed", "Run", "Failed", "The last run did not end well.", .observed)
        }
        let recorded: Set<AppSessionState> = [.awaitingEvidence, .validated, .receiverWarning]
        if lastExitCode != nil || recorded.contains(sessionState) || hasValidated {
            return make("observed", "Run", "Recorded", "Values come from the saved report, not from a live session.", .observed)
        }
        return make("observed", "Run", "Not measured", "No report of a finished run is loaded.", .neutral)
    }

    private static func validated(
        hasValidated: Bool,
        lastValidationExitCode: Int?,
        sessionState: AppSessionState,
        packetEvidenceAvailable: Bool
    ) -> AppSessionEvidenceChainStage {
        if hasValidated {
            let note = packetEvidenceAvailable
                ? "Complete, with usable media and recorded packets."
                : "Complete, with usable media."
            return make("validated", "Report", "Passed", note, .validated, isPassed: true)
        }
        if let exit = lastValidationExitCode {
            return exit == 0
                ? make("validated", "Report", "Incomplete", "The report is readable, but parts of the measurement are missing.", .neutral)
                : make("validated", "Report", "Failed", "The latest report did not pass validation.", .neutral)
        }
        if sessionState == .awaitingEvidence {
            return make("validated", "Report", "Not validated yet", "The run is finished. Validate its report next.", .neutral)
        }
        return make("validated", "Report", "Not validated", "Nothing has been validated for this run.", .neutral)
    }
}

// MARK: - View

/// The four steps from seen devices to a validated report, each with its state in words.
struct AppSessionEvidenceChain: View {
    let stages: [AppSessionEvidenceChainStage]

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            Text("Evidence")
                .font(.appSectionTitle)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(stages) { stage in
                    Divider()
                    row(stage)
                }
            }
        }
    }

    private func row(_ stage: AppSessionEvidenceChainStage) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppSpacing.m) {
            HStack(spacing: AppSpacing.xs) {
                AppNoteheadBullet(filled: stage.tone != .neutral)
                    .foregroundStyle(stage.isPassed ? AppDesignSystem.stateLive : AppDesignSystem.interactionAccent)
                Text(stage.title).foregroundStyle(.secondary)
            }
            .frame(width: 148, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(stage.state)
                    .fontWeight(.medium)
                    .foregroundStyle(stage.isPassed ? AppDesignSystem.stateLive : .primary)
                Text(stage.note)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(stage.title): \(stage.state). \(stage.note)")
    }
}
