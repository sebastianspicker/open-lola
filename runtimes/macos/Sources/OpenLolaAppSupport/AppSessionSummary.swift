// Formats selected configuration without treating planned media as observed peer agreement.
import OpenLolaCore

struct AppSessionSummaryRow: Identifiable {
    let label: String
    let value: String
    var id: String { label }
}

struct AppSessionSummary {
    let surface: NativeAppShellOperatorPrototypeState
    let plan: AppOperatorPrototypePlan

    var durationSeconds: Int {
        switch surface.sessionMode {
        case .directMacPeer: surface.directPeerCommandFields.durationSeconds
        case .windowsLoLa: surface.windowsLoLaPeerFields.durationSeconds
        case .jackTrip, .ultraGrid: plan.externalConnectorFields.durationSeconds
        }
    }

    var localPeer: String {
        surface.sessionMode == .directMacPeer
            ? nonempty(surface.directPeerCommandFields.localPeer) : plan.topologyLocalPeer
    }

    var remotePeer: String {
        surface.sessionMode == .directMacPeer
            ? nonempty(surface.directPeerCommandFields.remotePeer) : plan.topologyRemotePeer
    }

    var localHost: String {
        surface.sessionMode == .directMacPeer
            ? nonempty(surface.directPeerCommandFields.localHost) : nonempty(plan.topologyLocalHost)
    }

    var remoteHost: String {
        surface.sessionMode == .directMacPeer
            ? nonempty(surface.localRehearsal.directPeerCommandFields.remoteHost) : nonempty(plan.topologyRemoteHost)
    }

    /// Both ends as the stage shows them.
    var localEnd: AppStageEnd {
        AppStageEnd(name: localPeer, lines: [surface.sessionMode == .directMacPeer ? "This Mac, \(localHost)" : localHost] + [AppSessionRunLabels.localDeviceLabel(inventory: surface.inventory)].compactMap { $0 })
    }

    var remoteEnd: AppStageEnd {
        surface.sessionMode == .directMacPeer
            ? AppStageEnd(name: remotePeer, lines: ["Also on this Mac, \(remoteHost)", "Local rehearsal"])
            : AppStageEnd(name: remotePeer, lines: [remoteHost, surface.sessionMode.displayName])
    }

    var deviceRows: [AppSessionSummaryRow] {
        let inventory = surface.inventory
        let selection = inventory.selection
        let input = inventory.audioDevices.first { $0.uid == selection.audioInputUID }?.name
        let output = inventory.audioDevices.first { $0.uid == selection.audioOutputUID }?.name
        let camera = inventory.videoDevices.first { $0.uniqueId == selection.videoDeviceID }?.label
        let requirements = AppRequiredDevicePolicy.requirements(for: surface)
        var devices: [AppSessionSummaryRow] = []
        if requirements.audioInput {
            devices.append(.init(label: "Audio input", value: input ?? nonempty(selection.audioInputUID)))
        }
        if requirements.audioOutput {
            devices.append(.init(label: "Audio output", value: output ?? nonempty(selection.audioOutputUID)))
        }
        if requirements.videoInput {
            devices.append(.init(label: "Camera", value: camera ?? nonempty(selection.videoDeviceID)))
        }
        return devices.isEmpty ? [.init(label: "Devices", value: "None needed in this mode")] : devices
    }

    var formatRows: [AppSessionSummaryRow] {
        let duration = AppSessionSummaryRow(label: "Length", value: "\(durationSeconds) seconds")
        switch surface.sessionMode {
        case .directMacPeer:
            let fields = surface.directPeerCommandFields
            return [
                .init(label: "Audio", value: "\(fields.sampleRateHertz) Hz, \(fields.sampleFormat), \(fields.channelCount) channels"),
                .init(label: "Audio packet", value: "\(fields.framesPerPacket) frames"),
                .init(label: "Video", value: "\(fields.videoWidth) × \(fields.videoHeight) at \(fields.videoFrameRate) fps, \(fields.videoCompression.rawValue)"),
                .init(label: "Priority", value: fields.avProfile.rawValue),
                .init(label: "Receive buffer", value: fields.rxBufferProfile.rawValue),
                .init(label: "Transport", value: fields.audioTransport.rawValue),
                duration
            ]
        case .windowsLoLa:
            let fields = surface.windowsLoLaPeerFields
            return [
                .init(label: "Audio", value: "\(fields.sampleRateHertz) Hz, \(fields.channelCount) channels"),
                .init(label: "Audio packet", value: "\(fields.framesPerPacket) frames"),
                .init(label: "Media", value: fields.mediaMode.rawValue),
                .init(label: "Video source", value: fields.payloadMode.rawValue),
                duration
            ]
        case .jackTrip, .ultraGrid:
            return [
                .init(label: "Connector", value: surface.sessionMode.displayName),
                .init(label: "Media", value: plan.externalConnectorFields.mediaMode.rawValue),
                .init(label: "Role", value: plan.externalConnectorFields.role.rawValue),
                duration
            ]
        }
    }

    private func nonempty(_ text: String?) -> String {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "Not selected" : trimmed
    }
}
