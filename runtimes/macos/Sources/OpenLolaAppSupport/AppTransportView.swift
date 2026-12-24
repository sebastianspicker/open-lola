// The bar below every page: the session's state in words, then arm, start and stop.
import OpenLolaCore
import SwiftUI

/// The single persistent operator transport for the main window.
struct AppTransportView: View {
    @Binding var operatorSurface: NativeAppShellOperatorPrototypeState
    let executionController: AppExecutionController
    let plan: AppOperatorPrototypePlan
    let sessionState: AppSessionState
    let light: AppStageLight
    /// Asks the one stop question of the app, if the run needs it.
    let requestStop: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppSpacing.l) {
                sessionIdentity
                Spacer(minLength: AppSpacing.m)
                controls
            }
            VStack(alignment: .leading, spacing: AppSpacing.s) {
                sessionIdentity
                HStack {
                    Spacer(minLength: 0)
                    controls
                }
            }
        }
        .padding(.horizontal, AppSpacing.xl)
        .padding(.vertical, AppSpacing.m)
        .frame(maxWidth: .infinity)
        .background(AppDesignSystem.appBackground)
        .overlay(alignment: .top) { Divider() }
        .accessibilityElement(children: .contain)
    }

    private var controls: some View {
        HStack(spacing: AppSpacing.m) {
            moreActionsMenu
            armButton
            runControl
        }
        .fixedSize()
    }

    private var sessionIdentity: some View {
        HStack(spacing: AppSpacing.s) {
            Image(systemName: sessionState.systemImage)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(isLit ? AppDesignSystem.onSignal : sessionState.color)
                .frame(width: 32, height: 32)
                .background(
                    isLit ? AppDesignSystem.signalAccent : sessionState.color.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: AppDesignSystem.panelCornerRadius, style: .continuous)
                )
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: AppSpacing.xs) {
                    Text(sessionState.rawValue).font(.appSectionTitle)
                    Text(evidenceStatusTitle).foregroundStyle(evidenceStatusTone)
                }
                .lineLimit(1)
                Text(statusLine)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.appBody)
        }
        .frame(minWidth: 260, idealWidth: 420, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(sessionState.rawValue). \(evidenceStatusTitle). \(routeSummary). \(statusLine)"
        )
        .help("\(routeSummary)\n\(statusLine)")
    }

    /// Yellow only while a run may start or is live, as on the stage.
    private var isLit: Bool {
        light != .dark
    }
}

private struct AppDocumentationRenderingKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var appDocumentationRendering: Bool {
        get { self[AppDocumentationRenderingKey.self] }
        set { self[AppDocumentationRenderingKey.self] = newValue }
    }
}
