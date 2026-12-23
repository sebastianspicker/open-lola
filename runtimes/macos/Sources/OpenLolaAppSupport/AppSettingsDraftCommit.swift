// Commits validated draft values, keeping persistence separate from transient form edits.
import OpenLolaCore

extension AppSettingsDraft {
    func load(from settings: AppSettings) {
        loadValues(from: settings)
        typedNumbers = [:]
        saveErrors = []
        sourceFingerprint = AppSettingsDraftFingerprint.make(from: self)
    }

    @discardableResult
    func commit(
        to settings: AppSettings,
        operatorSurface: inout NativeAppShellOperatorPrototypeState,
        executionController: AppExecutionController,
        previewState: AppPreviewReceiverState
    ) -> AppSettingsDraftCommitResult {
        let conflicts = takeOverOutsideChanges(from: settings)
        guard conflicts == 0 else {
            return .conflict(AppSettingsDraftCommitResult.conflictMessage(count: conflicts))
        }
        saveErrors = numberErrors.isEmpty
            ? validationErrors(comparedTo: settings, operatorSurface: operatorSurface)
            : []
        guard allErrors.isEmpty else {
            return .invalid
        }
        typedNumbers = [:]
        let previous = AppSettingsDraft(settings: settings)
        let runtimeConfigurationChanged = changesRuntimeConfiguration(comparedTo: settings)
        apply(to: settings)
        apply(to: &operatorSurface)
        apply(to: &executionController.settings)
        apply(to: previewState, changedSince: previous)
        if runtimeConfigurationChanged {
            executionController.invalidateRuntimeEvidenceAfterConfigurationChange()
        }
        sourceFingerprint = AppSettingsDraft(settings: settings).sourceFingerprint
        return .saved
    }

    /// Takes over what changed outside this window since loading and keeps what was typed here. Returns how many
    /// settings changed differently on both sides; those keep the typed value, which the next Save stores.
    func takeOverOutsideChanges(from settings: AppSettings) -> Int {
        let stored = AppSettingsDraft(settings: settings)
        var conflicts = 0
        for (index, field) in AppSettingsDraftFingerprint.fields.enumerated() {
            let loaded = sourceFingerprint[index]
            let outside = stored.sourceFingerprint[index]
            guard outside != loaded else {
                continue
            }
            if field.text(self) == loaded {
                field.copy(stored, self)
            } else if field.text(self) != outside {
                conflicts += 1
            }
        }
        sourceFingerprint = stored.sourceFingerprint
        return conflicts
    }
}
