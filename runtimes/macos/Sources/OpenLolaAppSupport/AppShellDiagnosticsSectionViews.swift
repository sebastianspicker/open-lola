// Renders AppShellDiagnosticsSectionViews in the operator interface, keeping SwiftUI presentation distinct from execution and persistence state.
import OpenLolaCore
import SwiftUI

struct AppDiagnosticsSectionView: View {
    let report: NativeAppShellReport
    let operatorPlan: AppOperatorPrototypePlan
    let executionController: AppExecutionController

    @State private var copyFeedback: AppPasteboardCopyFeedback?

    var body: some View {
        let status = AppDiagnosticsStatusModel.make(report: report, executionController: executionController)
        VStack(alignment: .leading, spacing: 0) {
            DesignPanel(title: "Summary") {
                LabeledContent("Permissions", value: status.permissionsTitle)
                LabeledContent("Realtime safety", value: status.realtimeSafetyTitle)
                LabeledContent("Last process", value: status.processTitle)
                LabeledContent("Evidence", value: status.evidenceTitle)
            }
            DesignPanel(title: "Permissions") {
                AppShellPermissionsView(permissions: report.permissions)
            }
            DesignPanel(title: "Realtime safety") {
                AppShellBoundariesView(boundary: report.realtimeBoundary)
            }
            DesignPanel(title: "Measurement") {
                AppShellMetricsView(observer: report.metricsObserver)
                AppReadableMetric(label: "Evidence state", value: status.evidenceDetail)
            }
            DesignPanel(title: "Log files") {
                AppReportsView(plan: operatorPlan, executionController: executionController)
                HStack(spacing: AppSpacing.s) {
                    Button {
                        copyFeedback = AppPasteboard.copyFeedback(
                            executionController.stdoutPath,
                            target: "output path"
                        )
                    } label: {
                        Text("Copy output path")
                    }
                    Button {
                        copyFeedback = AppPasteboard.copyFeedback(
                            executionController.stderrPath,
                            target: "error path"
                        )
                    } label: {
                        Text("Copy error path")
                    }
                }
                if let copyFeedback {
                    AppCopyFeedbackText(feedback: copyFeedback)
                }
            }
        }
    }
}

struct AppValidationSectionView: View {
    @Binding var operatorSurface: NativeAppShellOperatorPrototypeState
    let report: NativeAppShellReport
    let operatorPlan: AppOperatorPrototypePlan
    let executionController: AppExecutionController
    let surfaceProbe: NativeAppShellSurfaceProbeReport
    let launchProbePlan: NativeAppShellLaunchProbePlan
    let appSettings: AppSettings
    let navigateToSection: (NativeAppShellSurfaceSectionID) -> Void

    var body: some View {
        let preflight = AppValidationPreflightModel.make(
            plan: operatorPlan,
            executionController: executionController,
            surfaceProbe: surfaceProbe
        )
        VStack(alignment: .leading, spacing: 0) {
            DesignPanel(title: "Next run") {
                VStack(alignment: .leading, spacing: AppSpacing.s) {
                    AppStatusBadge(
                        title: preflight.verdict.rawValue,
                        systemImage: preflight.verdict.systemImage,
                        tone: preflight.verdict.tone
                    )
                    Text(preflight.detail)
                        .font(.appBody)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    ForEach(preflight.blockers) { blocker in
                        HStack(alignment: .firstTextBaseline, spacing: AppSpacing.s) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(AppDesignSystem.stateWarning)
                            VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                                Text(blocker.title)
                                    .font(.appBody.weight(.semibold))
                                Text(blocker.remediation)
                                    .font(.appSmall)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                if let recovery = AppAdvancedControlRecoveryPolicy.recovery(
                                    for: blocker,
                                    plan: operatorPlan
                                ) {
                                    Text(recovery.detail)
                                        .font(.appSmall)
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                    Button {
                                        operatorSurface.controlMode = .advanced
                                        appSettings.controlMode = NativeAppShellControlMode.advanced.rawValue
                                        navigateToSection(.devices)
                                    } label: {
                                        Label(recovery.buttonTitle, systemImage: "slider.horizontal.3")
                                    }
                                }
                            }
                            Spacer(minLength: AppSpacing.s)
                            Button {
                                navigateToSection(blocker.targetSection)
                            } label: {
                                Text("Open \(blocker.targetSectionLabel)")
                            }
                        }
                    }
                }
            }
            DesignPanel(title: "Reports") {
                ForEach(AppValidationRow.rows(
                    report: report,
                    plan: operatorPlan,
                    executionController: executionController,
                    surfaceProbe: surfaceProbe
                )) { row in
                    LabeledContent(row.title) {
                        AppStatusBadge(title: row.detail, tone: row.tone)
                    }
                }
                Divider().padding(.vertical, AppSpacing.xxs)
                MetricsGrid {
                    AppReadableMetric(
                        label: "Supervisor report",
                        value: executionController.settings.supervisorReportPath,
                        monospaced: true
                    )
                    AppReadableMetric(label: "Output", value: executionController.stdoutPath, monospaced: true)
                    AppReadableMetric(label: "Errors", value: executionController.stderrPath, monospaced: true)
                }
            }
            DesignPanel(title: "App check") {
                AppShellProbeView(report: report, plan: launchProbePlan)
                Text(
                    "This stays PARTIAL until a measured report of a real run stands beside it. "
                        + "Source checks alone measure nothing."
                )
                    .font(.appBody)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }
}

private extension AppValidationPreflightVerdict {
    var systemImage: String {
        switch self {
        case .readyToValidate: "checkmark.seal"
        case .readyToStart: "checkmark.circle"
        case .blocked: "exclamationmark.triangle"
        case .running: "dot.radiowaves.left.and.right"
        case .evidenceIncomplete: "clock.badge.exclamationmark"
        }
    }

    var tone: Color {
        toneKind.color
    }
}

private extension AppValidationBlocker {
    var targetSectionLabel: String {
        switch targetSection {
        case .overview, .session: "the current step"
        case .devices: "Configure"
        case .streams, .routing, .diagnostics, .validation, .packetMonitor, .settings:
            AppSignalDeskSectionCopy.title(for: targetSection)
        }
    }
}
