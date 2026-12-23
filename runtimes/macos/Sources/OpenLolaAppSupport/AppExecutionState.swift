// Supports AppExecutionState launch and evidence handling, keeping process details out of the primary operator surface.
import OpenLolaCore

enum AppExecutionPhase: Equatable {
    case idle
    case planWritten
    case dryRunRunning
    case preflightRunning
    case supervisorRunning
    case stopRequested
    case validationRunning
    case validationPassed
    case validationPartial
    case validationFailed
    case runFinished
    case runFailed
    case failedToStart
}

enum AppExecutionKind: Equatable {
    case directMacPeer
    case windowsLoLa
    case externalConnector(ExternalConnectorKind)
    case unsupportedExternalConnector
}

/// How a run's process ended; a failed or stopped run is never shown as completed.
enum AppRunEnding: Equatable {
    case completed
    case failed
    case stopped
}

enum AppValidationResult: Equatable {
    case unknown
    case passed
    case partial
    case failed

    var displayTitle: String {
        switch self {
        case .unknown:
            return "UNKNOWN"
        case .passed:
            return "PASSED"
        case .partial:
            return "PARTIAL"
        case .failed:
            return "FAILED"
        }
    }
}

enum AppValidationReadiness: Equatable {
    case ready
    case running
    case missingReport(String)
    case staleReport(String)
    case evidenceReadError(String)
    case unsupported(String)

    var isReady: Bool {
        self == .ready
    }

    var unavailableMessage: String? {
        switch self {
        case .ready:
            return nil
        case .running:
            return "Cannot validate while a run is active."
        case .missingReport(let path):
            return "Cannot validate missing report artifact: \(path)"
        case .staleReport(let path):
            return "Cannot validate stale report artifact from a previous session: \(path)"
        case .evidenceReadError(let message):
            return "Cannot validate evidence state: \(message)"
        case .unsupported(let reason):
            return reason
        }
    }
}

enum AppRuntimeEvidenceInvalidationPolicy {
    static func shouldInvalidateRuntimeEvidence(
        oldSurface: NativeAppShellOperatorPrototypeState,
        newSurface: NativeAppShellOperatorPrototypeState
    ) -> Bool {
        runtimeEvidenceFingerprint(oldSurface) != runtimeEvidenceFingerprint(newSurface)
    }

    private static func runtimeEvidenceFingerprint(
        _ surface: NativeAppShellOperatorPrototypeState
    ) -> AppRuntimeEvidenceInvalidationFingerprint {
        AppRuntimeEvidenceInvalidationFingerprint(
            sessionMode: surface.sessionMode,
            selection: surface.inventory.selection,
            remoteSelection: surface.remoteInventory.selection,
            remoteOrchestrationEnabled: surface.remoteOrchestrationEnabled,
            startsLongRunningProcess: surface.startsLongRunningProcess,
            directPeerCommandFields: surface.directPeerCommandFields.localRehearsal,
            windowsLoLaPeerFields: surface.windowsLoLaPeerFields,
            jackTripPeerFields: surface.jackTripPeerFields,
            ultraGridPeerFields: surface.ultraGridPeerFields
        )
    }
}

// swiftlint:disable:next type_name
private struct AppRuntimeEvidenceInvalidationFingerprint: Equatable {
    var sessionMode: NativeAppShellSessionMode
    var selection: NativeAppShellLocalMediaSelection
    var remoteSelection: NativeAppShellLocalMediaSelection
    var remoteOrchestrationEnabled: Bool
    var startsLongRunningProcess: Bool
    var directPeerCommandFields: NativeAppShellDirectPeerCommandFields
    var windowsLoLaPeerFields: NativeAppShellWindowsLoLaPeerFields
    var jackTripPeerFields: NativeAppShellExternalConnectorPeerFields
    var ultraGridPeerFields: NativeAppShellExternalConnectorPeerFields
}
