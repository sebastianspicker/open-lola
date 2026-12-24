// Defines the session phases and which one a session state belongs to, for navigation and the Session workspace.

// MARK: - Phase model

/// Operator sequence phases of the Session workspace.
enum AppSessionPhase: String, CaseIterable, Identifiable, Equatable {
    case setup = "Setup"
    case ready = "Ready"
    case live = "Live"
    case review = "Review"

    var id: String { rawValue }

    var stepNumber: Int {
        switch self {
        case .setup: 1
        case .ready: 2
        case .live: 3
        case .review: 4
        }
    }
}

// MARK: - Policy (testable)

/// Pure phase-selection policy for the Session workspace.
enum AppSessionPhaseRailPolicy {
    /// Maps session state and light execution evidence to the current operator phase.
    static func currentPhase(
        sessionState: AppSessionState,
        hasValidatedRuntimeEvidence: Bool = false,
        lastExitCode: Int? = nil
    ) -> AppSessionPhase {
        switch sessionState {
        case .unconfigured:
            return .setup
        case .ready, .armed:
            return .ready
        case .connecting, .supervisorRunning, .dryRunRunning, .validating:
            return .live
        case .awaitingEvidence, .validated, .receiverWarning:
            return .review
        case .error:
            // Stay inside the existing sequence; do not invent a fifth phase.
            // Prefer Review when a run left exit evidence; otherwise Live.
            if hasValidatedRuntimeEvidence || lastExitCode != nil {
                return .review
            }
            return .live
        }
    }
}
