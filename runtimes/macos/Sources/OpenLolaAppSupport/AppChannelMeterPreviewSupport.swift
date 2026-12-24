// Supplies channel-meter preview data, keeping synthetic display values out of live audio metering.
import OpenLolaCore
import SwiftUI

struct AppChannelMeterEmptyStateView: View {
    let content: AppChannelMeterEmptyStateContent

    var body: some View {
        VStack(spacing: AppSpacing.xs) {
            Image(systemName: "waveform")
                .font(.system(size: 18))
                .foregroundStyle(.secondary)
            Text(content.title)
                .font(.appSmall.weight(.semibold))
            Text(content.detail)
                .font(.appSmall)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 120)
        .background(Color.secondary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .stroke(AppDesignSystem.panelBorder, lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(content.accessibilityLabel)
    }
}

struct AppChannelMeterEmptyStateContent: Equatable {
    let title: String
    let detail: String
    let accessibilityLabel: String
}

enum AppChannelMeterEmptyStatePolicy {
    static func content(
        audioPreviewEnabled: Bool,
        audioPreviewPhase: AppPreviewReceiverState.Phase,
        status: String
    ) -> AppChannelMeterEmptyStateContent {
        if !audioPreviewEnabled {
            return disabledBySettingContent()
        }
        switch audioPreviewPhase {
        case .active:
            return activeContent()
        case .starting:
            return startingContent(status: status)
        case .failed:
            return failedContent(status: status)
        case .disabled:
            return disabledPhaseContent()
        case .idle, .degraded:
            return inactiveContent()
        }
    }

    private static func disabledBySettingContent() -> AppChannelMeterEmptyStateContent {
        AppChannelMeterEmptyStateContent(
            title: "Audio levels are off",
            detail: "Turn on Show audio levels to see the input of this Mac.",
            accessibilityLabel: "Audio levels are off. Turn on Show audio levels to see the input of this Mac."
        )
    }

    private static func activeContent() -> AppChannelMeterEmptyStateContent {
        AppChannelMeterEmptyStateContent(
            title: "Local audio meter active",
            detail: "Meters are waiting for local input levels.",
            accessibilityLabel: "Local audio meter active. Meters are waiting for local input levels."
        )
    }

    private static func startingContent(status: String) -> AppChannelMeterEmptyStateContent {
        AppChannelMeterEmptyStateContent(
            title: "Local audio meter starting",
            detail: status.isEmpty ? "Waiting for local metering to start." : status,
            accessibilityLabel: "Local audio meter starting. \(status)"
        )
    }

    private static func failedContent(status: String) -> AppChannelMeterEmptyStateContent {
        AppChannelMeterEmptyStateContent(
            title: "Local audio meter unavailable",
            detail: status.isEmpty
                ? "Resolve the local audio input or microphone permission before using meters."
                : status,
            accessibilityLabel: "Local audio meter unavailable. \(status)"
        )
    }

    private static func disabledPhaseContent() -> AppChannelMeterEmptyStateContent {
        AppChannelMeterEmptyStateContent(
            title: "Audio levels are off",
            detail: "Turn on Show audio levels to see the input of this Mac.",
            accessibilityLabel: "Audio levels are off. Turn on Show audio levels to see the input of this Mac."
        )
    }

    private static func inactiveContent() -> AppChannelMeterEmptyStateContent {
        AppChannelMeterEmptyStateContent(
            title: "No local audio meter active",
            detail: "Meters require active local metering evidence; remote packet evidence is shown separately.",
            accessibilityLabel: "No local audio meter active. Meters require active local metering evidence."
        )
    }
}

enum AppChannelMeterVisibilityPolicy {
    static func showsMeters(
        audioPreviewEnabled: Bool,
        audioPreviewPhase: AppPreviewReceiverState.Phase,
        channelCount: Int
    ) -> Bool {
        audioPreviewEnabled && audioPreviewPhase == .active && channelCount > 0
    }
}
