// Builds settings bindings, keeping draft and persisted-value synchronization out of settings layout code.
import OpenLolaCore
import SwiftUI

extension AppShellSettingsView {
    var selectedSettingsTabBinding: Binding<AppShellSettingsTabID> {
        Binding(
            get: { AppShellSettingsTabID(rawValue: selectedSettingsTabRawValue) ?? .execution },
            set: { selectedSettingsTabRawValue = $0.rawValue }
        )
    }

    @ViewBuilder
    func settingsCommitBar(visibleTabs: [AppShellSettingsTabID]) -> some View {
        ForEach(settingsDraft.allErrors, id: \.label) { error in
            Label("\(error.label): \(error.message)", systemImage: "exclamationmark.triangle.fill")
                .font(.appSmall)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, AppSpacing.m)
        }
        HStack(spacing: AppSpacing.s) {
            if let settingsFeedback {
                Label(settingsFeedback.title, systemImage: settingsFeedback.systemImage)
                    .font(.appSmall.weight(.semibold))
                    .foregroundStyle(settingsFeedback.color)
                    .transition(.opacity)
            } else {
                Text("Unsaved edits stay local until Save.")
                    .font(.appSmall)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            Button("Discard") {
                discardSettingsDraft(visibleTabs: visibleTabs)
            }
            .disabled(executionSettingsLocked)

            Button("Save") {
                saveSettingsDraft(visibleTabs: visibleTabs)
            }
            .keyboardShortcut(.defaultAction)
            .disabled(executionSettingsLocked || !settingsDraft.numberErrors.isEmpty)
        }
        .padding(.horizontal, AppSpacing.m)
        .padding(.vertical, AppSpacing.s)
        .background(AppDesignSystem.panelBackground)
    }

    func saveSettingsDraft(visibleTabs: [AppShellSettingsTabID]) {
        let result = settingsDraft.commit(
            to: appSettings,
            operatorSurface: &operatorSurface,
            executionController: executionController,
            previewState: previewState
        )
        showSettingsFeedback(AppSettingsCommitFeedback(result))
        clampSelectedSettingsTab(visibleTabs)
    }

    func discardSettingsDraft(visibleTabs: [AppShellSettingsTabID]) {
        settingsDraft.load(from: appSettings)
        showSettingsFeedback(.discarded)
        clampSelectedSettingsTab(visibleTabs)
    }

    func showSettingsFeedback(_ feedback: AppSettingsCommitFeedback) {
        withAnimation(.easeOut(duration: 0.16)) {
            settingsFeedback = feedback
        }
        if case .conflict = feedback {
            // Names what the next Save will do, so it stays until then.
            return
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard settingsFeedback == feedback else {
                return
            }
            withAnimation(.easeOut(duration: 0.2)) {
                settingsFeedback = nil
            }
        }
    }

    func clampSelectedSettingsTab(_ visibleTabs: [AppShellSettingsTabID]) {
        guard !visibleTabs.contains(selectedSettingsTabBinding.wrappedValue),
              let firstVisible = visibleTabs.first else {
            return
        }
        selectedSettingsTabBinding.wrappedValue = firstVisible
    }

    var executableBinding: Binding<String> {
        Binding(
            get: { settingsDraft.executablePath },
            set: { settingsDraft.executablePath = $0 }
        )
    }

    var sessionModeBinding: Binding<NativeAppShellSessionMode> {
        Binding(
            get: { NativeAppShellSessionMode(rawValue: settingsDraft.sessionMode) ?? .directMacPeer },
            set: { settingsDraft.sessionMode = $0.rawValue }
        )
    }

    var controlModeBinding: Binding<NativeAppShellControlMode> {
        Binding(
            get: { NativeAppShellControlMode(rawValue: settingsDraft.controlMode) ?? .normal },
            set: { settingsDraft.controlMode = $0.rawValue }
        )
    }

    var executionModeBinding: Binding<DirectPeerTwoPeerRunExecutionMode> {
        Binding(
            get: {
                AppExecutionModeAvailability.normalized(
                    DirectPeerTwoPeerRunExecutionMode(rawValue: settingsDraft.executionMode) ?? .local
                )
            },
            set: { settingsDraft.executionMode = AppExecutionModeAvailability.normalized($0).rawValue }
        )
    }

    var avProfileBinding: Binding<DirectPeerSessionAVProfile> {
        Binding(
            get: { DirectPeerSessionAVProfile(rawValue: settingsDraft.avProfile) ?? .fastest },
            set: {
                settingsDraft.avProfile = $0.rawValue
                let defaultRx = $0.defaultRXBufferProfile
                settingsDraft.rxBufferProfile = defaultRx.rawValue
            }
        )
    }

    var rxBufferProfileBinding: Binding<RxBufferProfile> {
        Binding(
            get: {
                RxBufferProfile(rawValue: settingsDraft.rxBufferProfile)
                ?? avProfileBinding.wrappedValue.defaultRXBufferProfile
            },
            set: { settingsDraft.rxBufferProfile = $0.rawValue }
        )
    }

    var previewBinding: Binding<DirectPeerSessionPreviewMode> {
        Binding(
            get: { DirectPeerSessionPreviewMode(rawValue: settingsDraft.preview) ?? .on },
            set: { settingsDraft.preview = $0.rawValue }
        )
    }

    var windowsLoLaRoleBinding: Binding<ExternalConnectorSessionRole> {
        Binding(
            get: { ExternalConnectorSessionRole(rawValue: settingsDraft.windowsLoLaRole) ?? .txRx },
            set: { settingsDraft.windowsLoLaRole = $0.rawValue }
        )
    }

    var windowsLoLaMediaModeBinding: Binding<ExternalConnectorMediaMode> {
        Binding(
            get: { ExternalConnectorMediaMode(rawValue: settingsDraft.windowsLoLaMediaMode) ?? .audioVideo },
            set: { settingsDraft.windowsLoLaMediaMode = $0.rawValue }
        )
    }

    var windowsLoLaPayloadModeBinding: Binding<LoLaVideoPayloadKind> {
        Binding(
            get: { LoLaVideoPayloadKind(rawValue: settingsDraft.windowsLoLaPayloadMode) ?? .generated },
            set: { settingsDraft.windowsLoLaPayloadMode = $0.rawValue }
        )
    }

    var windowsLoLaAudioDeviceModeBinding: Binding<LoLaAudioDeviceMode> {
        Binding(
            get: { LoLaAudioDeviceMode(rawValue: settingsDraft.windowsLoLaAudioDeviceMode) ?? .generated },
            set: { settingsDraft.windowsLoLaAudioDeviceMode = $0.rawValue }
        )
    }

    func externalConnectorRoleBinding(
        _ keyPath: ReferenceWritableKeyPath<AppSettingsDraft, String>
    ) -> Binding<ExternalConnectorSessionRole> {
        Binding(
            get: { ExternalConnectorSessionRole(rawValue: settingsDraft[keyPath: keyPath]) ?? .txRx },
            set: { settingsDraft[keyPath: keyPath] = $0.rawValue }
        )
    }

    func externalConnectorMediaBinding(
        _ keyPath: ReferenceWritableKeyPath<AppSettingsDraft, String>,
        fallback: ExternalConnectorMediaMode
    ) -> Binding<ExternalConnectorMediaMode> {
        Binding(
            get: { ExternalConnectorMediaMode(rawValue: settingsDraft[keyPath: keyPath]) ?? fallback },
            set: { settingsDraft[keyPath: keyPath] = $0.rawValue }
        )
    }

    var videoCompressionBinding: Binding<DirectPeerSessionVideoCompression> {
        Binding(
            get: { AppVideoCompressionChoices.resolved(rawValue: settingsDraft.videoCompression) },
            set: { settingsDraft.videoCompression = $0.rawValue }
        )
    }

    var audioTransportBinding: Binding<DirectPeerSessionAudioTransport> {
        Binding(
            get: { DirectPeerSessionAudioTransport(rawValue: settingsDraft.audioTransport) ?? .openLolaRaw },
            set: { settingsDraft.audioTransport = $0.rawValue }
        )
    }

    func appSettingsBinding<Value>(
        _ keyPath: ReferenceWritableKeyPath<AppSettingsDraft, Value>
    ) -> Binding<Value> {
        Binding(
            get: { settingsDraft[keyPath: keyPath] },
            set: { settingsDraft[keyPath: keyPath] = $0 }
        )
    }
}
