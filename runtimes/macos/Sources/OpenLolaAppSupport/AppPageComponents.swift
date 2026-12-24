// Shared building blocks of every page: header, titled sections, value rows, disclosures and the start button.
import SwiftUI

struct AppPageHeader<Trailing: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let trailing: Trailing

    init(title: String, detail: String, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title
        self.detail = detail
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: AppSpacing.l) {
            VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                Text(title)
                    .font(.appPageTitle)
                    .accessibilityAddTraits(.isHeader)
                Text(detail)
                    .font(.appBody)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: AppSpacing.s)
            trailing
        }
        .padding(.bottom, AppSpacing.m)
    }
}

/// A titled part of a page. The titles of all parts share one column, so the contents line up below each other;
/// a part inside another part puts its title on top instead.
struct DesignPanel<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @Environment(\.appIsInsideSection) private var isInsideSection

    var body: some View {
        Group {
            if isInsideSection {
                stacked
            } else {
                AppTitledSectionLayout {
                    titleText
                    contentStack
                }
                .padding(.vertical, AppSpacing.m)
                .overlay(alignment: .top) { Divider() }
            }
        }
        .font(.appBody)
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            titleText
            contentStack
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var titleText: some View {
        Text(title)
            .font(.appSectionTitle)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private var contentStack: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) { content }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .environment(\.appIsInsideSection, true)
    }
}

/// Title and contents side by side where there is room, else below each other. Both arrangements keep the same
/// views, so a field does not lose its draft or focus when the window changes.
private struct AppTitledSectionLayout: Layout {
    private static let sideBySideWidth: CGFloat = 600
    private static let titleColumn = AppWindowSize.titleColumnWidth + AppSpacing.l

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = frames(width: proposal.width ?? Self.sideBySideWidth, subviews: subviews)
        return CGSize(width: max(proposal.width ?? 0, frames.maxX), height: frames.maxY)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = frames(width: bounds.width, subviews: subviews)
        for (subview, frame) in zip(subviews, [frames.title, frames.content]) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(width: frame.width, height: nil)
            )
        }
    }

    private func frames(width: CGFloat, subviews: Subviews) -> Frames {
        let sideBySide = width >= Self.sideBySideWidth
        let titleWidth = sideBySide ? AppWindowSize.titleColumnWidth : width
        let contentWidth = sideBySide ? width - Self.titleColumn : width
        let title = subviews[0].dimensions(in: ProposedViewSize(width: titleWidth, height: nil))
        let content = subviews[1].dimensions(in: ProposedViewSize(width: contentWidth, height: nil))
        guard sideBySide else {
            return Frames(
                title: CGRect(x: 0, y: 0, width: width, height: title.height),
                content: CGRect(x: 0, y: title.height + AppSpacing.s, width: content.width, height: content.height)
            )
        }
        let baseline = max(title[.firstTextBaseline], content[.firstTextBaseline])
        return Frames(
            title: CGRect(x: 0, y: baseline - title[.firstTextBaseline], width: titleWidth, height: title.height),
            content: CGRect(
                x: Self.titleColumn, y: baseline - content[.firstTextBaseline], width: content.width, height: content.height
            )
        )
    }

    private struct Frames {
        let title: CGRect
        let content: CGRect
        var maxX: CGFloat { max(title.maxX, content.maxX) }
        var maxY: CGFloat { max(title.maxY, content.maxY) }
    }
}

private struct AppIsInsideSectionKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var appIsInsideSection: Bool {
        get { self[AppIsInsideSectionKey.self] }
        set { self[AppIsInsideSectionKey.self] = newValue }
    }
}

/// Group boxes are plain titled groups here: no box inside a section.
struct AppConsoleGroupBoxStyle: GroupBoxStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            configuration.label.font(.appSectionTitle)
            configuration.content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    func appConsoleGroupBoxStyle() -> some View {
        groupBoxStyle(AppConsoleGroupBoxStyle())
    }

    /// The styles every page of the main window uses.
    func appPageStyles() -> some View {
        appConsoleGroupBoxStyle()
            .disclosureGroupStyle(AppDisclosureStyle())
            .labeledContentStyle(AppValueRowStyle())
            .toggleStyle(AppCheckboxStyle())
            .textFieldStyle(.roundedBorder)
            .font(.appBody)
    }
}

/// Label and value side by side, all values on one line down the page.
struct AppValueRowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppSpacing.m) {
            configuration.label
                .foregroundStyle(.secondary)
                .frame(width: 148, alignment: .leading)
            configuration.content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.appBody)
    }
}

/// The whole row opens and closes the group.
struct AppDisclosureStyle: DisclosureGroupStyle {
    @Environment(\.appIsInsideSection) private var isInsideSection

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                configuration.isExpanded.toggle()
            } label: {
                HStack(spacing: AppSpacing.xs) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                        .foregroundStyle(.secondary)
                        .frame(width: 10)
                        .accessibilityHidden(true)
                    configuration.label.font(.appSectionTitle)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, isInsideSection ? AppSpacing.xxs : AppSpacing.s)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(configuration.isExpanded ? "Expanded" : "Collapsed")
            if configuration.isExpanded {
                configuration.content
                    .padding(.leading, 18)
                    .padding(.bottom, AppSpacing.m)
                    .environment(\.appIsInsideSection, true)
            }
        }
        .overlay(alignment: .top) {
            if !isInsideSection { Divider() }
        }
    }
}

/// A titled list of values with hairlines, for reading rather than editing.
struct AppValueList: View {
    let title: String
    let rows: [AppSessionSummaryRow]

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            Text(title)
                .font(.appSectionTitle)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(rows) { row in
                    Divider()
                    LabeledContent(row.label) {
                        Text(row.value)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 9)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

/// Box first, label beside it, whatever style the surrounding rows have.
struct AppCheckboxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: AppSpacing.xs) {
                Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square")
                    .font(.system(size: 15))
                    .foregroundStyle(configuration.isOn ? AppDesignSystem.interactionAccent : .secondary)
                configuration.label
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

/// The arming switch: ink with a yellow knob when on, as the note on the stage.
struct AppArmSwitchStyle: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: AppSpacing.xs) {
                configuration.label
                Capsule()
                    .fill(AppDesignSystem.interactionAccent.opacity(configuration.isOn ? 1 : 0.22))
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle()
                            .fill(configuration.isOn ? AppDesignSystem.signalAccent : AppDesignSystem.appBackground)
                            .padding(3)
                    }
                    .overlay { if configuration.isOn { Capsule().stroke(AppDesignSystem.onSignal, lineWidth: 1) } }
                    .frame(width: 44, height: 24)
            }
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

/// The one yellow button: it starts the run.
struct AppGoButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(isEnabled ? AppDesignSystem.onSignal : .secondary)
            .frame(minWidth: 132, minHeight: 38)
            .background(
                isEnabled ? AppDesignSystem.signalAccent : AppDesignSystem.interactionAccent.opacity(0.07),
                in: RoundedRectangle(cornerRadius: AppDesignSystem.panelCornerRadius, style: .continuous)
            )
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Rectangle())
    }
}

/// Stops the run; ink on the page, so it never looks like the start button.
struct AppStopButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(AppDesignSystem.appBackground)
            .frame(minWidth: 132, minHeight: 38)
            .background(
                AppDesignSystem.stateError,
                in: RoundedRectangle(cornerRadius: AppDesignSystem.panelCornerRadius, style: .continuous)
            )
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Rectangle())
    }
}
