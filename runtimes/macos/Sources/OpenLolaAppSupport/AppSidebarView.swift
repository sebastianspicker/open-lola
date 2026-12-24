// The window's side column: the four session steps, the tools, options and the evidence panel switch.
import OpenLolaCore
import SwiftUI

enum AppNavigationPolicy {
    static func automaticPhase(after execution: AppExecutionPhase) -> AppSessionPhase? {
        switch execution {
        case .supervisorRunning, .dryRunRunning: .live
        case .runFinished, .runFailed, .failedToStart: .review
        default: nil
        }
    }

    /// A step is done when what it is for has happened, not when a later one is open.
    static func completedSteps(
        isConfigured: Bool, light: AppStageLight, runCompleted: Bool, isValidated: Bool
    ) -> Set<AppSessionPhase> {
        var steps: Set<AppSessionPhase> = []
        if isConfigured { steps.insert(.setup) }
        if light != .dark || runCompleted { steps.insert(.ready) }
        if runCompleted { steps.insert(.live) }
        if isValidated { steps.insert(.review) }
        return steps
    }

    static func phase(
        section: NativeAppShellSurfaceSectionID,
        requested: AppSessionPhase?,
        current: AppSessionPhase
    ) -> AppSessionPhase {
        switch section {
        case .devices, .routing, .settings: .setup
        case .streams: .live
        case .validation, .diagnostics, .packetMonitor: .review
        case .session, .overview: requested ?? current
        }
    }
}

extension AppSessionPhase {
    var navigationTitle: String {
        switch self {
        case .setup: "Configure"
        case .ready: "Check"
        case .live: "Run"
        case .review: "Review"
        }
    }
}

struct AppSidebarView: View {
    let sections: [NativeAppShellSurfaceSection]
    let selectedSection: NativeAppShellSurfaceSectionID
    let selectedPhase: AppSessionPhase
    let completedSteps: Set<AppSessionPhase>
    let selectPhase: (AppSessionPhase) -> Void
    let selectSection: (NativeAppShellSurfaceSectionID) -> Void
    @Binding var isInspectorPresented: Bool
    let inputsLocked: Bool
    let refreshReport: () -> Void
    let refreshInventory: () -> Void
    @AppStorage(AppStorageKeys.appearance) private var appearance = AppAppearanceChoice.system

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AppBrandSignature()
                .padding(.horizontal, AppSpacing.xs)
                .padding(.top, AppSpacing.m)
                .padding(.bottom, AppSpacing.l)
            group("Session") {
                ForEach(AppSessionPhase.allCases) { phase in phaseRow(phase) }
            }
            group("Tools") {
                ForEach(sections.filter { !$0.id.isSessionStep }, id: \.id) { section in toolRow(section.id) }
            }
            .padding(.top, AppSpacing.l)
            Spacer(minLength: AppSpacing.m)
            evidenceSwitch
            optionsMenu
            Text("Source alpha. Independent open-source project.")
                .font(.appSmall)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, AppSpacing.xs)
                .padding(.top, AppSpacing.s)
        }
        .padding(.horizontal, AppSpacing.s)
        .padding(.bottom, AppSpacing.m)
        .frame(width: AppWindowSize.sidebarWidth, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(AppDesignSystem.sidebarBackground)
        .overlay(alignment: .trailing) {
            Rectangle().fill(AppDesignSystem.panelBorder).frame(width: 1).ignoresSafeArea()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Open LoLa navigation")
    }

    private func group(_ title: String, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.appSmall.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, AppSpacing.xs)
                .padding(.bottom, AppSpacing.xxs)
                .accessibilityAddTraits(.isHeader)
            rows()
        }
    }

    private func phaseRow(_ phase: AppSessionPhase) -> some View {
        let isSelected = selectedSection.isSessionStep && phase == selectedPhase
        let isDone = completedSteps.contains(phase)
        return Button { selectPhase(phase) } label: {
            AppSidebarRow(title: phase.navigationTitle, isSelected: isSelected) {
                AppNoteheadBullet(filled: isDone)
            }
        }
        .buttonStyle(.plain)
        .keyboardShortcut(KeyEquivalent(Character("\(phase.stepNumber)")), modifiers: .command)
        .accessibilityLabel("Step \(phase.stepNumber): \(phase.navigationTitle)")
        .accessibilityValue(isDone ? "Done" : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help("Open \(phase.navigationTitle). This does not start or allow a run.")
    }

    private func toolRow(_ section: NativeAppShellSurfaceSectionID) -> some View {
        let isSelected = section == selectedSection
        return Button { selectSection(section) } label: {
            AppSidebarRow(title: AppSignalDeskSectionCopy.title(for: section), isSelected: isSelected) {
                Image(systemName: section.toolSymbol).font(.system(size: 12, weight: .medium))
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(AppSignalDeskSectionCopy.detail(for: section))
    }

    private var evidenceSwitch: some View {
        Button { isInspectorPresented.toggle() } label: {
            AppSidebarRow(title: "Evidence", isSelected: false) {
                Image(systemName: isInspectorPresented ? "sidebar.trailing" : "sidebar.right")
                    .font(.system(size: 12, weight: .medium))
            }
        }
        .buttonStyle(.plain)
        .keyboardShortcut("i", modifiers: [.command, .option])
        .accessibilityValue(isInspectorPresented ? "Shown" : "Hidden")
        .help("Show or hide what is measured and what is not")
    }

    private var optionsMenu: some View {
        Menu {
            Button("Refresh devices", action: refreshInventory)
                .disabled(inputsLocked)
            Button("Refresh source checks", action: refreshReport)
            Divider()
            Picker("Appearance", selection: $appearance) {
                ForEach(AppAppearanceChoice.allCases) { choice in
                    Text(choice.rawValue.capitalized).tag(choice)
                }
            }
            SettingsLink { Text("Settings…") }
        } label: {
            AppSidebarRow(title: "Options", isSelected: false) {
                Image(systemName: "gearshape").font(.system(size: 12, weight: .medium))
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("Options")
    }
}

private struct AppSidebarRow<Icon: View>: View {
    let title: String
    let isSelected: Bool
    @ViewBuilder let icon: Icon
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: AppSpacing.xs) {
            icon.frame(width: 18)
            Text(title).font(.system(size: 13, weight: isSelected ? .semibold : .regular))
            Spacer(minLength: 0)
        }
        .foregroundStyle(isSelected ? AppDesignSystem.appBackground : AppDesignSystem.interactionAccent)
        .padding(.horizontal, AppSpacing.xs)
        .frame(height: 30)
        .background(
            AppDesignSystem.interactionAccent.opacity(isSelected ? 1 : isHovered ? 0.07 : 0),
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }
}

extension NativeAppShellSurfaceSectionID {
    /// The four steps live in two sections; every other section is a tool.
    var isSessionStep: Bool {
        self == .session || self == .devices
    }

    fileprivate var toolSymbol: String {
        switch self {
        case .routing: "point.topleft.down.to.point.bottomright.curvepath"
        case .streams: "waveform"
        case .packetMonitor: "tablecells"
        case .validation: "checkmark.seal"
        case .diagnostics: "stethoscope"
        case .overview, .session, .devices, .settings: "square"
        }
    }
}

enum AppAppearanceChoice: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

struct AppAppearanceModifier: ViewModifier {
    @AppStorage(AppStorageKeys.appearance) private var appearance = AppAppearanceChoice.system
    func body(content: Content) -> some View {
        content.preferredColorScheme(appearance.colorScheme)
    }
}
