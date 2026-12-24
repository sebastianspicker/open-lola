// Supplies settings-screen helpers, keeping tab policy and UI layout focused on their own responsibilities.
import OpenLolaCore
import SwiftUI

enum AppShellSettingsTabID: String, CaseIterable, Equatable {
    case execution
    case peers
    case audio
    case video
    case preview
    case windowsLoLa
    case externalConnector
    case externalConnectorNotice
    case snapshot
}

enum AppSettingsCommitFeedback: Equatable {
    case saved
    case discarded
    case conflict(String)
    case invalid

    init(_ result: AppSettingsDraftCommitResult) {
        switch result {
        case .saved:
            self = .saved
        case .conflict(let message):
            self = .conflict(message)
        case .invalid:
            self = .invalid
        }
    }

    var title: String {
        switch self {
        case .saved:
            return "Saved"
        case .discarded:
            return "Discarded"
        case .conflict(let message):
            return message
        case .invalid:
            return "Not saved. Correct the fields listed here."
        }
    }

    var systemImage: String {
        switch self {
        case .saved:
            return "checkmark.circle.fill"
        case .discarded:
            return "arrow.uturn.backward.circle"
        case .conflict, .invalid:
            return "exclamationmark.triangle.fill"
        }
    }

    var color: Color {
        switch self {
        case .saved:
            return AppDesignSystem.stateLive
        case .discarded:
            return AppDesignSystem.stateReady
        case .conflict, .invalid:
            return AppDesignSystem.stateWarning
        }
    }
}

enum AppShellSettingsTabVisibility {
    static func visibleTabs(
        sessionMode: NativeAppShellSessionMode,
        controlMode: NativeAppShellControlMode
    ) -> [AppShellSettingsTabID] {
        guard sessionMode.supportsAppExecution else {
            return [.execution, .externalConnectorNotice]
        }
        switch (sessionMode, controlMode) {
        case (.directMacPeer, .normal):
            return [.execution, .preview, .snapshot]
        case (.directMacPeer, .advanced):
            return [.execution, .peers, .audio, .video, .preview, .snapshot]
        case (.windowsLoLa, .normal):
            return [.execution, .preview, .snapshot]
        case (.windowsLoLa, .advanced):
            return [.execution, .windowsLoLa, .preview, .snapshot]
        case (.jackTrip, _), (.ultraGrid, _):
            return [.execution, .externalConnector, .preview, .snapshot]
        }
    }
}
