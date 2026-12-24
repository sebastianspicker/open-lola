// Supplies local-operator surface helpers, keeping view-specific formatting out of its primary layout.
import OpenLolaCore
import SwiftUI

/// Names what the setup still lacks, or says that it is complete.
enum AppSetupProgress {
    static func missing(in operatorSurface: NativeAppShellOperatorPrototypeState) -> [String] {
        let requirement = AppRequiredDevicePolicy.requirements(for: operatorSurface)
        let selection = operatorSurface.inventory.selection
        var missing: [String] = []
        if requirement.audioInput, selection.audioInputUID?.isBlank != false { missing.append("an audio input") }
        if requirement.audioOutput, selection.audioOutputUID?.isBlank != false { missing.append("an audio output") }
        if requirement.videoInput, selection.videoDeviceID?.isBlank != false { missing.append("a camera") }
        if remoteHost(of: operatorSurface)?.isBlank == true { missing.append("the address of the other end") }
        return missing
    }

    static func summary(for operatorSurface: NativeAppShellOperatorPrototypeState) -> String {
        let missing = missing(in: operatorSurface)
        if !missing.isEmpty {
            return "Still needed: \(missing.formatted(.list(type: .and).locale(Locale(identifier: "en"))))."
        }
        return AppOperatorPrototypePlan.make(operatorSurface: operatorSurface).isConfigured
            ? "Everything a run needs is set."
            : "Some settings do not fit together yet. Check names the problem."
    }

    /// The address field of the other end; nil when both ends run on this Mac.
    private static func remoteHost(of operatorSurface: NativeAppShellOperatorPrototypeState) -> String? {
        switch operatorSurface.sessionMode {
        case .directMacPeer: nil
        case .windowsLoLa: operatorSurface.windowsLoLaPeerFields.windowsHost
        case .jackTrip: operatorSurface.jackTripPeerFields.peerHost
        case .ultraGrid: operatorSurface.ultraGridPeerFields.peerHost
        }
    }
}

private extension String {
    var isBlank: Bool { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

struct AppDeviceSetupRecoverySummary: Equatable {
    let title: String
    let messages: [String]
}

struct AppRequiredDeviceRequirements: Equatable {
    let audioInput: Bool
    let audioOutput: Bool
    let videoInput: Bool
}

enum AppRequiredDevicePolicy {
    static func requirements(
        for operatorSurface: NativeAppShellOperatorPrototypeState
    ) -> AppRequiredDeviceRequirements {
        switch operatorSurface.sessionMode {
        case .directMacPeer:
            AppRequiredDeviceRequirements(audioInput: true, audioOutput: true, videoInput: true)
        case .windowsLoLa:
            windowsLoLaRequirements(operatorSurface.windowsLoLaPeerFields)
        case .jackTrip:
            externalRequirements(operatorSurface.jackTripPeerFields, includesVideo: false)
        case .ultraGrid:
            externalRequirements(operatorSurface.ultraGridPeerFields, includesVideo: true)
        }
    }

    static func devicesSelected(for operatorSurface: NativeAppShellOperatorPrototypeState) -> Bool {
        let requirement = requirements(for: operatorSurface)
        let selection = operatorSurface.inventory.selection
        return (!requirement.audioInput || selection.audioInputUID?.isBlank == false)
            && (!requirement.audioOutput || selection.audioOutputUID?.isBlank == false)
            && (!requirement.videoInput || selection.videoDeviceID?.isBlank == false)
    }

    private static func windowsLoLaRequirements(
        _ fields: NativeAppShellWindowsLoLaPeerFields
    ) -> AppRequiredDeviceRequirements {
        let liveAudio = fields.resolvedAudioDeviceMode == .coreAudio && fields.mediaMode.hasAudio
        return AppRequiredDeviceRequirements(
            audioInput: liveAudio && fields.role.transmits,
            audioOutput: liveAudio && fields.role.receives,
            videoInput: fields.payloadMode != .generated && fields.mediaMode.hasVideo && fields.role.transmits
        )
    }

    private static func externalRequirements(
        _ fields: NativeAppShellExternalConnectorPeerFields,
        includesVideo: Bool
    ) -> AppRequiredDeviceRequirements {
        AppRequiredDeviceRequirements(
            audioInput: fields.mediaMode.hasAudio && fields.role.transmits,
            audioOutput: fields.mediaMode.hasAudio && fields.role.receives,
            videoInput: includesVideo && fields.mediaMode.hasVideo && fields.role.transmits
        )
    }
}

enum AppDeviceSetupRecoveryPolicy {
    static func summary(
        for operatorSurface: NativeAppShellOperatorPrototypeState
    ) -> AppDeviceSetupRecoverySummary? {
        summary(
            for: operatorSurface.inventory,
            requirements: AppRequiredDevicePolicy.requirements(for: operatorSurface)
        )
    }

    static func summary(
        for inventory: NativeAppShellLocalMediaInventory,
        requirements: AppRequiredDeviceRequirements = .init(
            audioInput: true,
            audioOutput: true,
            videoInput: true
        )
    ) -> AppDeviceSetupRecoverySummary? {
        var messages: [String] = []
        if requirements.audioInput, inventory.audioDevices.filter(\.supportsInput).isEmpty {
            messages.append(
                "No audio input devices found. Connect an input device or check Microphone permission, "
                    + "then press Refresh devices."
            )
        }
        if requirements.audioOutput, inventory.audioDevices.filter(\.supportsOutput).isEmpty {
            messages.append("No audio output devices found. Connect an output device, then press Refresh devices.")
        }
        if requirements.videoInput, inventory.videoDevices.isEmpty {
            messages.append(
                "No video devices found. Connect a camera or check Camera permission, then press Refresh devices."
            )
        }
        if !inventory.inventoryErrors.isEmpty {
            messages.append(
                "Inventory refresh reported warnings. Open Diagnostics for source readiness context "
                    + "if refresh does not resolve them."
            )
        }
        guard !messages.isEmpty else {
            return nil
        }
        messages.append("macOS permissions are changed outside the app in System Settings > Privacy & Security.")
        return AppDeviceSetupRecoverySummary(title: "A device is missing", messages: messages)
    }
}

struct AppDeviceSetupRecoveryPanel: View {
    let summary: AppDeviceSetupRecoverySummary
    let refreshDisabled: Bool
    let refreshHelp: String
    let onRefreshInventory: () -> Void
    let onOpenDiagnostics: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            AppWarningBanner(title: summary.title, messages: summary.messages)
            HStack(spacing: AppSpacing.s) {
                Button("Refresh devices", action: onRefreshInventory)
                    .disabled(refreshDisabled)
                    .help(refreshHelp)
                Button("Open Diagnostics", action: onOpenDiagnostics)
            }
        }
    }
}

enum AppRemoteInventoryEditPolicy {
    static func fieldsDisabled(inputsLocked: Bool) -> Bool {
        inputsLocked
    }

    static func help(inputsLocked: Bool) -> String {
        inputsLocked ? AppRuntimeInputLock.lockedHelp : ""
    }
}

struct AppAudioDeviceSelectionSection: View {
    let emptyMessage: String
    let devices: [NativeAppShellAudioDeviceOption]
    let selectedUID: String?
    let channels: (NativeAppShellAudioDeviceOption) -> String
    let onSelect: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(devices, id: \.uid) { device in
                AppDeviceRow(
                    title: device.name,
                    note: channels(device),
                    identifier: device.uid,
                    isSelected: selectedUID == device.uid
                ) {
                    onSelect(device.uid)
                }
            }
            if let selectedUID, !devices.contains(where: { $0.uid == selectedUID }) {
                AppMissingDeviceLabel(identifier: selectedUID)
            }
            if devices.isEmpty {
                Text(emptyMessage).foregroundStyle(.secondary)
            }
        }
    }
}

struct AppVideoDeviceSelectionSection: View {
    let devices: [NativeAppShellVideoDeviceOption]
    let selectedID: String?
    let onSelect: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(devices, id: \.uniqueId) { device in
                AppDeviceRow(
                    title: device.label,
                    note: device.transport,
                    identifier: device.uniqueId,
                    isSelected: selectedID == device.uniqueId
                ) {
                    onSelect(device.uniqueId)
                }
            }
            if let selectedID, !devices.contains(where: { $0.uniqueId == selectedID }) {
                AppMissingDeviceLabel(identifier: selectedID)
            }
            if devices.isEmpty {
                Text("No camera found.").foregroundStyle(.secondary)
            }
        }
    }
}

/// A chosen device that is absent stays chosen; it is named here instead of being replaced.
struct AppMissingDeviceLabel: View {
    let identifier: String

    var body: some View {
        Label("The chosen device \(identifier) is not connected.", systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(AppDesignSystem.stateWarning)
            .padding(.vertical, AppSpacing.xxs)
    }
}

struct AppPeerNetworkFieldsView: View {
    @Binding var operatorSurface: NativeAppShellOperatorPrototypeState
    let appSettings: AppSettings

    var body: some View {
        DesignPanel(title: "Names and addresses") {
            VStack(alignment: .leading, spacing: AppSpacing.s) {
                LabeledContent("Role", value: AppSessionRunLabels.directPeerRoleSummary)

                AppDirectPeerConnectionGrid(
                    fields: $operatorSurface.directPeerCommandFields,
                    appSettings: appSettings
                ) {
                    GridRow {
                        TextField(
                            "Local host",
                            text: AppDirectPeerIdentityRow.textBinding(
                                fields: $operatorSurface.directPeerCommandFields,
                                appSettings: appSettings,
                                \.localHost,
                                storage: \.localHost
                            )
                        )
                            .appConnectionFieldLabel("Local host")
                            .gridCellColumns(2)
                    }
                    GridRow {
                        TextField(
                            "Output path",
                            text: AppDirectPeerIdentityRow.textBinding(
                                fields: $operatorSurface.directPeerCommandFields,
                                appSettings: appSettings,
                                \.outputPath,
                                storage: \.outputPath
                            )
                        )
                            .appConnectionFieldLabel("Output path")
                            .gridCellColumns(2)
                    }
                    GridRow {
                        UInt16Field("Control port", value: uint16Binding(\.controlPort, storage: \.controlPort))
                            .appConnectionFieldLabel("Control port")
                        UInt16Field(
                            "Remote control port",
                            value: uint16Binding(\.remoteControlPort, storage: \.remoteControlPort)
                        )
                            .appConnectionFieldLabel("Remote control port")
                    }
                    GridRow {
                        UInt16Field("Audio port", value: uint16Binding(\.audioPort, storage: \.audioPort))
                            .appConnectionFieldLabel("Audio port")
                        UInt16Field("Video port", value: uint16Binding(\.videoPort, storage: \.videoPort))
                            .appConnectionFieldLabel("Video port")
                    }
                    GridRow {
                        UInt16Field("Metrics port", value: uint16Binding(\.metricsPort, storage: \.metricsPort))
                            .appConnectionFieldLabel("Metrics port")
                        IntField("Duration", value: intBinding(\.durationSeconds, storage: \.duration))
                            .appConnectionFieldLabel("Duration (seconds)")
                    }
                }
            }
            .frame(maxWidth: 680, alignment: .leading)
        }
    }

    private func uint16Binding(
        _ keyPath: WritableKeyPath<NativeAppShellDirectPeerCommandFields, UInt16>,
        storage: ReferenceWritableKeyPath<AppSettings, Int>
    ) -> Binding<UInt16> {
        Binding(
            get: { operatorSurface.directPeerCommandFields[keyPath: keyPath] },
            set: {
                operatorSurface.directPeerCommandFields[keyPath: keyPath] = $0
                appSettings[keyPath: storage] = Int($0)
            }
        )
    }

    private func intBinding(
        _ keyPath: WritableKeyPath<NativeAppShellDirectPeerCommandFields, Int>,
        storage: ReferenceWritableKeyPath<AppSettings, Int>
    ) -> Binding<Int> {
        clampedIntBinding(operatorSurface: $operatorSurface, fields: \.directPeerCommandFields, keyPath: keyPath, appSettings: .constant(appSettings), storage: storage)
    }
}

struct AppCommandIntentView: View {
    @Binding var operatorSurface: NativeAppShellOperatorPrototypeState
    let inputsLocked: Bool

    private var planIsConfigured: Bool {
        AppOperatorPrototypePlan.make(operatorSurface: operatorSurface).isConfigured
    }

    var body: some View {
        GroupBox("Command Intent") {
            VStack(alignment: .leading, spacing: AppSpacing.s) {
                MetricsGrid {
                    LabeledContent("Intent", value: operatorSurface.commandIntent.rawValue)
                    LabeledContent("Remote orchestration", value: yesNo(operatorSurface.remoteOrchestrationEnabled))
                    LabeledContent("Long-running process", value: yesNo(operatorSurface.startsLongRunningProcess))
                }
                HStack {
                    Button(AppCommandIntentControlPolicy.title(for: .handoffRequested)) {
                        operatorSurface.commandIntent = .handoffRequested
                    }
                        .disabled(!planIsConfigured || inputsLocked)
                        .help(AppCommandIntentControlPolicy.help(for: .handoffRequested, inputsLocked: inputsLocked))
                    Button(AppCommandIntentControlPolicy.title(for: .startRequested)) {
                        operatorSurface.commandIntent = .startRequested
                    }
                        .disabled(!planIsConfigured || inputsLocked)
                        .help(AppCommandIntentControlPolicy.help(for: .startRequested, inputsLocked: inputsLocked))
                    Button(AppCommandIntentControlPolicy.title(for: .runRequested)) {
                        operatorSurface.commandIntent = .runRequested
                    }
                        .disabled(!planIsConfigured || inputsLocked)
                        .help(AppCommandIntentControlPolicy.help(for: .runRequested, inputsLocked: inputsLocked))
                    Button(AppCommandIntentControlPolicy.title(for: .stopRequested)) {
                        operatorSurface.commandIntent = .stopRequested
                    }
                    .disabled(AppCommandIntentControlPolicy.stopIntentDisabled(inputsLocked: inputsLocked))
                    .help(AppCommandIntentControlPolicy.help(for: .stopRequested, inputsLocked: inputsLocked))
                    Button(AppCommandIntentControlPolicy.title(for: .idle)) { operatorSurface.commandIntent = .idle }
                        .disabled(inputsLocked)
                        .help(AppCommandIntentControlPolicy.help(for: .idle, inputsLocked: inputsLocked))
                }
                .help(inputsLocked ? AppRuntimeInputLock.lockedHelp : "")
            }
        }
        .appConsoleGroupBoxStyle()
    }
}

enum AppCommandIntentControlPolicy {
    static let stopIntentTitle = "Mark Stop Intent"

    static func title(for intent: NativeAppShellOperatorCommandIntent) -> String {
        switch intent {
        case .idle:
            return "Clear Command Intent"
        case .handoffRequested:
            return "Mark Handoff Intent"
        case .startRequested:
            return "Mark Start Intent"
        case .runRequested:
            return "Mark Run Intent"
        case .stopRequested:
            return stopIntentTitle
        }
    }

    static func help(
        for intent: NativeAppShellOperatorCommandIntent,
        inputsLocked: Bool
    ) -> String {
        if inputsLocked {
            return lockedHelp(for: intent)
        }
        return unlockedHelp(for: intent)
    }

    private static func lockedHelp(for intent: NativeAppShellOperatorCommandIntent) -> String {
        intent == .stopRequested
            ? "Use the transport Stop control to stop the active process."
            : AppRuntimeInputLock.lockedHelp
    }

    private static func unlockedHelp(for intent: NativeAppShellOperatorCommandIntent) -> String {
        switch intent {
        case .idle:
            return "Clear command intent metadata."
        case .handoffRequested:
            return "Record handoff intent metadata without launching a process."
        case .startRequested:
            return "Record start-requested intent metadata without starting a process."
        case .runRequested:
            return "Record run-requested intent metadata without starting a process."
        case .stopRequested:
            return "Record stop-requested intent metadata without stopping a process."
        }
    }

    static func stopIntentDisabled(inputsLocked: Bool) -> Bool {
        inputsLocked
    }
}
