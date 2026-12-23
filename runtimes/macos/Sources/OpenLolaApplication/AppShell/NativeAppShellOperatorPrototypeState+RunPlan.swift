import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
import OpenLolaIntegrations
// Builds direct-peer run plans and generated artifacts from the operator prototype state.
import Foundation

public extension NativeAppShellDirectPeerCommandFields {
    /// The rehearsal runs both peers on this Mac, so the second peer's address is this Mac's, whatever is stored.
    var localRehearsal: Self {
        var rehearsal = self
        rehearsal.remoteHost = localHost
        return rehearsal
    }
}

public extension NativeAppShellOperatorPrototypeState {
    var localRehearsal: Self {
        guard sessionMode == .directMacPeer else { return self }
        var rehearsal = self
        rehearsal.directPeerCommandFields = directPeerCommandFields.localRehearsal
        return rehearsal
    }

    func validate() throws {
        try nativeAppShellOperatorNonEmpty(inventory.capturedAt, "inventory.capturedAt")
        try nativeAppShellOperatorNonEmpty(inventory.hostName, "inventory.hostName")
        switch sessionMode {
        case .directMacPeer:
            try nativeAppShellOperatorNonEmpty(remoteInventory.capturedAt, "remoteInventory.capturedAt")
            try nativeAppShellOperatorNonEmpty(remoteInventory.hostName, "remoteInventory.hostName")
            try directPeerCommandFields.validateAppSettings()
            try validateAudioSelection()
            try validateVideoSelection()
            try validateRemoteAudioSelection()
            try validateRemoteVideoSelection()
        case .windowsLoLa:
            try windowsLoLaPeerFields.validateAppSettings()
            if windowsLoLaPeerFields.resolvedAudioDeviceMode == .coreAudio {
                try validateWindowsLoLaAudioSelection()
            }
            if windowsLoLaPeerFields.payloadMode != .generated,
               windowsLoLaPeerFields.role.transmits {
                try validateVideoSelection()
            }
        case .jackTrip:
            try jackTripPeerFields.validateAppSettings(connector: .jackTrip)
        case .ultraGrid:
            try ultraGridPeerFields.validateAppSettings(connector: .mvtpUltraGrid)
        }
        if remoteOrchestrationEnabled {
            throw NativeAppShellSurfaceValidationError.operatorEnablesRemoteOrchestration
        }
        if startsLongRunningProcess {
            throw NativeAppShellSurfaceValidationError.operatorStartsLongRunningProcess
        }
    }

    /// Builds the connection preflight command; callers pass the plan and report paths the supervisor will read.
    func localDirectPeerCommandHandoff(
        executablePath: String? = nil,
        planPath: String = NativeAppShellExecutionPaths.defaultPlanPath(),
        preflightReportPath: String = NativeAppShellExecutionPaths.defaultConnectionPreflightReportPath()
    ) throws -> NativeAppShellLocalCommandHandoff {
        try validate()
        guard sessionMode == .directMacPeer else {
            throw NativeAppShellSurfaceValidationError.invalidCommandField("sessionMode")
        }
        let fields = directPeerCommandFields
        let arguments = [
            executablePath ?? fields.executablePath, "mac-to-mac-connection-preflight-run",
            "--local-peer-id", fields.localPeer,
            "--remote-peer-id", fields.remotePeer,
            "--peer", fields.remoteHost,
            "--plan", planPath,
            "--output", preflightReportPath
        ]
        let handoff = NativeAppShellLocalCommandHandoff(
            intent: commandIntent,
            command: NativeAppShellLocalDirectPeerCommand(arguments: arguments),
            remoteOrchestrationEnabled: remoteOrchestrationEnabled,
            startsLongRunningProcess: startsLongRunningProcess
        )
        try handoff.validate()
        return handoff
    }

    func twoPeerRunPlanConfiguration(
        outputPath: String = NativeAppShellExecutionPaths.defaultPlanPath(),
        runDirectory: String = NativeAppShellExecutionPaths.defaultRunDirectory()
    ) throws -> DirectPeerTwoPeerRunPlanConfiguration {
        try validate()
        guard sessionMode == .directMacPeer else {
            throw NativeAppShellSurfaceValidationError.invalidCommandField("sessionMode")
        }
        let fields = directPeerCommandFields
        let localSelection = inventory.selection
        let remoteSelection = remoteInventory.selection
        let macA = DirectPeerTwoPeerRunPlanPeer(
            peerID: fields.localPeer,
            host: fields.localHost,
            portBase: fields.controlPort,
            inputUID: try requiredSelection(localSelection.audioInputUID, "audioInputUID"),
            outputUID: try requiredSelection(localSelection.audioOutputUID, "audioOutputUID"),
            videoDeviceID: try requiredSelection(localSelection.videoDeviceID, "videoDeviceID"),
            explicitAudioPort: fields.audioPort,
            explicitVideoPort: fields.videoPort,
            explicitMetricsPort: fields.metricsPort
        )
        let macB = DirectPeerTwoPeerRunPlanPeer(
            peerID: fields.remotePeer,
            host: fields.remoteHost,
            portBase: fields.remoteControlPort,
            inputUID: try requiredRemoteSelection(remoteSelection.audioInputUID, "audioInputUID"),
            outputUID: try requiredRemoteSelection(remoteSelection.audioOutputUID, "audioOutputUID"),
            videoDeviceID: try requiredRemoteSelection(remoteSelection.videoDeviceID, "videoDeviceID")
        )
        let input = DirectPeerTwoPeerRunPlanConfiguration.Input(
            paths: .init(outputPath: outputPath, runDirectory: runDirectory),
            peers: .init(macA: macA, macB: macB),
            audio: .init(
            channelCount: fields.channelCount,
            sampleRateHertz: fields.sampleRateHertz,
            framesPerPacket: fields.framesPerPacket,
            sampleFormat: fields.sampleFormat,
                transport: fields.audioTransport
            ),
            video: .init(
                width: fields.videoWidth,
                height: fields.videoHeight,
                pixelFormat: fields.videoPixelFormat,
                compression: fields.videoCompression,
                frameRate: fields.videoFrameRate,
                streamID: fields.videoStreamID
            ),
            runtime: .init(
                durationSeconds: fields.durationSeconds,
                avProfile: fields.avProfile,
                rxBufferProfile: fields.rxBufferProfile,
                preview: fields.preview,
                timeoutSeconds: fields.timeoutSeconds
            )
        )
        return DirectPeerTwoPeerRunPlanConfiguration(input)
    }

    func windowsLoLaSessionArguments(executablePath: String, dryRun: Bool) throws -> [String] {
        try validate()
        guard sessionMode == .windowsLoLa else {
            throw NativeAppShellSurfaceValidationError.invalidCommandField("sessionMode")
        }
        return try windowsLoLaPeerFields.sessionArguments(
            executablePath: executablePath,
            dryRun: dryRun,
            mediaSelection: inventory.selection
        )
    }

    func windowsLoLaValidatorArguments(executablePath: String) throws -> [String] {
        try validate()
        guard sessionMode == .windowsLoLa else {
            throw NativeAppShellSurfaceValidationError.invalidCommandField("sessionMode")
        }
        return try windowsLoLaPeerFields.validatorArguments(executablePath: executablePath)
    }

    func externalConnectorSessionArguments(
        connector: ExternalConnectorKind,
        executablePath: String,
        dryRun: Bool
    ) throws -> [String] {
        try validate()
        guard sessionMode.externalConnectorKind == connector else {
            throw NativeAppShellSurfaceValidationError.invalidCommandField("sessionMode")
        }
        let fields = externalConnectorFields(connector: connector)
        if !dryRun, connector != .lola {
            try validateExternalConnectorMediaSelection(fields)
        }
        return try fields.sessionArguments(
            connector: connector,
            executablePath: executablePath,
            dryRun: dryRun,
            mediaSelection: inventory.selection
        )
    }

    func externalConnectorValidatorArguments(
        connector: ExternalConnectorKind,
        executablePath: String
    ) throws -> [String] {
        try validate()
        guard sessionMode.externalConnectorKind == connector else {
            throw NativeAppShellSurfaceValidationError.invalidCommandField("sessionMode")
        }
        return try externalConnectorFields(connector: connector).validatorArguments(
            connector: connector,
            executablePath: executablePath
        )
    }

    func externalConnectorFields(
        connector: ExternalConnectorKind
    ) -> NativeAppShellExternalConnectorPeerFields {
        switch connector {
        case .jackTrip:
            return jackTripPeerFields
        case .mvtpUltraGrid:
            return ultraGridPeerFields
        case .lola:
            return NativeAppShellExternalConnectorPeerFields(
                connection: NativeAppShellExternalConnectorPeerFields.Connection(
                    peerHost: windowsLoLaPeerFields.windowsHost,
                    audioPort: windowsLoLaPeerFields.audioPort,
                    peerAudioPort: windowsLoLaPeerFields.audioPort,
                    videoPort: windowsLoLaPeerFields.videoPort,
                    mediaMode: windowsLoLaPeerFields.mediaMode
                ),
                execution: NativeAppShellExternalConnectorPeerFields.Execution(
                    executablePath: windowsLoLaPeerFields.executablePath,
                    localHost: windowsLoLaPeerFields.localHost,
                    role: windowsLoLaPeerFields.role,
                    durationSeconds: windowsLoLaPeerFields.durationSeconds,
                    outputPath: windowsLoLaPeerFields.outputPath
                )
            )
        }
    }
}

private extension NativeAppShellOperatorPrototypeState {
    func validateWindowsLoLaAudioSelection() throws {
        let fields = windowsLoLaPeerFields
        if fields.mediaMode.hasAudio, fields.role.transmits {
            let uid = try requiredSelection(inventory.selection.audioInputUID, "audioInputUID")
            guard inventory.audioDevices.contains(where: { $0.uid == uid && $0.supportsInput }) else {
                throw NativeAppShellSurfaceValidationError.selectedAudioInputUnavailable(uid)
            }
        }
        if fields.mediaMode.hasAudio, fields.role.receives {
            let uid = try requiredSelection(inventory.selection.audioOutputUID, "audioOutputUID")
            guard inventory.audioDevices.contains(where: { $0.uid == uid && $0.supportsOutput }) else {
                throw NativeAppShellSurfaceValidationError.selectedAudioOutputUnavailable(uid)
            }
        }
    }

    func validateExternalConnectorMediaSelection(
        _ fields: NativeAppShellExternalConnectorPeerFields
    ) throws {
        if fields.mediaMode.hasAudio, fields.role.transmits {
            let uid = try requiredSelection(inventory.selection.audioInputUID, "audioInputUID")
            guard inventory.audioDevices.contains(where: { $0.uid == uid && $0.supportsInput }) else {
                throw NativeAppShellSurfaceValidationError.selectedAudioInputUnavailable(uid)
            }
        }
        if fields.mediaMode.hasAudio, fields.role.receives {
            let uid = try requiredSelection(inventory.selection.audioOutputUID, "audioOutputUID")
            guard inventory.audioDevices.contains(where: { $0.uid == uid && $0.supportsOutput }) else {
                throw NativeAppShellSurfaceValidationError.selectedAudioOutputUnavailable(uid)
            }
        }
        if fields.mediaMode.hasVideo, fields.role.transmits {
            let id = try requiredSelection(inventory.selection.videoDeviceID, "videoDeviceID")
            guard inventory.videoDevices.contains(where: { $0.uniqueId == id }) else {
                throw NativeAppShellSurfaceValidationError.selectedVideoDeviceUnavailable(id)
            }
        }
    }

    func validateAudioSelection() throws {
        if let uid = inventory.selection.audioInputUID,
           !inventory.audioDevices.contains(where: { $0.uid == uid && $0.supportsInput }) {
            throw NativeAppShellSurfaceValidationError.selectedAudioInputUnavailable(uid)
        }
        if let uid = inventory.selection.audioOutputUID,
           !inventory.audioDevices.contains(where: { $0.uid == uid && $0.supportsOutput }) {
            throw NativeAppShellSurfaceValidationError.selectedAudioOutputUnavailable(uid)
        }
    }

    func validateVideoSelection() throws {
        guard let id = inventory.selection.videoDeviceID else { return }
        if !inventory.videoDevices.contains(where: { $0.uniqueId == id }) {
            throw NativeAppShellSurfaceValidationError.selectedVideoDeviceUnavailable(id)
        }
    }

    func validateRemoteAudioSelection() throws {
        if let uid = remoteInventory.selection.audioInputUID,
           !remoteInventory.audioDevices.contains(where: { $0.uid == uid && $0.supportsInput }) {
            throw NativeAppShellSurfaceValidationError.selectedRemoteAudioInputUnavailable(uid)
        }
        if let uid = remoteInventory.selection.audioOutputUID,
           !remoteInventory.audioDevices.contains(where: { $0.uid == uid && $0.supportsOutput }) {
            throw NativeAppShellSurfaceValidationError.selectedRemoteAudioOutputUnavailable(uid)
        }
    }

    func validateRemoteVideoSelection() throws {
        guard let id = remoteInventory.selection.videoDeviceID else { return }
        if !remoteInventory.videoDevices.contains(where: { $0.uniqueId == id }) {
            throw NativeAppShellSurfaceValidationError.selectedRemoteVideoDeviceUnavailable(id)
        }
    }

    func requiredSelection(_ value: String?, _ field: String) throws -> String {
        guard let value, !value.isEmpty else {
            throw NativeAppShellSurfaceValidationError.missingLocalCommandSelection(field)
        }
        return value
    }

    func requiredRemoteSelection(_ value: String?, _ field: String) throws -> String {
        guard let value, !value.isEmpty else {
            throw NativeAppShellSurfaceValidationError.missingRemoteCommandSelection(field)
        }
        return value
    }
}

private func nativeAppShellOperatorNonEmpty(_ value: String, _ field: String) throws {
    if value.isEmpty {
        throw NativeAppShellSurfaceValidationError.emptyField(field)
    }
}
