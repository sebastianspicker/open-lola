// Composes the settings tab body, keeping its SwiftUI layout separate from binding and draft-persistence helpers.
import OpenLolaCore
import SwiftUI

extension AppShellSettingsView {
    var body: some View {
        let visibleTabs = AppShellSettingsTabVisibility.visibleTabs(
            sessionMode: sessionModeBinding.wrappedValue,
            controlMode: controlModeBinding.wrappedValue
        )

        return VStack(spacing: 0) {
        TabView(selection: selectedSettingsTabBinding) {
            if visibleTabs.contains(.execution) {
                AppExecutionSettingsTab(
                    sessionMode: sessionModeBinding,
                    controlMode: controlModeBinding,
                    executablePath: executableBinding,
                    planPath: appSettingsBinding(\.planPath),
                    supervisorReportPath: appSettingsBinding(\.supervisorReportPath),
                    executionMode: executionModeBinding,
                    lastValidationSummary: executionController.lastValidationSummary
                )
                .disabled(executionSettingsLocked)
                .help(executionSettingsHelp)
                .tag(AppShellSettingsTabID.execution)
            }

            if visibleTabs.contains(.peers) {
                AppPeersSettingsTab(
                    localPeer: appSettingsBinding(\.localPeer),
                    remotePeer: appSettingsBinding(\.remotePeer),
                    localHost: appSettingsBinding(\.localHost),
                    outputPath: appSettingsBinding(\.outputPath)
                )
                .disabled(executionSettingsLocked)
                .help(executionSettingsHelp)
                .tag(AppShellSettingsTabID.peers)
            }

            if visibleTabs.contains(.audio) {
                AppAudioSettingsTab(
                    sampleFormat: appSettingsBinding(\.sampleFormat),
                    audioTransport: audioTransportBinding,
                    avProfile: avProfileBinding,
                    rxBufferProfile: rxBufferProfileBinding
                )
                .disabled(executionSettingsLocked)
                .help(executionSettingsHelp)
                .tag(AppShellSettingsTabID.audio)
            }

            if visibleTabs.contains(.video) {
                AppVideoSettingsTab(
                    videoPixelFormat: appSettingsBinding(\.videoPixelFormat),
                    videoCompression: videoCompressionBinding,
                    preview: previewBinding
                )
                .disabled(executionSettingsLocked)
                .help(executionSettingsHelp)
                .tag(AppShellSettingsTabID.video)
            }

            if visibleTabs.contains(.preview) {
                AppPreviewSettingsTab(
                    audioPreviewEnabled: appSettingsBinding(\.audioPreviewEnabled),
                    videoPreviewEnabled: appSettingsBinding(\.videoPreviewEnabled),
                    showSafeFrame: appSettingsBinding(\.showSafeFrame),
                    videoScale: appSettingsBinding(\.videoScale)
                )
                .tag(AppShellSettingsTabID.preview)
            }

            if visibleTabs.contains(.windowsLoLa) {
                AppWindowsLoLaSettingsTab(
                localHost: appSettingsBinding(\.windowsLoLaLocalHost),
                windowsHost: appSettingsBinding(\.windowsLoLaWindowsHost),
                role: windowsLoLaRoleBinding,
                mediaMode: windowsLoLaMediaModeBinding,
                payloadMode: windowsLoLaPayloadModeBinding,
                outputPath: appSettingsBinding(\.windowsLoLaOutputPath),
                audioDeviceMode: windowsLoLaAudioDeviceModeBinding
                )
                .disabled(executionSettingsLocked)
                .help(executionSettingsHelp)
                .tag(AppShellSettingsTabID.windowsLoLa)
            }

            if visibleTabs.contains(.externalConnector), sessionModeBinding.wrappedValue == .jackTrip {
                AppExternalConnectorSettingsTab(
                    title: "JackTrip",
                    allowsMediaSelection: false,
                    numbers: .jackTrip,
                    localHost: appSettingsBinding(\.jackTripLocalHost),
                    peerHost: appSettingsBinding(\.jackTripPeerHost),
                    role: externalConnectorRoleBinding(\.jackTripRole),
                    mediaMode: externalConnectorMediaBinding(\.jackTripMediaMode, fallback: .audio),
                    outputPath: appSettingsBinding(\.jackTripOutputPath)
                )
                .disabled(executionSettingsLocked)
                .help(executionSettingsHelp)
                .tag(AppShellSettingsTabID.externalConnector)
            }

            if visibleTabs.contains(.externalConnector), sessionModeBinding.wrappedValue == .ultraGrid {
                AppExternalConnectorSettingsTab(
                    title: "UltraGrid",
                    allowsMediaSelection: true,
                    numbers: .ultraGrid,
                    localHost: appSettingsBinding(\.ultraGridLocalHost),
                    peerHost: appSettingsBinding(\.ultraGridPeerHost),
                    role: externalConnectorRoleBinding(\.ultraGridRole),
                    mediaMode: externalConnectorMediaBinding(\.ultraGridMediaMode, fallback: .audioVideo),
                    outputPath: appSettingsBinding(\.ultraGridOutputPath)
                )
                .disabled(executionSettingsLocked)
                .help(executionSettingsHelp)
                .tag(AppShellSettingsTabID.externalConnector)
            }

            if visibleTabs.contains(.externalConnectorNotice) {
                AppExternalConnectorNoticeTab(sessionMode: sessionModeBinding.wrappedValue)
                    .tag(AppShellSettingsTabID.externalConnectorNotice)
            }

            if visibleTabs.contains(.snapshot) {
                AppSnapshotSettingsTab(configuration: configuration)
                    .tag(AppShellSettingsTabID.snapshot)
            }
        }
        .frame(
            minWidth: AppWindowSize.settingsMinWidth,
            idealWidth: AppWindowSize.settingsWidth,
            maxWidth: AppWindowSize.settingsMaxWidth
        )
        .formStyle(.grouped)
        .environment(settingsDraft)
        .overlay(alignment: .top) {
            if executionSettingsLocked {
                Label(executionSettingsHelp, systemImage: "lock.fill")
                    .font(.appSmall.weight(.semibold))
                    .foregroundStyle(AppDesignSystem.stateWarning)
                    .padding(.horizontal, AppSpacing.s)
                    .padding(.vertical, AppSpacing.xs)
                    .background(AppDesignSystem.stateWarningBackground, in: Capsule())
                    .padding(.top, AppSpacing.xs)
                }
        }
            Divider()
            settingsCommitBar(visibleTabs: visibleTabs)
        }
        .scenePadding()
        .background(AppDesignSystem.appBackground)
        .onAppear {
            settingsDraft.load(from: appSettings)
            clampSelectedSettingsTab(visibleTabs)
        }
        .onChange(of: visibleTabs) { _, tabs in clampSelectedSettingsTab(tabs) }
    }
}
