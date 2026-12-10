// Defines AppTransportPolicies decision policy, keeping selection rules independent from UI and execution flow.
import OpenLolaCore
import SwiftUI

enum AppTransportStopConfirmationPolicy {
    static let stopConfirmationTitle = "Stop active supervisor run?"
    static let stopConfirmationButtonTitle = "Stop Supervisor Run"
    static let stopConfirmationMessage = "Stopping ends the current active supervisor run."
    static let quitConfirmationTitle = "Quit while supervisor is running?"
    static let quitConfirmationButtonTitle = "Quit and Stop Supervisor"
    static let quitConfirmationMessage = "A supervisor run is active. Quitting will stop it."

    static func requiresConfirmation(isRunning: Bool, lastRunWasDryRun: Bool) -> Bool {
        isRunning && !lastRunWasDryRun
    }
}

enum AppTransportWorkflowPolicy {
    static func isWorkflowAvailable(sessionMode: NativeAppShellSessionMode) -> Bool {
        sessionMode.supportsAppExecution
    }
}

enum AppTransportStartPolicy {
    static func canStart(
        armedForExecution: Bool,
        dryRunAvailable: Bool,
        lastValidationResult: AppValidationResult,
        hasValidatedRuntimeEvidence: Bool,
        requiresValidatedRuntimeEvidence: Bool = true
    ) -> Bool {
        let evidenceReady = !requiresValidatedRuntimeEvidence
            || (lastValidationResult == .passed && hasValidatedRuntimeEvidence)
        return armedForExecution
            && dryRunAvailable
            && evidenceReady
    }
}
