// Renders settings number fields and field errors, keeping the typed text in the draft until it is a usable number.
import SwiftUI

struct AppSettingsNumberField: View {
    let title: String
    let keyPath: ReferenceWritableKeyPath<AppSettingsDraft, Int>
    @Environment(AppSettingsDraft.self) private var draft

    init(_ title: String, _ keyPath: ReferenceWritableKeyPath<AppSettingsDraft, Int>) {
        self.title = title
        self.keyPath = keyPath
    }

    var body: some View {
        TextField(title, text: Binding(
            get: { draft.numberText(keyPath) },
            set: { draft.typeNumber($0, keyPath) }
        ))
        .accessibilityHint(draft.errorMessage(for: keyPath) ?? "")
        .appSettingsError(keyPath)
    }
}

/// Shows the draft's error for one field below it, with an icon and text rather than colour alone.
struct AppSettingsErrorModifier: ViewModifier {
    let keyPath: PartialKeyPath<AppSettingsDraft>
    @Environment(AppSettingsDraft.self) private var draft

    func body(content: Content) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.xxs) {
            content
            if let message = draft.errorMessage(for: keyPath) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(AppDesignSystem.stateWarning)
            }
        }
    }
}

extension View {
    func appSettingsError(_ keyPath: PartialKeyPath<AppSettingsDraft>) -> some View {
        modifier(AppSettingsErrorModifier(keyPath: keyPath))
    }
}
