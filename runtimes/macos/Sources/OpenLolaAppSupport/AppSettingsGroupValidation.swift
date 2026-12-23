// Turns a validator's field name into the settings field it belongs to and a sentence the operator can act on.
import OpenLolaCore

struct AppSettingsGroupValidation {
    let title: String
    let fields: [String: (PartialKeyPath<AppSettingsDraft>, String)]

    func errors(_ validate: () throws -> Void) -> [AppSettingsFieldError] {
        do {
            try validate()
            return []
        } catch {
            let name = AppStoredSettingsRecovery.offendingFields(error).first
            let field = name.flatMap { fields[$0] }
            let label = "\(title), \(field?.1 ?? name ?? "settings")"
            return [AppSettingsFieldError(keyPath: field?.0, label: label, message: Self.message(error))]
        }
    }

    static func message(_ error: Error) -> String {
        switch error as? NativeAppShellSurfaceValidationError {
        case .invalidCommandField("payloadMode"):
            "This payload needs video media, and raw video needs a BPP that is a multiple of 8."
        case .invalidCommandField("audioDeviceMode"):
            "Core Audio needs a media mode with audio."
        case .invalidCommandField, .emptyField:
            "This value is not allowed."
        case .duplicateCommandPort:
            "This port is used twice."
        default:
            if case .unsupportedRXBufferProfile = error as? DirectPeerSessionAVRuntimeError {
                "This RX buffer does not fit the AV profile."
            } else {
                AppRunFailureMessage.describe(error)
            }
        }
    }

    @MainActor
    static var directPeer: Self {
        Self(title: "Direct-peer", fields: [
            "executablePath": (\.executablePath, "Executable"),
            "localPeer": (\.localPeer, "Local peer"),
            "remotePeer": (\.remotePeer, "Remote peer"),
            "localHost": (\.localHost, "Local host"),
            "outputPath": (\.outputPath, "Output path"),
            "controlPort": (\.controlPort, "Control port"),
            "remoteControlPort": (\.remoteControlPort, "Remote control port"),
            "audioPort": (\.audioPort, "Audio port"),
            "videoPort": (\.videoPort, "Video port"),
            "metricsPort": (\.metricsPort, "Metrics port"),
            "channelCount": (\.channelCount, "Channels"),
            "sampleRateHertz": (\.sampleRate, "Sample rate"),
            "framesPerPacket": (\.frames, "Frames"),
            "durationSeconds": (\.duration, "Duration"),
            "sampleFormat": (\.sampleFormat, "Sample format"),
            "audioTransport": (\.audioTransport, "Audio transport"),
            "rxBufferProfile": (\.rxBufferProfile, "RX buffer"),
            "videoWidth": (\.videoWidth, "Video width"),
            "videoHeight": (\.videoHeight, "Video height"),
            "videoPixelFormat": (\.videoPixelFormat, "Video pixel format"),
            "videoCompression": (\.videoCompression, "Video compression"),
            "videoFrameRate": (\.videoFrameRate, "Video frame rate"),
            "videoStreamID": (\.videoStreamID, "Video stream ID"),
            "timeoutSeconds": (\.timeoutSeconds, "Timeout seconds")
        ])
    }

    @MainActor
    static var windowsLoLa: Self {
        Self(title: "Windows LoLa", fields: [
            "executablePath": (\.executablePath, "Executable"),
            "localHost": (\.windowsLoLaLocalHost, "Local host"),
            "windowsHost": (\.windowsLoLaWindowsHost, "Windows host"),
            "outputPath": (\.windowsLoLaOutputPath, "Output report"),
            "controlPort": (\.windowsLoLaControlPort, "Control port"),
            "audioPort": (\.windowsLoLaAudioPort, "Audio port"),
            "videoPort": (\.windowsLoLaVideoPort, "Video port"),
            "payloadMode": (\.windowsLoLaPayloadMode, "Payload"),
            "audioDeviceMode": (\.windowsLoLaAudioDeviceMode, "Audio source"),
            "videoBitsPerPixel": (\.windowsLoLaVideoBitsPerPixel, "Video BPP"),
            "framesPerPacket": (\.windowsLoLaFrames, "Frames"),
            "mediaPacketCount": (\.windowsLoLaDuration, "Duration")
        ])
    }

    @MainActor
    static var jackTrip: Self {
        Self(title: "JackTrip", fields: [
            "executablePath": (\.executablePath, "Executable"),
            "localHost": (\.jackTripLocalHost, "Local host"),
            "peerHost": (\.jackTripPeerHost, "Peer host"),
            "outputPath": (\.jackTripOutputPath, "Output report"),
            "audioPort": (\.jackTripAudioPort, "Audio port"),
            "peerAudioPort": (\.jackTripPeerAudioPort, "Peer audio port"),
            "videoPort": (\.jackTripVideoPort, "Video port")
        ])
    }

    @MainActor
    static var ultraGrid: Self {
        Self(title: "UltraGrid", fields: [
            "executablePath": (\.executablePath, "Executable"),
            "localHost": (\.ultraGridLocalHost, "Local host"),
            "peerHost": (\.ultraGridPeerHost, "Peer host"),
            "outputPath": (\.ultraGridOutputPath, "Output report"),
            "audioPort": (\.ultraGridAudioPort, "Audio port"),
            "peerAudioPort": (\.ultraGridPeerAudioPort, "Peer audio port"),
            "videoPort": (\.ultraGridVideoPort, "Video port")
        ])
    }
}
