// Composes the Check, Run and Review pages over the existing runtime controller.
import OpenLolaCore
import SwiftUI

struct AppSessionSectionView: View {
    var phase: AppSessionPhase? = nil
    let previewState: AppPreviewReceiverState
    @Binding var operatorSurface: NativeAppShellOperatorPrototypeState
    let executionController: AppExecutionController
    let operatorPlan: AppOperatorPrototypePlan
    let captureReport: LoLaCompatibilityCaptureReport?
    let sessionState: AppSessionState
    let inputsLocked: Bool
    let navigateToSection: (NativeAppShellSurfaceSectionID) -> Void

    private var selectedPhase: AppSessionPhase {
        phase ?? AppSessionPhaseRailPolicy.currentPhase(
            sessionState: sessionState,
            hasValidatedRuntimeEvidence: executionController.hasValidatedRuntimeEvidence,
            lastExitCode: executionController.lastExitCode
        )
    }

    private var summary: AppSessionSummary {
        AppSessionSummary(surface: operatorSurface, plan: operatorPlan)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.l) {
            AppPageHeader(title: pageTitle, detail: pageDetail) {
                if selectedPhase == .live { runClock }
            }
            AppExecutionWarnings(executionController: executionController, plan: operatorPlan)
            switch selectedPhase {
            case .setup, .ready:
                checkPage
            case .live:
                runPage
            case .review:
                reviewPage
            }
            VStack(spacing: 0) {
                AppExecutionView(
                    operatorSurface: $operatorSurface,
                    executionController: executionController,
                    plan: operatorPlan,
                    inputsLocked: inputsLocked
                )
            }
            .padding(.top, AppSpacing.s)
        }
    }

    // MARK: - Titles

    private var pageTitle: String {
        switch selectedPhase {
        case .setup, .ready:
            operatorPlan.isConfigured ? "Check the session" : "The setup is not complete"
        case .live:
            liveTitle
        case .review:
            executionController.lastRunEnding == .completed && !executionController.lastRunWasDryRun
                ? "The run is finished" : "Review the last run"
        }
    }

    private var liveTitle: String {
        guard executionController.isRunning else { return "Nothing is running" }
        switch executionController.phase {
        case .dryRunRunning: return "Dry run in progress"
        case .validationRunning: return "Checking the report"
        case .preflightRunning: return "Checking the connection"
        case .stopRequested: return "Stopping"
        default: return "The session is running"
        }
    }

    private var pageDetail: String {
        switch selectedPhase {
        case .setup, .ready:
            operatorPlan.isConfigured
                ? "This is what the next run uses."
                : "Go back to Configure and fill in what is missing."
        case .live:
            executionController.isRunning ? executionController.status : "Arm the run, then press Start run."
        case .review:
            "A run that finished is not yet a measured result. Validate its report to see what it shows."
        }
    }

    private var runClock: some View {
        HStack(alignment: .firstTextBaseline, spacing: AppSpacing.xs) {
            Text(clock(executionController.elapsedSeconds))
                .font(.appDisplay(24))
            Text("of \(clock(summary.durationSeconds))")
                .foregroundStyle(.secondary)
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Elapsed time")
        .accessibilityValue("\(executionController.elapsedSeconds) of \(summary.durationSeconds) seconds")
    }

    private func clock(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    // MARK: - Pages

    private var checkPage: some View {
        AppSessionColumns {
            VStack(alignment: .leading, spacing: AppSpacing.l) {
                AppValueList(title: "Devices", rows: summary.deviceRows)
                AppValueList(title: "Formats", rows: summary.formatRows)
            }
        } aside: {
            AppStartChecks(
                surface: operatorSurface,
                plan: operatorPlan,
                armed: executionController.armedForExecution,
                navigate: navigateToSection
            )
        }
    }

    private var runPage: some View {
        AppSessionColumns {
            VStack(alignment: .leading, spacing: AppSpacing.l) {
                readouts
                processRows
            }
        } aside: {
            AppPreviewStatusView(previewState: previewState, navigate: navigateToSection)
        }
    }

    private var reviewPage: some View {
        AppSessionColumns {
            VStack(alignment: .leading, spacing: AppSpacing.l) {
                readouts
                processRows
                evidenceChain
            }
        } aside: {
            reviewSummary
        }
    }

    private var readouts: some View {
        AppRunReadoutsView(
            audioLatencyMs: executionController.lastLatencyMetrics?.audioLatencyMs,
            packetLossPercent: executionController.lastLatencyMetrics?.packetLossPercent,
            jitterMs: executionController.lastLatencyMetrics?.jitterMs,
            evidenceStatusMessage: executionController.lastLatencyMetrics?.evidenceStatusMessage
        )
    }

    private var processRows: some View {
        AppValueList(title: "Process", rows: [
            .init(label: "Status", value: executionController.status),
            .init(label: "Last exit", value: AppProcessExitDisplay.title(executionController.lastExitCode))
        ])
    }

    private var reviewSummary: some View {
        let validated = executionController.hasValidatedRuntimeEvidence
        return VStack(alignment: .leading, spacing: AppSpacing.m) {
            Text("What the run shows")
                .font(.appSectionTitle)
                .accessibilityAddTraits(.isHeader)
            Label(
                validated ? "The report is validated" : unvalidatedTitle,
                systemImage: validated ? "checkmark.seal.fill" : "circle.dotted"
            )
            .foregroundStyle(validated ? AppDesignSystem.stateLive : .primary)
            Text("Validation reads the report of the last run and names what is measured and what is missing.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: AppSpacing.s) {
                Button("Open validation") { navigateToSection(.validation) }
                Button("Look at packets") { navigateToSection(.packetMonitor) }
            }
            Button("Set up another run") { navigateToSection(.devices) }
        }
        .buttonStyle(.bordered)
    }

    private var unvalidatedTitle: String {
        switch executionController.lastValidationResult {
        case .partial: "The report is valid, but the evidence is incomplete"
        case .failed: "The validation failed"
        case .unknown, .passed: "The report is not validated yet"
        }
    }

    private var evidenceChain: some View {
        AppSessionEvidenceChain(
            stages: AppSessionEvidenceChainPolicy.stages(
                readinessConfigured: operatorPlan.isConfigured,
                sessionState: sessionState,
                hasValidatedRuntimeEvidence: executionController.hasValidatedRuntimeEvidence,
                lastExitCode: executionController.lastExitCode,
                lastValidationExitCode: executionController.lastValidationExitCode,
                isRunning: executionController.isRunning,
                packetEvidenceAvailable: (captureReport?.summary.packetCount ?? 0) > 0,
                sourceState: AppSessionRunLabels.sourceState(inventory: operatorSurface.inventory),
                plannedRouteNote: AppSessionRunLabels.plannedRouteNote(plan: operatorPlan)
            )
        )
    }
}
