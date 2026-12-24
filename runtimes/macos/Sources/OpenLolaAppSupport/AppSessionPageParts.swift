// Parts of the Check, Run and Review pages, built from actual app state.
import OpenLolaCore
import SwiftUI

/// Main column and side column; below each other when the window is narrow or the evidence panel is open.
struct AppSessionColumns<Main: View, Aside: View>: View {
    @ViewBuilder let main: Main
    @ViewBuilder let aside: Aside

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 48) {
                main.frame(maxWidth: .infinity, alignment: .topLeading)
                aside.frame(width: 340, alignment: .topLeading)
            }
            .frame(minWidth: 860, idealWidth: 860, maxWidth: .infinity)
            VStack(alignment: .leading, spacing: AppSpacing.xl) {
                main
                aside
            }
        }
    }
}

/// What has to be true before the run can start, each with its own answer.
struct AppStartChecks: View {
    let surface: NativeAppShellOperatorPrototypeState
    let plan: AppOperatorPrototypePlan
    let armed: Bool
    let navigate: (NativeAppShellSurfaceSectionID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.m) {
            Text("Before you start")
                .font(.appSectionTitle)
                .accessibilityAddTraits(.isHeader)
            check("Devices are chosen", done: AppRequiredDevicePolicy.devicesSelected(for: surface))
            check("Settings fit together", done: plan.isConfigured)
            check("The run is armed", done: armed)
            Text("Both ends agree on the formats when the run starts. Settings alone say nothing about the delay.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Use a trusted network. Audio and video between the ends are neither encrypted nor authenticated.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: AppSpacing.s) {
                Button("Change settings") { navigate(.devices) }
                Button("Channel routing") { navigate(.routing) }
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func check(_ label: String, done: Bool) -> some View {
        HStack(spacing: AppSpacing.xs) {
            Image(systemName: done ? "checkmark" : "circle.dotted")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(done ? AppDesignSystem.interactionAccent : .secondary)
                .frame(width: 16)
            Text(label).foregroundStyle(done ? .primary : .secondary)
            Spacer(minLength: 0)
            Text(done ? "Yes" : "Not yet").foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

struct AppPreviewStatusView: View {
    let previewState: AppPreviewReceiverState
    let navigate: (NativeAppShellSurfaceSectionID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            Text("Camera on this Mac")
                .font(.appSectionTitle)
                .accessibilityAddTraits(.isHeader)
            ZStack {
                Rectangle().fill(AppDesignSystem.stageBackground)
                if previewState.videoPreviewController.phase == .active {
                    AppVideoPreviewLayerView(controller: previewState.videoPreviewController)
                } else {
                    VStack(spacing: AppSpacing.xs) {
                        Image(systemName: "video.slash").font(.system(size: 20))
                        Text(previewState.verifiedReceiverStatus)
                            .multilineTextAlignment(.center)
                    }
                    .foregroundStyle(AppDesignSystem.onStageSecondary)
                    .padding(AppSpacing.l)
                }
            }
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: AppDesignSystem.panelCornerRadius, style: .continuous))
            Text("This is your own camera, not the picture the other end sends.")
                .font(.appSmall)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Preview settings") { navigate(.streams) }
                .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
