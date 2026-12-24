// Renders AppExecutionView in the operator interface, keeping SwiftUI presentation distinct from execution and persistence state.
import OpenLolaCore
import SwiftUI

/// Problems of the plan or the last run; they stand above the page's content.
struct AppExecutionWarnings: View {
    @Bindable var executionController: AppExecutionController
    let plan: AppOperatorPrototypePlan

    var body: some View {
        if let validationError = plan.validationError {
            AppWarningBanner(title: "\(plan.sessionMode.displayName): the settings do not fit together", message: validationError)
        }
        if let error = executionController.lastError {
            AppWarningBanner(
                title: "The last action failed",
                message: error.replacingOccurrences(of: "Error Domain=NSCocoaErrorDomain Code=4 ", with: ""),
                detail: AppExecutionErrorGuidance.detail(for: error),
                dismissAction: { executionController.lastError = nil }
            )
        }
    }
}

struct AppExecutionView: View {
    @Binding var operatorSurface: NativeAppShellOperatorPrototypeState
    @Bindable var executionController: AppExecutionController
    let plan: AppOperatorPrototypePlan
    let inputsLocked: Bool

    var body: some View {
        Group {
            DisclosureGroup("Run details") {
                VStack(alignment: .leading, spacing: AppSpacing.s) {
                    MetricsGrid {
                        AppReadableMetric(label: "Executable", value: resolvedExecutablePath, monospaced: true)
                        if plan.sessionMode == .windowsLoLa {
                            AppReadableMetric(
                                label: "Report",
                                value: operatorSurface.windowsLoLaPeerFields.outputPath,
                                monospaced: true
                            )
                            AppReadableMetric(label: "Peer", value: operatorSurface.windowsLoLaPeerFields.windowsHost)
                        } else if plan.sessionMode == .directMacPeer {
                            AppReadableMetric(
                                label: "Plan",
                                value: executionController.settings.planPath,
                                monospaced: true
                            )
                            AppReadableMetric(
                                label: "Supervisor",
                                value: executionController.settings.supervisorReportPath,
                                monospaced: true
                            )
                        } else {
                            AppReadableMetric(
                                label: "Report",
                                value: plan.externalConnectorFields.outputPath,
                                monospaced: true
                            )
                            AppReadableMetric(label: "Peer", value: plan.externalConnectorFields.peerHost)
                        }
                        LabeledContent("Require preflight", value: yesNo(executionController.settings.effectiveRequirePreflight))
                        LabeledContent("Running", value: yesNo(executionController.isRunning))
                        LabeledContent(
                            "Last exit",
                            value: AppProcessExitDisplay.title(executionController.lastExitCode)
                        )
                    }
                    if showsDryRunBadge {
                        AppStatusBadge(
                            title: "Dry run",
                            systemImage: "play.slash.fill",
                            tone: AppDesignSystem.stateWarning
                        )
                    }
                    HStack {
                        if executionController.isRunning {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Button("Write Plan") {
                            guard executionController.writePlanOrLogError(from: operatorSurface) else {
                                return
                            }
                        }
                        .disabled(inputsLocked || plan.sessionMode != .directMacPeer)
                        .help(inputsLocked ? AppRuntimeInputLock.lockedHelp : "Write the current two-peer plan")
                    }
                }
            }

            DisclosureGroup("Commands and logs") {
                VStack(alignment: .leading, spacing: AppSpacing.m) {
                    DesignPanel(title: "Dry run") {
                        Text("Prepares the run with the present settings and starts no media.")
                            .foregroundStyle(.secondary)
                        commandBlock(result: executionController.executionCommand(
                            executablePath: currentExecutablePath,
                            operatorSurface: operatorSurface,
                            dryRun: true
                        ))
                    }
                    AppOperatorCommandsView(plan: plan)
                    AppLogsView(executionController: executionController)
                }
            }
        }
    }

    private var resolvedExecutablePath: String {
        AppExecutablePathResolver.resolve(currentExecutablePath).displayPath
    }

    private var showsDryRunBadge: Bool {
        executionController.phase == .dryRunRunning
            || (executionController.phase == .runFinished && executionController.lastRunWasDryRun)
    }

    private var currentExecutablePath: String {
        switch operatorSurface.sessionMode {
        case .directMacPeer:
            return operatorSurface.directPeerCommandFields.executablePath
        case .windowsLoLa:
            return operatorSurface.windowsLoLaPeerFields.executablePath
        case .jackTrip:
            return operatorSurface.jackTripPeerFields.executablePath
        case .ultraGrid:
            return operatorSurface.ultraGridPeerFields.executablePath
        }
    }

    @ViewBuilder
    private func commandBlock(result: Result<[String], Error>) -> some View {
        switch result {
        case .success(let command):
            AppCommandReviewBlock(title: "Command", command: command)
        case .failure(let error):
            Label(String(describing: error), systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
        }
    }
}

enum AppProcessExitDisplay {
    static func title(_ exitCode: Int?) -> String {
        guard let exitCode else {
            return "None"
        }
        switch exitCode {
        case 0:
            return "Exited cleanly"
        case -15, 15, 143:
            return "Stopped by operator"
        default:
            return "Unexpected exit (code \(exitCode))"
        }
    }
}

enum AppCommandPreview {
    static func copyText(_ command: [String]) -> String {
        shellLine(command)
    }

    static func shellLine(_ command: [String]) -> String {
        NativeAppShellCommandLine.shellLine(command)
    }

    static func multilineDisplay(_ command: [String]) -> String {
        guard let first = command.first else {
            return ""
        }
        let arguments = command.dropFirst().map { "  \(NativeAppShellCommandLine.escapedArgument($0))" }
        return ([NativeAppShellCommandLine.escapedArgument(first)] + arguments).joined(separator: " \\\n")
    }
}

struct AppCommandReviewBlock: View {
    let title: String
    var detail: String?
    let command: [String]

    @State private var copyFeedback: AppPasteboardCopyFeedback?

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.appSectionTitle)
                    if let detail {
                        Text(detail)
                            .font(.appSmall)
                            .foregroundStyle(.tertiary)
                    }
                }
                Spacer(minLength: AppSpacing.xs)
                Button {
                    copyFeedback = AppPasteboard.copyFeedback(
                        AppCommandPreview.copyText(command),
                        target: "exact command"
                    )
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .font(.appSmall)
                .buttonStyle(.plain)
                .appCompactToolButtonHitTarget()
                .help("Copy exact command")
                .accessibilityLabel("Copy \(title)")
            }
            if let copyFeedback {
                AppCopyFeedbackText(feedback: copyFeedback)
            }
            ScrollView([.horizontal, .vertical]) {
                Text(AppCommandPreview.multilineDisplay(command))
                    .font(.appMono)
                    .textSelection(.enabled)
                    .lineLimit(nil)
                    .fixedSize(horizontal: true, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 96, maxHeight: 180, alignment: .topLeading)
            .padding(AppSpacing.s)
            .background(AppDesignSystem.elevatedBackground, in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .stroke(AppDesignSystem.panelBorder, lineWidth: 1)
            }
            .help("Displayed one argument per line. Copy preserves the exact shell command.")
            .accessibilityLabel("Generated command: \(title)")
            .accessibilityHint("Displayed one argument per line. Copy preserves the exact shell command.")
        }
    }
}
