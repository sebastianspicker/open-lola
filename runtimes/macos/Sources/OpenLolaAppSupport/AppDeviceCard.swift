// Shows one device as a choice in a list; the full identifier is in the tooltip and the accessibility hint.
import SwiftUI

struct AppDeviceRow: View {
    let title: String
    let note: String
    let identifier: String
    let isSelected: Bool
    let onSelect: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: AppSpacing.s) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 14))
                    .foregroundStyle(isSelected ? AppDesignSystem.interactionAccent : .secondary)
                Text(title).fontWeight(isSelected ? .semibold : .regular)
                Spacer(minLength: AppSpacing.s)
                Text(note).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .font(.appBody)
            .padding(.horizontal, AppSpacing.xs)
            .frame(height: 32)
            .background(
                AppDesignSystem.interactionAccent.opacity(isHovered ? 0.06 : 0),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.leading, -AppSpacing.xs)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityHint(AppDeviceIdentifierDisplayPolicy.accessibilityHint(identifier: identifier))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(AppDeviceIdentifierDisplayPolicy.fullValueHelp(identifier: identifier))
    }
}

enum AppDeviceIdentifierDisplayPolicy {
    static func fullValueHelp(identifier: String) -> String {
        "Full device identifier: \(identifier)"
    }

    static func accessibilityHint(identifier: String) -> String {
        "Full device identifier: \(identifier)"
    }
}
