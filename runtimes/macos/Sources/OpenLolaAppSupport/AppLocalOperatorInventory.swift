// Builds AppLocalOperatorInventory inventory data, isolating discovery and import details from presentation.
import Foundation
import Observation
import OpenLolaCore

@MainActor
@Observable
final class AppLocalOperatorInventoryController: @unchecked Sendable {
    var isRefreshingInventory = false
    var lastRefreshWarning: String?

    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    deinit {
        refreshTask?.cancel()
    }

    func refresh(
        currentSurface: NativeAppShellOperatorPrototypeState,
        apply: @escaping @MainActor @Sendable (NativeAppShellOperatorPrototypeState) -> Void
    ) {
        refreshTask?.cancel()
        let commandIntent = currentSurface.commandIntent
        let sessionMode = currentSurface.sessionMode
        let controlMode = currentSurface.controlMode
        let localSelection = currentSurface.inventory.selection
        let remoteInventory = currentSurface.remoteInventory
        let directPeerCommandFields = currentSurface.directPeerCommandFields
        let windowsLoLaPeerFields = currentSurface.windowsLoLaPeerFields
        let jackTripPeerFields = currentSurface.jackTripPeerFields
        let ultraGridPeerFields = currentSurface.ultraGridPeerFields
        isRefreshingInventory = true
        lastRefreshWarning = nil

        let task = Task { @MainActor [weak self] in
            let nextSurface = await AppLocalOperatorInventory.captureAsync(AppLocalOperatorInventoryCaptureRequest(
                sessionMode: sessionMode,
                controlMode: controlMode,
                commandIntent: commandIntent,
                localSelection: localSelection,
                remoteInventory: remoteInventory,
                directPeerCommandFields: directPeerCommandFields,
                windowsLoLaPeerFields: windowsLoLaPeerFields,
                jackTripPeerFields: jackTripPeerFields,
                ultraGridPeerFields: ultraGridPeerFields
            ))
            guard !Task.isCancelled, let self else {
                return
            }
            apply(nextSurface)
            self.lastRefreshWarning = inventoryWarning(
                from: nextSurface.inventory.inventoryErrors + AppShellStoredDefaults.droppedLocalSelectionNotices(
                    previous: localSelection,
                    refreshed: nextSurface.inventory
                )
            )
            self.isRefreshingInventory = false
            self.refreshTask = nil
        }
        refreshTask = task
    }

    private func inventoryWarning(from errors: [String]) -> String? {
        errors.isEmpty ? nil : errors.joined(separator: "\n")
    }
}

// swiftlint:disable:next type_name
enum AppLocalOperatorInventoryRefreshMergePolicy {
    static func merge(
        current: NativeAppShellOperatorPrototypeState,
        refreshResult: NativeAppShellOperatorPrototypeState
    ) -> NativeAppShellOperatorPrototypeState {
        var merged = current
        var inventory = refreshResult.inventory
        // A selection stays while its device is away; only a slot nobody has filled takes the default.
        inventory.selection = NativeAppShellLocalMediaSelection(
            audioInputUID: current.inventory.selection.audioInputUID ?? inventory.selection.audioInputUID,
            audioOutputUID: current.inventory.selection.audioOutputUID ?? inventory.selection.audioOutputUID,
            videoDeviceID: current.inventory.selection.videoDeviceID ?? inventory.selection.videoDeviceID
        )
        merged.inventory = inventory
        return merged
    }

}

enum AppLocalOperatorInventory {
    static func captureAsync(
        _ request: AppLocalOperatorInventoryCaptureRequest
    ) async -> NativeAppShellOperatorPrototypeState {
        await Task.detached(priority: .utility) {
            capture(request)
        }.value
    }

    static func capture(
        _ request: AppLocalOperatorInventoryCaptureRequest = AppLocalOperatorInventoryCaptureRequest()
    ) -> NativeAppShellOperatorPrototypeState {
        let capturedAt = ISO8601DateFormatter().string(from: Date())
        let audioInventory = captureAudioInventory()
        let videoReport = AVFoundationVideoDeviceInventoryReader().capture()
        let videoDevices = videoReport.devices.map(NativeAppShellVideoDeviceOption.init)
        let selectedVideo = videoDevices.first {
            $0.sourcePolicy == .blackmagicFirstAvFoundationFallback
        } ?? videoDevices.first

        return NativeAppShellOperatorPrototypeState(
            workflow: NativeAppShellOperatorWorkflow(sessionMode: request.sessionMode, controlMode: request.controlMode, commandIntent: request.commandIntent, remoteOrchestrationEnabled: false, startsLongRunningProcess: false),
            inventories: NativeAppShellOperatorInventories(local: NativeAppShellLocalMediaInventory(
                capturedAt: capturedAt,
                hostName: audioInventory.hostName,
                audioDevices: audioInventory.audioDevices,
                videoDevices: videoDevices,
                selection: selectedLocalMediaSelection(
                    request: request,
                    audioDevices: audioInventory.audioDevices,
                    selectedVideo: selectedVideo
                ),
                inventoryErrors: audioInventory.inventoryErrors,
                videoPermissionStatus: videoReport.permissionStatus
            ), remote: request.remoteInventory),
            peerFields: NativeAppShellOperatorPeerFields(directPeer: request.directPeerCommandFields, windowsLoLa: request.windowsLoLaPeerFields, jackTrip: request.jackTripPeerFields, ultraGrid: request.ultraGridPeerFields)
        )
    }

    private static func captureAudioInventory() -> AppLocalOperatorCapturedAudioInventory {
        do {
            let report = try CoreAudioInventoryReader().capture()
            return AppLocalOperatorCapturedAudioInventory(
                hostName: report.hostName,
                audioDevices: report.devices.map(NativeAppShellAudioDeviceOption.init),
                inventoryErrors: []
            )
        } catch {
            return AppLocalOperatorCapturedAudioInventory(
                hostName: Host.current().localizedName ?? "unknown-host",
                audioDevices: [],
                inventoryErrors: ["Core Audio inventory unavailable: \(error)"]
            )
        }
    }

    private static func selectedLocalMediaSelection(
        request: AppLocalOperatorInventoryCaptureRequest,
        audioDevices: [NativeAppShellAudioDeviceOption],
        selectedVideo: NativeAppShellVideoDeviceOption?
    ) -> NativeAppShellLocalMediaSelection {
        NativeAppShellLocalMediaSelection(
            audioInputUID: request.localSelection.audioInputUID
                ?? audioDevices.first(where: \.supportsInput)?.uid,
            audioOutputUID: request.localSelection.audioOutputUID
                ?? audioDevices.first(where: \.supportsOutput)?.uid,
            videoDeviceID: request.localSelection.videoDeviceID ?? selectedVideo?.uniqueId
        )
    }

}

private struct AppLocalOperatorCapturedAudioInventory {
    var hostName: String
    var audioDevices: [NativeAppShellAudioDeviceOption]
    var inventoryErrors: [String]
}

struct AppLocalOperatorInventoryCaptureRequest {
    var sessionMode: NativeAppShellSessionMode = .directMacPeer
    var controlMode: NativeAppShellControlMode = .normal
    var commandIntent: NativeAppShellOperatorCommandIntent = .idle
    var localSelection = NativeAppShellLocalMediaSelection(
        audioInputUID: nil,
        audioOutputUID: nil,
        videoDeviceID: nil
    )
    var remoteInventory: NativeAppShellLocalMediaInventory = .editableRemotePlaceholder()
    var directPeerCommandFields: NativeAppShellDirectPeerCommandFields = .appDefault
    var windowsLoLaPeerFields: NativeAppShellWindowsLoLaPeerFields = .appDefault
    var jackTripPeerFields: NativeAppShellExternalConnectorPeerFields = .jackTripAppDefault
    var ultraGridPeerFields: NativeAppShellExternalConnectorPeerFields = .ultraGridAppDefault
}
