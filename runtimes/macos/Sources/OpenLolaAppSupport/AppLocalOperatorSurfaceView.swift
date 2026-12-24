// The Configure page: mode, devices and the other end, one below the other.
import OpenLolaCore
import SwiftUI

struct AppLocalOperatorSurfaceView: View {
    @Binding var operatorSurface: NativeAppShellOperatorPrototypeState
    let inventoryController: AppLocalOperatorInventoryController
    let appSettings: AppSettings
    let inputsLocked: Bool
    let onOpenDiagnostics: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AppPageHeader(title: "Configure the session", detail: AppSetupProgress.summary(for: operatorSurface)) {
                HStack(spacing: AppSpacing.s) {
                    if inventoryController.isRefreshingInventory {
                        ProgressView().controlSize(.small)
                    }
                    Button("Refresh devices", action: refreshInventory)
                        .disabled(inventoryController.isRefreshingInventory || inputsLocked)
                        .help(inputsLocked ? AppRuntimeInputLock.lockedHelp : "Look for devices again")
                }
            }
            deviceProblems
            AppWorkflowModeSelectorView(
                operatorSurface: $operatorSurface,
                appSettings: appSettings,
                inputsLocked: inputsLocked
            )
            deviceSections
            peerConnection
            localInventory
            if operatorSurface.controlMode == .advanced {
                DisclosureGroup("Command metadata") {
                    AppCommandIntentView(operatorSurface: $operatorSurface, inputsLocked: inputsLocked)
                }
            }
        }
        .alert(
            "Devices could not be read completely",
            isPresented: Binding(
                get: { inventoryController.lastRefreshWarning != nil },
                set: { isPresented in
                    if !isPresented {
                        inventoryController.lastRefreshWarning = nil
                    }
                }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(inventoryController.lastRefreshWarning ?? "")
        }
    }

    @ViewBuilder
    private var deviceProblems: some View {
        let errors = operatorSurface.inventory.inventoryErrors
        let recovery = AppDeviceSetupRecoveryPolicy.summary(for: operatorSurface)
        if !errors.isEmpty || recovery != nil {
            VStack(alignment: .leading, spacing: AppSpacing.s) {
                if !errors.isEmpty {
                    AppWarningBanner(title: "Some devices could not be read", messages: errors)
                }
                if let recovery {
                    AppDeviceSetupRecoveryPanel(
                        summary: recovery,
                        refreshDisabled: inventoryController.isRefreshingInventory || inputsLocked,
                        refreshHelp: inputsLocked ? AppRuntimeInputLock.lockedHelp : "Look for devices again",
                        onRefreshInventory: refreshInventory,
                        onOpenDiagnostics: onOpenDiagnostics
                    )
                }
            }
            .padding(.bottom, AppSpacing.m)
        }
    }

    @ViewBuilder
    private var deviceSections: some View {
        let requirements = AppRequiredDevicePolicy.requirements(for: operatorSurface)
        Group {
            if requirements.audioInput {
                DesignPanel(title: "Audio input") {
                    AppAudioDeviceSelectionSection(
                        emptyMessage: "No audio input found.",
                        devices: operatorSurface.inventory.audioDevices.filter(\.supportsInput),
                        selectedUID: operatorSurface.inventory.selection.audioInputUID,
                        channels: { "\($0.inputChannelCount) in" }
                    ) { uid in
                        operatorSurface.inventory.selection.audioInputUID = uid
                        AppShellStoredDefaults.storeLocalChoice(\.audioInputUID, uid)
                    }
                }
            }
            if requirements.audioOutput {
                DesignPanel(title: "Audio output") {
                    AppAudioDeviceSelectionSection(
                        emptyMessage: "No audio output found.",
                        devices: operatorSurface.inventory.audioDevices.filter(\.supportsOutput),
                        selectedUID: operatorSurface.inventory.selection.audioOutputUID,
                        channels: { "\($0.outputChannelCount) out" }
                    ) { uid in
                        operatorSurface.inventory.selection.audioOutputUID = uid
                        AppShellStoredDefaults.storeLocalChoice(\.audioOutputUID, uid)
                    }
                }
            }
            if requirements.videoInput {
                DesignPanel(title: "Camera") {
                    AppVideoDeviceSelectionSection(
                        devices: operatorSurface.inventory.videoDevices,
                        selectedID: operatorSurface.inventory.selection.videoDeviceID
                    ) { uniqueID in
                        operatorSurface.inventory.selection.videoDeviceID = uniqueID
                        AppShellStoredDefaults.storeLocalChoice(\.videoDeviceID, uniqueID)
                    }
                }
            }
            if !requirements.audioInput && !requirements.audioOutput && !requirements.videoInput {
                DesignPanel(title: "Devices") {
                    Text("This mode makes its own test media or only receives, so it needs no device of this Mac.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .disabled(inputsLocked)
        .help(inputsLocked ? AppRuntimeInputLock.lockedHelp : "")
    }

    private var localInventory: some View {
        DisclosureGroup("All devices of this Mac") {
            MetricsGrid {
                    LabeledContent("Read at", value: operatorSurface.inventory.capturedAt)
                    AppReadableMetric(label: "Host", value: operatorSurface.inventory.hostName)
                    LabeledContent("Audio devices", value: "\(operatorSurface.inventory.audioDevices.count)")
                    LabeledContent("Video devices", value: "\(operatorSurface.inventory.videoDevices.count)")
                    LabeledContent(
                        "Camera permission",
                        value: AppSessionRunLabels.cameraPermissionLabel(operatorSurface.inventory.videoPermissionStatus)
                    )
            }
        }
    }

    @ViewBuilder
    private var peerConnection: some View {
        if operatorSurface.sessionMode == .directMacPeer {
            if operatorSurface.controlMode == .advanced {
                AppOperatorArtifactsView(
                    operatorSurface: $operatorSurface,
                    appSettings: appSettings,
                    inputsLocked: inputsLocked
                )
                AppPeerNetworkFieldsView(operatorSurface: $operatorSurface, appSettings: appSettings)
                    .disabled(inputsLocked)
                    .help(inputsLocked ? AppRuntimeInputLock.lockedHelp : "")
            } else {
                AppNormalMacToMacConnectionFieldsView(
                    operatorSurface: $operatorSurface,
                    appSettings: appSettings
                )
                .disabled(inputsLocked)
                .help(inputsLocked ? AppRuntimeInputLock.lockedHelp : "")
            }
            AppTwoMacCommandsView(
                operatorSurface: $operatorSurface,
                appSettings: appSettings,
                inputsLocked: inputsLocked
            )
        } else if operatorSurface.sessionMode == .windowsLoLa {
            AppWindowsLoLaConnectionFieldsView(
                operatorSurface: $operatorSurface,
                appSettings: appSettings
            )
            .disabled(inputsLocked)
            .help(inputsLocked ? AppRuntimeInputLock.lockedHelp : "")
        } else if operatorSurface.sessionMode.externalConnectorKind != nil {
            AppExternalConnectorConnectionFieldsView(
                operatorSurface: $operatorSurface,
                appSettings: appSettings
            )
            .disabled(inputsLocked)
            .help(inputsLocked ? AppRuntimeInputLock.lockedHelp : "")
        } else {
            AppWorkflowUnavailableView(sessionMode: operatorSurface.sessionMode)
        }

        if operatorSurface.sessionMode == .directMacPeer {
            DisclosureGroup("Devices of the other end") {
                    VStack(alignment: .leading, spacing: AppSpacing.s) {
                    MetricsGrid {
                        TextField("Remote host label", text: $operatorSurface.remoteInventory.hostName)
                            .appConnectionFieldLabel("Remote host label")
                            .disabled(AppRemoteInventoryEditPolicy.fieldsDisabled(inputsLocked: inputsLocked))
                            .help(AppRemoteInventoryEditPolicy.help(inputsLocked: inputsLocked))
                        LabeledContent("Captured", value: operatorSurface.remoteInventory.capturedAt)
                        LabeledContent(
                            "Audio devices",
                            value: "\(operatorSurface.remoteInventory.audioDevices.count)"
                        )
                        LabeledContent(
                            "Video devices",
                            value: "\(operatorSurface.remoteInventory.videoDevices.count)"
                        )
                    }

                    if !operatorSurface.remoteInventory.inventoryErrors.isEmpty {
                        AppWarningBanner(
                            title: "Problems in the list from the other end",
                            messages: operatorSurface.remoteInventory.inventoryErrors
                        )
                    }

                    Grid(
                        alignment: .leadingFirstTextBaseline,
                        horizontalSpacing: AppSpacing.s,
                        verticalSpacing: AppSpacing.xs
                    ) {
                        GridRow {
                            TextField("Remote input UID", text: remoteSelectionBinding(\.audioInputUID))
                                .appConnectionFieldLabel("Remote input UID")
                            TextField("Remote output UID", text: remoteSelectionBinding(\.audioOutputUID))
                                .appConnectionFieldLabel("Remote output UID")
                        }
                        GridRow {
                            TextField("Remote video device ID", text: remoteSelectionBinding(\.videoDeviceID))
                                .appConnectionFieldLabel("Remote video device ID")
                                .gridCellColumns(2)
                        }
                    }
                    .disabled(AppRemoteInventoryEditPolicy.fieldsDisabled(inputsLocked: inputsLocked))
                    .help(AppRemoteInventoryEditPolicy.help(inputsLocked: inputsLocked))
                    }
                    .frame(minWidth: 340, maxWidth: 680, alignment: .leading)
            }
        }
    }

    private func refreshInventory() {
        inventoryController.refresh(currentSurface: operatorSurface) { nextSurface in
            operatorSurface = AppLocalOperatorInventoryRefreshMergePolicy.merge(
                current: operatorSurface,
                refreshResult: nextSurface
            )
        }
    }

    private func remoteSelectionBinding(
        _ keyPath: WritableKeyPath<NativeAppShellLocalMediaSelection, String?>
    ) -> Binding<String> {
        Binding(
            get: { normalizedRemoteSelectionText(operatorSurface.remoteInventory.selection[keyPath: keyPath]) },
            set: {
                var nextSurface = operatorSurface
                nextSurface.importRemoteInventorySelection(keyPath: keyPath, value: $0)
                operatorSurface = nextSurface
            }
        )
    }

    private func normalizedRemoteSelectionText(_ value: String?) -> String {
        value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}
