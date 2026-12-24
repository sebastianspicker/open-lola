// Supplies transport-view formatting and actions, keeping presentational helpers out of the view body.
import SwiftUI

extension AppTransportView {
    var armButton: some View {
        Toggle(isOn: Binding(
            get: { executionController.armedForExecution },
            set: { executionController.armedForExecution = $0 }
        )) {
            Text("Arm this run")
                .font(.appSectionTitle)
        }
        .toggleStyle(AppArmSwitchStyle())
        .keyboardShortcut("e", modifiers: [.command, .shift])
        .disabled(armDisabled)
        .help(armHelp)
        .accessibilityLabel("Arm this run")
        .accessibilityValue(executionController.armedForExecution ? "Armed" : "Not armed")
        .accessibilityHint(armHelp)
    }

    var startButton: some View {
        Button("Start run", action: startSession)
            .buttonStyle(AppGoButtonStyle())
            .disabled(!startAvailable)
            .help(startHelp)
            .accessibilityHint(startHelp)
    }

    var stopButton: some View {
        Button("Stop run", role: .destructive, action: requestStop)
            .buttonStyle(AppStopButtonStyle())
            .help("Stop the active session")
    }

    @ViewBuilder
    var runControl: some View {
        if executionController.isRunning {
            stopButton
        } else {
            startButton
        }
    }

    var moreActionsMenu: some View {
        Menu {
            Button("Dry Run", systemImage: "play.slash.fill", action: performDryRun)
                .disabled(!dryRunAvailable)
                .help(dryRunAvailable ? "Prepare the route without starting media" : dryRunUnavailableHelp)
            Button("Validate Report", systemImage: "checkmark.seal", action: validateReport)
                .disabled(!validateAvailable)
                .help(validateHelp)
        } label: {
            Text("More")
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .controlSize(.large)
        .fixedSize()
        .help("Dry run and report validation")
        .accessibilityLabel("More run actions")
    }

    var routeSummary: String {
        let mode = plan.sessionMode.displayName
        let local = plan.topologyLocalPeer.trimmingCharacters(in: .whitespacesAndNewlines)
        let remote = plan.topologyRemotePeer.trimmingCharacters(in: .whitespacesAndNewlines)
        let ends = [local, remote].filter { !$0.isEmpty }
        return ends.isEmpty ? mode : "\(mode), \(ends.joined(separator: " and "))"
    }

    var evidenceStatusTitle: String {
        if executionController.hasValidatedRuntimeEvidence {
            return "Measured and validated"
        }
        if executionController.lastValidationResult == .partial {
            return partialEvidenceTitle
        }
        if executionController.lastValidationExitCode == 0 {
            return "Measurement incomplete"
        }
        if executionController.lastValidationExitCode != nil {
            return "Validation failed"
        }
        return executionController.lastLatencyMetrics == nil ? "Not measured" : "Not validated"
    }

    private var partialEvidenceTitle: String {
        if executionController.lastRunWasDryRun { return "Dry run, nothing measured" }
        return switch executionController.lastRunEnding {
        case .failed: "Report valid, run failed"
        case .stopped: "Report valid, run stopped early"
        case .completed, nil: "Evidence incomplete"
        }
    }

    /// The controller's last message, and while nothing runs also what is needed to start.
    var statusLine: String {
        if executionController.isRunning { return executionController.status }
        return executionController.status == AppExecutionController.idleStatus
            ? startHelp : "\(executionController.status) \(startHelp)"
    }

    var evidenceStatusTone: Color {
        if executionController.hasValidatedRuntimeEvidence {
            return AppDesignSystem.stateLive
        }
        if executionController.lastValidationResult != .partial, executionController.lastValidationExitCode != nil {
            return AppDesignSystem.stateWarning
        }
        return .secondary
    }

    var dryRunAvailable: Bool {
        isWorkflowAvailable && plan.isConfigured && !executionController.isRunning
    }

    var startAvailable: Bool {
        AppTransportStartPolicy.canStart(
            armedForExecution: executionController.armedForExecution,
            dryRunAvailable: dryRunAvailable,
            lastValidationResult: executionController.lastValidationResult,
            hasValidatedRuntimeEvidence: executionController.hasValidatedRuntimeEvidence,
            requiresValidatedRuntimeEvidence: !operatorSurface.sessionMode.usesPostRunValidationStart
        )
    }

    var validateAvailable: Bool {
        executionController.validationReadiness(operatorSurface: operatorSurface).isReady
    }

    var isWorkflowAvailable: Bool {
        AppTransportWorkflowPolicy.isWorkflowAvailable(sessionMode: operatorSurface.sessionMode)
    }

    var armDisabled: Bool {
        AppRuntimeInputLock.mutatingInputsLocked(isRunning: executionController.isRunning) || !isWorkflowAvailable
    }

    var armHelp: String {
        if !isWorkflowAvailable {
            return "Choose a supported workflow before arming"
        }
        return executionController.armedForExecution ? "Switch off so that nothing can start" : "Allows capture and transmission once you press Start run"
    }

    var startHelp: String {
        if !plan.isConfigured { return "Complete the setup on Configure to start a run." }
        if operatorSurface.sessionMode == .directMacPeer {
            return startAvailable
                ? "Starts both ends on this Mac. Validate the report afterwards."
                : "Local rehearsal on this Mac. Arm the run to start it."
        }
        if operatorSurface.sessionMode.usesPostRunValidationStart {
            return startAvailable
                ? "Starts the session. Validate its report afterwards."
                : "Complete the setup and arm the run to start it."
        }
        if executionController.lastValidationResult != .passed
            || !executionController.hasValidatedRuntimeEvidence {
            return "Validate the current report before starting."
        }
        return startAvailable ? "Starts the armed run." : "Arm the run to start it."
    }

    var dryRunUnavailableHelp: String {
        if executionController.isRunning { return "Stop the active session before a dry run" }
        if !isWorkflowAvailable { return "Choose a supported workflow before a dry run" }
        return "Complete the route configuration before a dry run"
    }

    var validateHelp: String {
        executionController.validationReadiness(operatorSurface: operatorSurface).unavailableMessage
            ?? "Validate the latest session report"
    }

    func performDryRun() {
        if executionController.prepareExecution(from: operatorSurface) {
            operatorSurface.commandIntent = .handoffRequested
            executionController.dryRun(operatorSurface: operatorSurface)
        }
    }

    func startSession() {
        guard executionController.prepareExecution(from: operatorSurface) else { return }
        if executionController.startArmed(operatorSurface: operatorSurface) {
            operatorSurface.commandIntent = .runRequested
        } else {
            operatorSurface.commandIntent = .idle
        }
    }

    func validateReport() {
        executionController.validateReport(operatorSurface: operatorSurface)
    }
}
