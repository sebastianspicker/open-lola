// Lists the draft's settings, to tell typed changes from changes made outside the settings window.

/// One setting of the draft: its value as text, and how to take it over from another draft.
@MainActor
struct AppSettingsDraftField {
    let text: (AppSettingsDraft) -> String
    let copy: (_ source: AppSettingsDraft, _ target: AppSettingsDraft) -> Void

    init<Value: LosslessStringConvertible>(_ keyPath: ReferenceWritableKeyPath<AppSettingsDraft, Value>) {
        text = { String($0[keyPath: keyPath]) }
        copy = { source, target in
            // The text of an unchanged number would hide the new value; a text that is no number stays.
            if let typed = target.typedNumbers[keyPath], typed == String(target[keyPath: keyPath]) {
                target.typedNumbers[keyPath] = nil
            }
            target[keyPath: keyPath] = source[keyPath: keyPath]
        }
    }
}

@MainActor
enum AppSettingsDraftFingerprint {
    static let fields = execution + directPeer + preview + operatorPaths + windowsLoLa + jackTrip + ultraGrid

    static func make(from draft: AppSettingsDraft) -> [String] {
        fields.map { $0.text(draft) }
    }

    private static let execution: [AppSettingsDraftField] = [
        .init(\.sessionMode),
        .init(\.controlMode),
        .init(\.executablePath),
        .init(\.planPath),
        .init(\.supervisorReportPath),
        .init(\.executionMode),
        .init(\.requirePreflight),
        .init(\.executionMacASSH),
        .init(\.executionMacBSSH),
        .init(\.executionMacAWorkingDirectory),
        .init(\.executionMacBWorkingDirectory),
        .init(\.executionSSHExecutable),
        .init(\.executionSCPExecutable)
    ]

    private static let directPeer: [AppSettingsDraftField] = [
        .init(\.role),
        .init(\.localPeer),
        .init(\.remotePeer),
        .init(\.localHost),
        .init(\.remoteHost),
        .init(\.controlPort),
        .init(\.remoteControlPort),
        .init(\.audioPort),
        .init(\.videoPort),
        .init(\.metricsPort),
        .init(\.outputPath),
        .init(\.channelCount),
        .init(\.sampleRate),
        .init(\.frames),
        .init(\.duration),
        .init(\.sampleFormat),
        .init(\.audioTransport),
        .init(\.videoWidth),
        .init(\.videoHeight),
        .init(\.videoPixelFormat),
        .init(\.videoCompression),
        .init(\.videoFrameRate),
        .init(\.videoStreamID),
        .init(\.timeoutSeconds),
        .init(\.avProfile),
        .init(\.rxBufferProfile),
        .init(\.preview)
    ]

    private static let preview: [AppSettingsDraftField] = [
        .init(\.audioPreviewEnabled),
        .init(\.videoPreviewEnabled),
        .init(\.showSafeFrame),
        .init(\.videoScale)
    ]

    private static let operatorPaths: [AppSettingsDraftField] = [
        .init(\.operatorPlanArtifactPath),
        .init(\.operatorSupervisorReportPath),
        .init(\.operatorMacASSH),
        .init(\.operatorMacBSSH)
    ]

    private static let windowsLoLa: [AppSettingsDraftField] = [
        .init(\.windowsLoLaLocalHost),
        .init(\.windowsLoLaWindowsHost),
        .init(\.windowsLoLaRole),
        .init(\.windowsLoLaControlPort),
        .init(\.windowsLoLaAudioPort),
        .init(\.windowsLoLaVideoPort),
        .init(\.windowsLoLaMediaMode),
        .init(\.windowsLoLaPayloadMode),
        .init(\.windowsLoLaVideoWidth),
        .init(\.windowsLoLaVideoHeight),
        .init(\.windowsLoLaVideoFrameRate),
        .init(\.windowsLoLaVideoBitsPerPixel),
        .init(\.windowsLoLaDuration),
        .init(\.windowsLoLaOutputPath),
        .init(\.windowsLoLaSampleRate),
        .init(\.windowsLoLaFrames),
        .init(\.windowsLoLaChannelCount),
        .init(\.windowsLoLaBayer),
        .init(\.windowsLoLaAudioDeviceMode)
    ]

    private static let jackTrip: [AppSettingsDraftField] = [
        .init(\.jackTripLocalHost),
        .init(\.jackTripPeerHost),
        .init(\.jackTripRole),
        .init(\.jackTripAudioPort),
        .init(\.jackTripPeerAudioPort),
        .init(\.jackTripVideoPort),
        .init(\.jackTripMediaMode),
        .init(\.jackTripDuration),
        .init(\.jackTripOutputPath)
    ]

    private static let ultraGrid: [AppSettingsDraftField] = [
        .init(\.ultraGridLocalHost),
        .init(\.ultraGridPeerHost),
        .init(\.ultraGridRole),
        .init(\.ultraGridAudioPort),
        .init(\.ultraGridPeerAudioPort),
        .init(\.ultraGridVideoPort),
        .init(\.ultraGridMediaMode),
        .init(\.ultraGridDuration),
        .init(\.ultraGridOutputPath)
    ]
}
