// Applies an editable settings draft to runtime state, keeping validation and mutation ordered at one boundary.
import OpenLolaCore

extension AppSettingsDraft {
    func apply(to settings: AppSettings) {
        applyExecutionSettings(to: settings)
        applyDirectPeerSettings(to: settings)
        applyPreviewSettings(to: settings)
        applyOperatorSettings(to: settings)
        applyWindowsLoLaSettings(to: settings)
        applyJackTripSettings(to: settings)
        applyUltraGridSettings(to: settings)
    }

    private func applyExecutionSettings(to settings: AppSettings) {
        store(sessionMode, \.sessionMode, in: settings)
        store(controlMode, \.controlMode, in: settings)
        store(executablePath, \.executablePath, in: settings)
        store(planPath, \.planPath, in: settings)
        store(supervisorReportPath, \.supervisorReportPath, in: settings)
        store(AppExecutionModeAvailability.normalized(
            DirectPeerTwoPeerRunExecutionMode(rawValue: executionMode) ?? .local
        ).rawValue, \.executionMode, in: settings)
        store(true, \.requirePreflight, in: settings)
        store(executionMacASSH, \.executionMacASSH, in: settings)
        store(executionMacBSSH, \.executionMacBSSH, in: settings)
        store(executionMacAWorkingDirectory, \.executionMacAWorkingDirectory, in: settings)
        store(executionMacBWorkingDirectory, \.executionMacBWorkingDirectory, in: settings)
        store(executionSSHExecutable, \.executionSSHExecutable, in: settings)
        store(executionSCPExecutable, \.executionSCPExecutable, in: settings)
    }

    private func applyDirectPeerSettings(to settings: AppSettings) {
        store(role, \.role, in: settings)
        store(localPeer, \.localPeer, in: settings)
        store(remotePeer, \.remotePeer, in: settings)
        store(localHost, \.localHost, in: settings)
        store(remoteHost, \.remoteHost, in: settings)
        store(controlPort, \.controlPort, in: settings)
        store(remoteControlPort, \.remoteControlPort, in: settings)
        store(audioPort, \.audioPort, in: settings)
        store(videoPort, \.videoPort, in: settings)
        store(metricsPort, \.metricsPort, in: settings)
        store(outputPath, \.outputPath, in: settings)
        store(channelCount, \.channelCount, in: settings)
        store(sampleRate, \.sampleRate, in: settings)
        store(frames, \.frames, in: settings)
        store(duration, \.duration, in: settings)
        store(sampleFormat, \.sampleFormat, in: settings)
        store(audioTransport, \.audioTransport, in: settings)
        store(videoWidth, \.videoWidth, in: settings)
        store(videoHeight, \.videoHeight, in: settings)
        store(videoPixelFormat, \.videoPixelFormat, in: settings)
        store(videoCompression, \.videoCompression, in: settings)
        store(videoFrameRate, \.videoFrameRate, in: settings)
        store(videoStreamID, \.videoStreamID, in: settings)
        store(timeoutSeconds, \.timeoutSeconds, in: settings)
        store(avProfile, \.avProfile, in: settings)
        store(rxBufferProfile, \.rxBufferProfile, in: settings)
        store(preview, \.preview, in: settings)
    }

    private func applyPreviewSettings(to settings: AppSettings) {
        store(audioPreviewEnabled, \.audioPreviewEnabled, in: settings)
        store(videoPreviewEnabled, \.videoPreviewEnabled, in: settings)
        store(showSafeFrame, \.showSafeFrame, in: settings)
        store(videoScale, \.videoScale, in: settings)
    }

    private func applyOperatorSettings(to settings: AppSettings) {
        store(operatorPlanArtifactPath, \.operatorPlanArtifactPath, in: settings)
        store(operatorSupervisorReportPath, \.operatorSupervisorReportPath, in: settings)
        store(operatorMacASSH, \.operatorMacASSH, in: settings)
        store(operatorMacBSSH, \.operatorMacBSSH, in: settings)
    }

    private func applyWindowsLoLaSettings(to settings: AppSettings) {
        store(windowsLoLaLocalHost, \.windowsLoLaLocalHost, in: settings)
        store(windowsLoLaWindowsHost, \.windowsLoLaWindowsHost, in: settings)
        store(windowsLoLaRole, \.windowsLoLaRole, in: settings)
        store(windowsLoLaControlPort, \.windowsLoLaControlPort, in: settings)
        store(windowsLoLaAudioPort, \.windowsLoLaAudioPort, in: settings)
        store(windowsLoLaVideoPort, \.windowsLoLaVideoPort, in: settings)
        store(windowsLoLaMediaMode, \.windowsLoLaMediaMode, in: settings)
        store(windowsLoLaPayloadMode, \.windowsLoLaPayloadMode, in: settings)
        store(windowsLoLaVideoWidth, \.windowsLoLaVideoWidth, in: settings)
        store(windowsLoLaVideoHeight, \.windowsLoLaVideoHeight, in: settings)
        store(windowsLoLaVideoFrameRate, \.windowsLoLaVideoFrameRate, in: settings)
        store(windowsLoLaVideoBitsPerPixel, \.windowsLoLaVideoBitsPerPixel, in: settings)
        store(windowsLoLaDuration, \.windowsLoLaDuration, in: settings)
        store(windowsLoLaOutputPath, \.windowsLoLaOutputPath, in: settings)
        store(windowsLoLaSampleRate, \.windowsLoLaSampleRate, in: settings)
        store(windowsLoLaFrames, \.windowsLoLaFrames, in: settings)
        store(windowsLoLaChannelCount, \.windowsLoLaChannelCount, in: settings)
        store(windowsLoLaBayer, \.windowsLoLaBayer, in: settings)
        store(windowsLoLaAudioDeviceMode, \.windowsLoLaAudioDeviceMode, in: settings)
    }

    private func applyJackTripSettings(to settings: AppSettings) {
        store(jackTripLocalHost, \.jackTripLocalHost, in: settings)
        store(jackTripPeerHost, \.jackTripPeerHost, in: settings)
        store(jackTripRole, \.jackTripRole, in: settings)
        store(jackTripAudioPort, \.jackTripAudioPort, in: settings)
        store(jackTripPeerAudioPort, \.jackTripPeerAudioPort, in: settings)
        store(jackTripVideoPort, \.jackTripVideoPort, in: settings)
        store(jackTripMediaMode, \.jackTripMediaMode, in: settings)
        store(jackTripDuration, \.jackTripDuration, in: settings)
        store(jackTripOutputPath, \.jackTripOutputPath, in: settings)
    }

    private func applyUltraGridSettings(to settings: AppSettings) {
        store(ultraGridLocalHost, \.ultraGridLocalHost, in: settings)
        store(ultraGridPeerHost, \.ultraGridPeerHost, in: settings)
        store(ultraGridRole, \.ultraGridRole, in: settings)
        store(ultraGridAudioPort, \.ultraGridAudioPort, in: settings)
        store(ultraGridPeerAudioPort, \.ultraGridPeerAudioPort, in: settings)
        store(ultraGridVideoPort, \.ultraGridVideoPort, in: settings)
        store(ultraGridMediaMode, \.ultraGridMediaMode, in: settings)
        store(ultraGridDuration, \.ultraGridDuration, in: settings)
        store(ultraGridOutputPath, \.ultraGridOutputPath, in: settings)
    }

    /// Writes only a value the draft changed, so Save neither stores untouched defaults nor rewrites other keys.
    private func store<Value: Equatable>(
        _ value: Value,
        _ keyPath: ReferenceWritableKeyPath<AppSettings, Value>,
        in settings: AppSettings
    ) {
        if settings[keyPath: keyPath] != value {
            settings[keyPath: keyPath] = value
        }
    }

    func apply(to operatorSurface: inout NativeAppShellOperatorPrototypeState) {
        operatorSurface.sessionMode = NativeAppShellSessionMode(rawValue: sessionMode) ?? .directMacPeer
        operatorSurface.controlMode = NativeAppShellControlMode(rawValue: controlMode) ?? .normal
        applyExecutablePaths(to: &operatorSurface)
        applyDirectPeerCommandFields(to: &operatorSurface.directPeerCommandFields)
        applyWindowsLoLaPeerFields(to: &operatorSurface.windowsLoLaPeerFields)
        applyJackTripPeerFields(to: &operatorSurface.jackTripPeerFields)
        applyUltraGridPeerFields(to: &operatorSurface.ultraGridPeerFields)
    }

    private func applyExecutablePaths(to operatorSurface: inout NativeAppShellOperatorPrototypeState) {
        operatorSurface.directPeerCommandFields.executablePath = executablePath
        operatorSurface.windowsLoLaPeerFields.executablePath = executablePath
        operatorSurface.jackTripPeerFields.executablePath = executablePath
        operatorSurface.ultraGridPeerFields.executablePath = executablePath
    }

    private func applyDirectPeerCommandFields(to fields: inout NativeAppShellDirectPeerCommandFields) {
        fields.role = DirectPeerSessionManualRole(rawValue: role) ?? .initiator
        fields.localPeer = localPeer
        fields.remotePeer = remotePeer
        fields.localHost = localHost
        fields.remoteHost = remoteHost
        fields.controlPort = uint16(controlPort)
        fields.remoteControlPort = uint16(remoteControlPort)
        fields.audioPort = uint16(audioPort)
        fields.videoPort = uint16(videoPort)
        fields.metricsPort = uint16(metricsPort)
        fields.outputPath = outputPath
        fields.channelCount = positive(channelCount)
        fields.sampleRateHertz = positive(sampleRate)
        fields.framesPerPacket = positive(frames)
        fields.durationSeconds = positive(duration)
        fields.sampleFormat = sampleFormat
        fields.audioTransport =
            DirectPeerSessionAudioTransport(rawValue: audioTransport) ?? .openLolaRaw
        fields.videoWidth = positive(videoWidth)
        fields.videoHeight = positive(videoHeight)
        fields.videoPixelFormat = videoPixelFormat
        fields.videoCompression = AppVideoCompressionChoices.resolved(rawValue: videoCompression)
        fields.videoFrameRate = positive(videoFrameRate)
        fields.videoStreamID = positive(videoStreamID)
        fields.timeoutSeconds = positive(timeoutSeconds)
        fields.avProfile = DirectPeerSessionAVProfile(rawValue: avProfile) ?? .fastest
        let fallbackRXBufferProfile = fields.avProfile.defaultRXBufferProfile
        fields.rxBufferProfile =
            RxBufferProfile(rawValue: rxBufferProfile) ?? fallbackRXBufferProfile
        fields.preview = DirectPeerSessionPreviewMode(rawValue: preview) ?? .on
    }

    private func applyWindowsLoLaPeerFields(to fields: inout NativeAppShellWindowsLoLaPeerFields) {
        fields.localHost = windowsLoLaLocalHost
        fields.windowsHost = windowsLoLaWindowsHost
        fields.role = ExternalConnectorSessionRole(rawValue: windowsLoLaRole) ?? .txRx
        fields.controlPort = uint16(windowsLoLaControlPort)
        fields.audioPort = uint16(windowsLoLaAudioPort)
        fields.videoPort = uint16(windowsLoLaVideoPort)
        fields.mediaMode =
            ExternalConnectorMediaMode(rawValue: windowsLoLaMediaMode) ?? .audioVideo
        fields.payloadMode =
            LoLaVideoPayloadKind(rawValue: windowsLoLaPayloadMode) ?? .generated
        fields.videoWidth = positive(windowsLoLaVideoWidth)
        fields.videoHeight = positive(windowsLoLaVideoHeight)
        fields.videoFrameRate = positive(windowsLoLaVideoFrameRate)
        fields.videoBitsPerPixel = positive(windowsLoLaVideoBitsPerPixel)
        fields.durationSeconds = positive(windowsLoLaDuration)
        fields.outputPath = windowsLoLaOutputPath
        fields.sampleRateHertz = positive(windowsLoLaSampleRate)
        fields.framesPerPacket = positive(windowsLoLaFrames)
        fields.channelCount = positive(windowsLoLaChannelCount)
        fields.bayer = nonNegative(windowsLoLaBayer)
        fields.audioDeviceMode = LoLaAudioDeviceMode(rawValue: windowsLoLaAudioDeviceMode)
            ?? fields.resolvedAudioDeviceMode
    }

    private func applyJackTripPeerFields(to fields: inout NativeAppShellExternalConnectorPeerFields) {
        fields.localHost = jackTripLocalHost
        fields.peerHost = jackTripPeerHost
        fields.role = ExternalConnectorSessionRole(rawValue: jackTripRole) ?? .txRx
        fields.audioPort = uint16(jackTripAudioPort)
        fields.peerAudioPort = uint16(jackTripPeerAudioPort)
        fields.videoPort = uint16(jackTripVideoPort)
        fields.mediaMode = ExternalConnectorMediaMode(rawValue: jackTripMediaMode) ?? .audio
        fields.durationSeconds = positive(jackTripDuration)
        fields.outputPath = jackTripOutputPath
    }

    private func applyUltraGridPeerFields(to fields: inout NativeAppShellExternalConnectorPeerFields) {
        fields.localHost = ultraGridLocalHost
        fields.peerHost = ultraGridPeerHost
        fields.role = ExternalConnectorSessionRole(rawValue: ultraGridRole) ?? .txRx
        fields.audioPort = uint16(ultraGridAudioPort)
        fields.peerAudioPort = uint16(ultraGridPeerAudioPort)
        fields.videoPort = uint16(ultraGridVideoPort)
        fields.mediaMode =
            ExternalConnectorMediaMode(rawValue: ultraGridMediaMode) ?? .audioVideo
        fields.durationSeconds = positive(ultraGridDuration)
        fields.outputPath = ultraGridOutputPath
    }

    func apply(to settings: inout NativeAppShellExecutionSettings) {
        settings.planPath = planPath
        settings.supervisorReportPath = supervisorReportPath
        settings.executionMode = AppExecutionModeAvailability.normalized(
            DirectPeerTwoPeerRunExecutionMode(rawValue: executionMode) ?? .local
        )
        settings.requirePreflight = true
        settings.macASSH = executionMacASSH
        settings.macBSSH = executionMacBSSH
        settings.macAWorkingDirectory = executionMacAWorkingDirectory
        settings.macBWorkingDirectory = executionMacBWorkingDirectory
        settings.sshExecutable = executionSSHExecutable
        settings.scpExecutable = executionSCPExecutable
    }

    /// Sets only what the draft changed: the preview window's own switches stay as the operator left them.
    func apply(to previewState: AppPreviewReceiverState, changedSince previous: AppSettingsDraft? = nil) {
        if previous?.audioPreviewEnabled != audioPreviewEnabled {
            previewState.audioPreviewEnabled = audioPreviewEnabled
        }
        if previous?.videoPreviewEnabled != videoPreviewEnabled {
            previewState.videoPreviewEnabled = videoPreviewEnabled
        }
        if previous?.showSafeFrame != showSafeFrame {
            previewState.showSafeFrame = showSafeFrame
        }
        if previous?.videoScale != videoScale {
            previewState.videoScale = videoScale
        }
        previewState.reconcilePreviewPhase()
    }

    private func positive(_ value: Int) -> Int { max(1, value) }
    private func nonNegative(_ value: Int) -> Int { max(0, value) }
    private func uint16(_ value: Int) -> UInt16 {
        UInt16(clamping: nonNegative(value))
    }
}
