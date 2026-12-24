// Composes settings tabs and normalizes unsupported execution modes, keeping visibility policy out of the settings body.
import OpenLolaCore
import SwiftUI

enum AppExecutionModeAvailability {
    static let supportedSettingsModes: [DirectPeerTwoPeerRunExecutionMode] = [.local]
    static let unsupportedSettingsHelp = "SSH launch is not available in Settings. Use Local execution here, " +
        "or copy an SSH supervisor command from the operator artifacts."

    static func normalized(_ mode: DirectPeerTwoPeerRunExecutionMode) -> DirectPeerTwoPeerRunExecutionMode {
        supportedSettingsModes.contains(mode) ? mode : .local
    }
}

struct AppExecutionSettingsTab: View {
    @Binding var sessionMode: NativeAppShellSessionMode
    @Binding var controlMode: NativeAppShellControlMode
    @Binding var executablePath: String
    @Binding var planPath: String
    @Binding var supervisorReportPath: String
    @Binding var executionMode: DirectPeerTwoPeerRunExecutionMode
    let lastValidationSummary: String

    var body: some View {
        Form {
            Picker("Workflow", selection: $sessionMode) {
                ForEach(NativeAppShellSessionMode.allCases, id: \.self) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            Picker("Controls", selection: $controlMode) {
                ForEach(NativeAppShellControlMode.allCases, id: \.self) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            Text(sessionMode.appModeSummary)
                .font(.appSmall)
                .foregroundStyle(.secondary)

            if sessionMode.supportsAppExecution {
                TextField("Executable", text: $executablePath).appSettingsError(\.executablePath)
            }
            LabeledContent("Last validation", value: lastValidationSummary)
            if let validationShortcutLabel = AppExecutionSettingsShortcutCopy.validationShortcutLabel() {
                Text(validationShortcutLabel)
                    .font(.appSmall)
                    .foregroundStyle(.secondary)
            }

            if controlMode == .advanced, sessionMode == .directMacPeer {
                TextField("Plan path", text: $planPath).appSettingsError(\.planPath)
                TextField("Supervisor report", text: $supervisorReportPath).appSettingsError(\.supervisorReportPath)
                Text("Rehearsals on this Mac run without a connection preflight.")
                    .font(.appSmall)
                    .foregroundStyle(.secondary)
                Picker("Execution mode", selection: $executionMode) {
                    ForEach(AppExecutionModeAvailability.supportedSettingsModes, id: \.self) { mode in
                        Text(mode.rawValue.capitalized).tag(mode)
                    }
                }
                Text(AppExecutionModeAvailability.unsupportedSettingsHelp)
                    .font(.appSmall)
                    .foregroundStyle(.secondary)
            }
        }
        .tabItem { Label("Execution", systemImage: "playpause.circle") }
    }
}

enum AppExecutionSettingsShortcutCopy {
    static func validationShortcutLabel(
        actions: [NativeAppShellSurfaceAction] = NativeAppShellActionInventory.menuActions
    ) -> String? {
        guard let shortcut = actions.first(where: { $0.id == "validate-supervisor-report" })?.keyboardShortcut,
              let shortcutLabel = shortcutLabel(shortcut) else {
            return nil
        }
        return "Shortcut: \(shortcutLabel)"
    }

    private static func shortcutLabel(_ shortcut: String) -> String? {
        switch shortcut {
        case "command-shift-v":
            return "⌘⇧V"
        default:
            return nil
        }
    }
}

struct AppExternalConnectorNoticeTab: View {
    let sessionMode: NativeAppShellSessionMode

    var body: some View {
        Form {
            LabeledContent("Workflow", value: sessionMode.displayName)
            LabeledContent("Connector", value: sessionMode.externalConnectorKind?.rawValue ?? "none")
            Text(sessionMode.unavailableAppReason ?? sessionMode.appModeSummary)
                .foregroundStyle(.secondary)
        }
        .tabItem { Label(sessionMode.displayName, systemImage: "externaldrive.connected.to.line.below") }
    }
}

/// The draft fields behind one connector tab, which JackTrip and UltraGrid share.
struct AppConnectorNumberFields {
    let localHost: ReferenceWritableKeyPath<AppSettingsDraft, String>
    let peerHost: ReferenceWritableKeyPath<AppSettingsDraft, String>
    let outputPath: ReferenceWritableKeyPath<AppSettingsDraft, String>
    let audioPort: ReferenceWritableKeyPath<AppSettingsDraft, Int>
    let peerAudioPort: ReferenceWritableKeyPath<AppSettingsDraft, Int>
    let videoPort: ReferenceWritableKeyPath<AppSettingsDraft, Int>
    let duration: ReferenceWritableKeyPath<AppSettingsDraft, Int>

    @MainActor static var jackTrip: Self {
        Self(
            localHost: \.jackTripLocalHost, peerHost: \.jackTripPeerHost, outputPath: \.jackTripOutputPath,
            audioPort: \.jackTripAudioPort, peerAudioPort: \.jackTripPeerAudioPort,
            videoPort: \.jackTripVideoPort, duration: \.jackTripDuration
        )
    }

    @MainActor static var ultraGrid: Self {
        Self(
            localHost: \.ultraGridLocalHost, peerHost: \.ultraGridPeerHost, outputPath: \.ultraGridOutputPath,
            audioPort: \.ultraGridAudioPort, peerAudioPort: \.ultraGridPeerAudioPort,
            videoPort: \.ultraGridVideoPort, duration: \.ultraGridDuration
        )
    }
}

struct AppExternalConnectorSettingsTab: View {
    let title: String
    let allowsMediaSelection: Bool
    let numbers: AppConnectorNumberFields
    @Binding var localHost: String
    @Binding var peerHost: String
    @Binding var role: ExternalConnectorSessionRole
    @Binding var mediaMode: ExternalConnectorMediaMode
    @Binding var outputPath: String

    var body: some View {
        Form {
            TextField("Local host", text: $localHost).appSettingsError(numbers.localHost)
            TextField("Peer host", text: $peerHost).appSettingsError(numbers.peerHost)
            Picker("Role", selection: $role) {
                Text("TX-RX").tag(ExternalConnectorSessionRole.txRx)
                Text("TX").tag(ExternalConnectorSessionRole.tx)
                Text("RX").tag(ExternalConnectorSessionRole.rx)
            }
            if allowsMediaSelection {
                Picker("Media", selection: $mediaMode) {
                    Text("Audio + Video").tag(ExternalConnectorMediaMode.audioVideo)
                    Text("Audio").tag(ExternalConnectorMediaMode.audio)
                }
            } else {
                LabeledContent("Media", value: ExternalConnectorMediaMode.audio.cliValue)
            }
            AppSettingsNumberField("Audio port", numbers.audioPort)
            if role.transmits {
                AppSettingsNumberField("Peer audio port", numbers.peerAudioPort)
            }
            if allowsMediaSelection {
                AppSettingsNumberField("Video port", numbers.videoPort)
            }
            AppSettingsNumberField("Duration", numbers.duration)
            TextField("Output report", text: $outputPath).appSettingsError(numbers.outputPath)
        }
        .tabItem { Label(title, systemImage: "antenna.radiowaves.left.and.right") }
    }
}

struct AppWindowsLoLaSettingsTab: View {
    @Binding var localHost: String
    @Binding var windowsHost: String
    @Binding var role: ExternalConnectorSessionRole
    @Binding var mediaMode: ExternalConnectorMediaMode
    @Binding var payloadMode: LoLaVideoPayloadKind
    @Binding var outputPath: String
    @Binding var audioDeviceMode: LoLaAudioDeviceMode

    init(
        localHost: Binding<String>,
        windowsHost: Binding<String>,
        role: Binding<ExternalConnectorSessionRole>,
        mediaMode: Binding<ExternalConnectorMediaMode>,
        payloadMode: Binding<LoLaVideoPayloadKind>,
        outputPath: Binding<String>,
        audioDeviceMode: Binding<LoLaAudioDeviceMode>
    ) {
        _localHost = localHost
        _windowsHost = windowsHost
        _role = role
        _mediaMode = mediaMode
        _payloadMode = payloadMode
        _outputPath = outputPath
        _audioDeviceMode = audioDeviceMode
    }

    var body: some View {
        Form {
            TextField("Local host", text: $localHost).appSettingsError(\.windowsLoLaLocalHost)
            TextField("Windows host", text: $windowsHost).appSettingsError(\.windowsLoLaWindowsHost)
            Picker("Role", selection: $role) {
                Text("TX-RX").tag(ExternalConnectorSessionRole.txRx)
                Text("TX").tag(ExternalConnectorSessionRole.tx)
                Text("RX").tag(ExternalConnectorSessionRole.rx)
            }
            AppSettingsNumberField("Control port", \.windowsLoLaControlPort)
            AppSettingsNumberField("Audio port", \.windowsLoLaAudioPort)
            AppSettingsNumberField("Video port", \.windowsLoLaVideoPort)
            Picker("Media", selection: $mediaMode) {
                Text("Audio + Video").tag(ExternalConnectorMediaMode.audioVideo)
                Text("Audio").tag(ExternalConnectorMediaMode.audio)
                Text("Video").tag(ExternalConnectorMediaMode.video)
            }
            Picker("Payload", selection: $payloadMode) {
                Text("Generated").tag(LoLaVideoPayloadKind.generated)
                Text("AVFoundation MJPEG").tag(LoLaVideoPayloadKind.avFoundationMjpeg)
                Text("AVFoundation Raw 8").tag(LoLaVideoPayloadKind.avFoundationRaw8)
            }
            .appSettingsError(\.windowsLoLaPayloadMode)
            AppSettingsNumberField("Video width", \.windowsLoLaVideoWidth)
            AppSettingsNumberField("Video height", \.windowsLoLaVideoHeight)
            AppSettingsNumberField("Video FPS", \.windowsLoLaVideoFrameRate)
            AppSettingsNumberField("Video BPP", \.windowsLoLaVideoBitsPerPixel)
            AppSettingsNumberField("Duration", \.windowsLoLaDuration)
            TextField("Output report", text: $outputPath).appSettingsError(\.windowsLoLaOutputPath)
            AppSettingsNumberField("Sample rate", \.windowsLoLaSampleRate)
            AppSettingsNumberField("Frames", \.windowsLoLaFrames)
            AppSettingsNumberField("Channels", \.windowsLoLaChannelCount)
            AppSettingsNumberField("Bayer", \.windowsLoLaBayer)
            Picker("Audio source", selection: $audioDeviceMode) {
                Text("Generated").tag(LoLaAudioDeviceMode.generated)
                Text("Core Audio").tag(LoLaAudioDeviceMode.coreAudio)
            }
            .appSettingsError(\.windowsLoLaAudioDeviceMode)
        }
        .tabItem { Label("Windows LoLa", systemImage: "display.and.arrow.down") }
    }
}

struct AppPeersSettingsTab: View {
    @Binding var localPeer: String
    @Binding var remotePeer: String
    @Binding var localHost: String
    @Binding var outputPath: String

    var body: some View {
        Form {
            LabeledContent("Role", value: AppSessionRunLabels.directPeerRoleSummary)
            TextField("Local peer", text: $localPeer).appSettingsError(\.localPeer)
            TextField("Remote peer", text: $remotePeer).appSettingsError(\.remotePeer)
            TextField("Local host", text: $localHost).appSettingsError(\.localHost)
            AppSettingsNumberField("Control port", \.controlPort)
            AppSettingsNumberField("Remote control port", \.remoteControlPort)
            AppSettingsNumberField("Audio port", \.audioPort)
            AppSettingsNumberField("Video port", \.videoPort)
            AppSettingsNumberField("Metrics port", \.metricsPort)
            TextField("Output path", text: $outputPath).appSettingsError(\.outputPath)
        }
        .tabItem { Label("Peers", systemImage: "network") }
    }
}

struct AppAudioSettingsTab: View {
    @Binding var sampleFormat: String
    @Binding var audioTransport: DirectPeerSessionAudioTransport
    @Binding var avProfile: DirectPeerSessionAVProfile
    @Binding var rxBufferProfile: RxBufferProfile

    var body: some View {
        Form {
            AppSettingsNumberField("Channels", \.channelCount)
            AppSettingsNumberField("Sample rate", \.sampleRate)
            AppSettingsNumberField("Frames", \.frames)
            AppSettingsNumberField("Duration", \.duration)
            Picker("Sample format", selection: $sampleFormat) {
                Text("Float 32").tag("float32")
                Text("Int 16").tag("int16")
            }
            Picker("Audio transport", selection: $audioTransport) {
                Text("OpenLoLa raw").tag(DirectPeerSessionAudioTransport.openLolaRaw)
                Text("OpenLoLa Opus CELT LD").tag(DirectPeerSessionAudioTransport.openLolaOpusCeltLowDelay)
                Text("AES67 / ST 2110-30 L24").tag(DirectPeerSessionAudioTransport.aes67ST2110L24)
            }
            Picker("AV profile", selection: $avProfile) {
                Text("Fastest").tag(DirectPeerSessionAVProfile.fastest)
                Text("Balanced").tag(DirectPeerSessionAVProfile.balanced)
            }
            Picker("RX buffer", selection: $rxBufferProfile) {
                ForEach(validRXBufferProfiles, id: \.self) { profile in
                    Text(profile.rawValue).tag(profile)
                }
            }
            .appSettingsError(\.rxBufferProfile)
        }
        .tabItem { Label("Audio", systemImage: "waveform") }
    }

    private var validRXBufferProfiles: [RxBufferProfile] {
        switch avProfile {
        case .fastest:
            [.direct]
        case .balanced:
            [.small, .adaptive, .stableWan]
        }
    }
}

struct AppVideoSettingsTab: View {
    @Binding var videoPixelFormat: String
    @Binding var videoCompression: DirectPeerSessionVideoCompression
    @Binding var preview: DirectPeerSessionPreviewMode

    var body: some View {
        Form {
            AppSettingsNumberField("Video width", \.videoWidth)
            AppSettingsNumberField("Video height", \.videoHeight)
            Picker("Video pixel format", selection: $videoPixelFormat) {
                Text("BGRA 8").tag("bgra8")
                Text("RGB 24").tag("rgb24")
                Text("YUV 4:2:2").tag("yuv422")
            }
            Picker("Video compression", selection: $videoCompression) {
                ForEach(AppVideoCompressionChoices.selectable(), id: \.self) { compression in
                    Text(AppVideoCompressionChoices.label(compression)).tag(compression)
                }
            }
            AppSettingsNumberField("Video frame rate", \.videoFrameRate)
            AppSettingsNumberField("Video stream ID", \.videoStreamID)
            AppSettingsNumberField("Timeout seconds", \.timeoutSeconds)
            Picker("Preview", selection: $preview) {
                Text("On").tag(DirectPeerSessionPreviewMode.on)
                Text("Off").tag(DirectPeerSessionPreviewMode.off)
            }
        }
        .tabItem { Label("Video", systemImage: "video") }
    }
}

struct AppPreviewSettingsTab: View {
    @Binding var audioPreviewEnabled: Bool
    @Binding var videoPreviewEnabled: Bool
    @Binding var showSafeFrame: Bool
    @Binding var videoScale: Double

    var body: some View {
        Form {
            Toggle("Show audio levels", isOn: $audioPreviewEnabled)
            Toggle("Show the camera", isOn: $videoPreviewEnabled)
            Toggle("Safe frame", isOn: $showSafeFrame)
            Slider(value: $videoScale, in: 0.5...2) {
                Text("Video scale")
            }
            .appVideoScaleAccessibility(videoScale)
        }
        .tabItem { Label("Preview", systemImage: "macwindow.on.rectangle") }
    }
}

struct AppSnapshotSettingsTab: View {
    let configuration: NativeAppConfigurationSnapshot

    var body: some View {
        Form {
            LabeledContent("Default profile", value: configuration.profileName)
            LabeledContent("Sample rate", value: "\(configuration.sampleRateHertz) Hz")
            LabeledContent("Frames per buffer", value: "\(configuration.framesPerBuffer)")
        }
        .tabItem { Label("Snapshot", systemImage: "doc.text") }
    }
}
