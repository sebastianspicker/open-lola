// Supplies design-system helpers, keeping shared styling rules out of individual operator views.
import SwiftUI

enum AppConstants {
    static let packetMonitorCapacity = 100
}

// MARK: - Spacing scale

enum AppSpacing {
static let xxs: CGFloat = 4
// swiftlint:disable:next identifier_name
static let xs: CGFloat = 8
// swiftlint:disable:next identifier_name
static let s: CGFloat = 12
// swiftlint:disable:next identifier_name
static let m: CGFloat = 16
// swiftlint:disable:next identifier_name
static let l: CGFloat = 24
// swiftlint:disable:next identifier_name
static let xl: CGFloat = 32
}

// MARK: - Typography helpers

extension Font {
    /// Wide face for the few things read from across the room: page titles, peer names, time and results.
    static func appDisplay(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight).width(.expanded)
    }

    static let appPageTitle = appDisplay(24)
    static let appSectionTitle = Font.system(size: 13, weight: .semibold)
    static let appBody = Font.system(size: 13)
    /// Smallest text in the app.
    static let appSmall = Font.system(size: 11.5)
    /// Commands, paths and addresses only.
    static let appMono = Font.system(size: 12, design: .monospaced)
}

// MARK: - Window minimum sizes

enum AppWindowSize {
    static let operatorMinWidth: CGFloat = 1024
    static let operatorMinHeight: CGFloat = 720
    static let settingsMinWidth: CGFloat = 540
    static let settingsMaxWidth: CGFloat = 800
    static let settingsWidth: CGFloat = 680
    static let inspectorWidth: CGFloat = 320
    static let sidebarWidth: CGFloat = 208
    /// The column of section titles that every page shares.
    static let titleColumnWidth: CGFloat = 168
    static let readableWidth: CGFloat = 1240
}

// MARK: - Session state machine

/// Ordered states for the P2P session lifecycle.
enum AppSessionState: String, CaseIterable {
    case unconfigured = "Setup needed"
    case ready = "Ready to arm"
    case armed = "Armed"
    case connecting = "Handoff marked"
    case supervisorRunning = "Running"
    case dryRunRunning = "Dry run"
    case validating = "Validating"
    case awaitingEvidence = "Finished"
    case validated = "Validated"
    case receiverWarning = "Preview problem"
    case error = "Failed"

    /// What the window says: once a run is armed, that counts more than how the last one ended.
    func shown(light: AppStageLight) -> Self {
        light == .armed && self != .receiverWarning ? .armed : self
    }

    var color: Color {
        switch self {
        case .unconfigured: AppDesignSystem.stateUnconfigured
        case .ready: AppDesignSystem.stateReady
        case .armed: AppDesignSystem.stateArmed
        case .connecting: AppDesignSystem.stateConnecting
        case .supervisorRunning: AppDesignSystem.stateConnecting
        case .dryRunRunning: AppDesignSystem.stateArmed
        case .validating: AppDesignSystem.stateConnecting
        case .awaitingEvidence: AppDesignSystem.stateReady
        case .validated: AppDesignSystem.stateLive
        case .receiverWarning: AppDesignSystem.stateWarning
        case .error: AppDesignSystem.stateError
        }
    }

    var systemImage: String {
        switch self {
        case .unconfigured: "circle.dotted"
        case .ready: "checkmark"
        case .armed: "bolt.fill"
        case .connecting: "ellipsis"
        case .supervisorRunning: "play.fill"
        case .dryRunRunning: "doc.text.magnifyingglass"
        case .validating: "checkmark.seal"
        case .awaitingEvidence: "flag.checkered"
        case .validated: "checkmark.seal.fill"
        case .receiverWarning: "exclamationmark.triangle.fill"
        case .error: "exclamationmark.triangle.fill"
        }
    }
}
