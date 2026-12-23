// Checks a settings draft before Save: number ranges per field, then the validation a start would run.
import OpenLolaCore

/// A number field of the settings window: the draft property, its name for the operator and what it accepts.
@MainActor
struct AppSettingsNumberSpec {
    let keyPath: ReferenceWritableKeyPath<AppSettingsDraft, Int>
    let label: String
    let range: ClosedRange<Int>

    var rangeMessage: String {
        "Enter a whole number from \(range.lowerBound) to \(range.upperBound)."
    }

    static func named(_ keyPath: ReferenceWritableKeyPath<AppSettingsDraft, Int>) -> Self? {
        all.first { $0.keyPath == keyPath }
    }

    private static func port(_ keyPath: ReferenceWritableKeyPath<AppSettingsDraft, Int>, _ label: String) -> Self {
        Self(keyPath: keyPath, label: label, range: 1...Int(UInt16.max))
    }

    private static func count(
        _ keyPath: ReferenceWritableKeyPath<AppSettingsDraft, Int>,
        _ label: String,
        maximum: Int = Int(Int32.max)
    ) -> Self {
        Self(keyPath: keyPath, label: label, range: 1...maximum)
    }

    private static let maximumSeconds = 86_400
    /// The longest session the connector command accepts.
    private static let maximumConnectorSeconds = 30 * 86_400

    static var all: [Self] {
        directPeer + windowsLoLa + connectors
    }

    private static var directPeer: [Self] {
        [
            port(\.controlPort, "Peers, Control port"),
            port(\.remoteControlPort, "Peers, Remote control port"),
            port(\.audioPort, "Peers, Audio port"),
            port(\.videoPort, "Peers, Video port"),
            port(\.metricsPort, "Peers, Metrics port"),
            count(\.channelCount, "Audio, Channels"),
            count(\.sampleRate, "Audio, Sample rate"),
            count(\.frames, "Audio, Frames", maximum: Int(UInt32.max)),
            count(\.duration, "Audio, Duration", maximum: maximumSeconds),
            count(\.videoWidth, "Video, Video width"),
            count(\.videoHeight, "Video, Video height"),
            count(\.videoFrameRate, "Video, Video frame rate"),
            count(\.videoStreamID, "Video, Video stream ID"),
            count(\.timeoutSeconds, "Video, Timeout seconds", maximum: maximumSeconds)
        ]
    }

    private static var windowsLoLa: [Self] {
        [
            port(\.windowsLoLaControlPort, "Windows LoLa, Control port"),
            port(\.windowsLoLaAudioPort, "Windows LoLa, Audio port"),
            port(\.windowsLoLaVideoPort, "Windows LoLa, Video port"),
            count(\.windowsLoLaVideoWidth, "Windows LoLa, Video width"),
            count(\.windowsLoLaVideoHeight, "Windows LoLa, Video height"),
            count(\.windowsLoLaVideoFrameRate, "Windows LoLa, Video FPS"),
            count(\.windowsLoLaVideoBitsPerPixel, "Windows LoLa, Video BPP"),
            count(\.windowsLoLaDuration, "Windows LoLa, Duration", maximum: maximumConnectorSeconds),
            count(\.windowsLoLaSampleRate, "Windows LoLa, Sample rate"),
            count(\.windowsLoLaFrames, "Windows LoLa, Frames", maximum: Int(UInt32.max)),
            count(\.windowsLoLaChannelCount, "Windows LoLa, Channels"),
            Self(keyPath: \.windowsLoLaBayer, label: "Windows LoLa, Bayer", range: 0...Int(Int32.max))
        ]
    }

    private static var connectors: [Self] {
        [
            port(\.jackTripAudioPort, "JackTrip, Audio port"),
            port(\.jackTripPeerAudioPort, "JackTrip, Peer audio port"),
            port(\.jackTripVideoPort, "JackTrip, Video port"),
            count(\.jackTripDuration, "JackTrip, Duration", maximum: maximumConnectorSeconds),
            port(\.ultraGridAudioPort, "UltraGrid, Audio port"),
            port(\.ultraGridPeerAudioPort, "UltraGrid, Peer audio port"),
            port(\.ultraGridVideoPort, "UltraGrid, Video port"),
            count(\.ultraGridDuration, "UltraGrid, Duration", maximum: maximumConnectorSeconds)
        ]
    }
}

/// One thing that keeps a draft from being saved, tied to its field when the validator names one.
struct AppSettingsFieldError: Equatable {
    var keyPath: PartialKeyPath<AppSettingsDraft>?
    var label: String
    var message: String
}

extension AppSettingsDraft {
    func numberText(_ keyPath: ReferenceWritableKeyPath<AppSettingsDraft, Int>) -> String {
        typedNumbers[keyPath] ?? String(self[keyPath: keyPath])
    }

    /// Keeps what was typed; the value changes only when the text is a number the field accepts.
    func typeNumber(_ text: String, _ keyPath: ReferenceWritableKeyPath<AppSettingsDraft, Int>) {
        typedNumbers[keyPath] = text
        saveErrors.removeAll { $0.keyPath == keyPath }
        guard let spec = AppSettingsNumberSpec.named(keyPath), let value = Int(text), spec.range.contains(value) else {
            return
        }
        self[keyPath: keyPath] = value
    }

    /// Typed texts that are not a number in the field's range. Save stays disabled while there is one.
    var numberErrors: [AppSettingsFieldError] {
        AppSettingsNumberSpec.all.compactMap { spec in
            guard let text = typedNumbers[spec.keyPath],
                  Int(text).map({ spec.range.contains($0) }) != true else {
                return nil
            }
            return AppSettingsFieldError(keyPath: spec.keyPath, label: spec.label, message: spec.rangeMessage)
        }
    }

    var allErrors: [AppSettingsFieldError] {
        numberErrors + saveErrors
    }

    func errorMessage(for keyPath: PartialKeyPath<AppSettingsDraft>) -> String? {
        allErrors.first { $0.keyPath == keyPath }?.message
    }

    /// Runs the start's validation on what Save would produce, for the selected workflow and every group with a
    /// changed field of its own. The executable is written to all groups and does not count for the others.
    func validationErrors(
        comparedTo settings: AppSettings,
        operatorSurface: NativeAppShellOperatorPrototypeState
    ) -> [AppSettingsFieldError] {
        var stored = operatorSurface
        AppSettingsDraft(settings: settings).apply(to: &stored)
        var candidate = operatorSurface
        apply(to: &candidate)
        var errors: [AppSettingsFieldError] = []
        let mode = candidate.sessionMode
        let rehearsal = candidate.directPeerCommandFields.localRehearsal
        if mode == .directMacPeer
            || changed(rehearsal, stored.directPeerCommandFields.localRehearsal, apartFrom: \.executablePath) {
            errors += AppSettingsGroupValidation.directPeer.errors {
                try rehearsal.validateAppSettings()
            }
            errors += requiredPathErrors
        }
        if mode == .windowsLoLa
            || changed(candidate.windowsLoLaPeerFields, stored.windowsLoLaPeerFields, apartFrom: \.executablePath) {
            errors += AppSettingsGroupValidation.windowsLoLa.errors {
                try candidate.windowsLoLaPeerFields.validateAppSettings()
            }
        }
        if mode == .jackTrip
            || changed(candidate.jackTripPeerFields, stored.jackTripPeerFields, apartFrom: \.executablePath) {
            errors += AppSettingsGroupValidation.jackTrip.errors {
                try candidate.jackTripPeerFields.validateAppSettings(connector: .jackTrip)
            }
        }
        if mode == .ultraGrid
            || changed(candidate.ultraGridPeerFields, stored.ultraGridPeerFields, apartFrom: \.executablePath) {
            errors += AppSettingsGroupValidation.ultraGrid.errors {
                try candidate.ultraGridPeerFields.validateAppSettings(connector: .mvtpUltraGrid)
            }
        }
        return errors
    }

    private func changed<Fields: Equatable>(
        _ candidate: Fields,
        _ stored: Fields,
        apartFrom shared: WritableKeyPath<Fields, String>
    ) -> Bool {
        var comparable = candidate
        comparable[keyPath: shared] = stored[keyPath: shared]
        return comparable != stored
    }

    private var requiredPathErrors: [AppSettingsFieldError] {
        let paths: [(KeyPath<AppSettingsDraft, String>, String)] = [
            (\.planPath, "Execution, Plan path"),
            (\.supervisorReportPath, "Execution, Supervisor report")
        ]
        return paths.compactMap { keyPath, label in
            self[keyPath: keyPath].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? AppSettingsFieldError(keyPath: keyPath, label: label, message: "Enter a value.")
                : nil
        }
    }
}
