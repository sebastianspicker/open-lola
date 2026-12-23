// Names and removes stored values that cannot be read at all, so that no setting changes without a note.
import Foundation
import OpenLolaCore

extension AppShellStoredDefaults {
    private struct StoredValueCheck {
        let key: String
        let name: String
        let isReadable: (UserDefaults) -> Bool

        static func port(_ key: String, _ name: String) -> Self {
            Self(key: key, name: name) { UInt16(exactly: $0.integer(forKey: key)) != nil }
        }

        static func choice<Value: RawRepresentable>(
            _ key: String,
            _ name: String,
            _ type: Value.Type
        ) -> Self where Value.RawValue == String {
            Self(key: key, name: name) {
                let text = $0.string(forKey: key) ?? ""
                return text.isEmpty || Value(rawValue: text) != nil
            }
        }
    }

    /// Removes each unreadable port or choice, so that it takes its default, and returns a note for each.
    static func dropUnreadableStoredValues(defaults: UserDefaults) -> [String] {
        (directPeerChecks + windowsLoLaChecks + connectorChecks).compactMap { check in
            guard defaults.object(forKey: check.key) != nil, !check.isReadable(defaults) else {
                return nil
            }
            defaults.removeObject(forKey: check.key)
            return "\(check.name) was invalid (value not recognised) and was reset to its default."
        }
    }

    private static var directPeerChecks: [StoredValueCheck] {
        [
            .choice(AppStorageKeys.role, "Direct-peer setting \"role\"", DirectPeerSessionManualRole.self),
            .port(AppStorageKeys.controlPort, "Direct-peer setting \"controlPort\""),
            .port(AppStorageKeys.remoteControlPort, "Direct-peer setting \"remoteControlPort\""),
            .port(AppStorageKeys.audioPort, "Direct-peer setting \"audioPort\""),
            .port(AppStorageKeys.videoPort, "Direct-peer setting \"videoPort\""),
            .port(AppStorageKeys.metricsPort, "Direct-peer setting \"metricsPort\""),
            .choice(
                AppStorageKeys.audioTransport,
                "Direct-peer setting \"audioTransport\"",
                DirectPeerSessionAudioTransport.self
            ),
            .choice(
                AppStorageKeys.videoCompression,
                "Direct-peer setting \"videoCompression\"",
                DirectPeerSessionVideoCompression.self
            ),
            .choice(AppStorageKeys.avProfile, "Direct-peer setting \"avProfile\"", DirectPeerSessionAVProfile.self),
            .choice(AppStorageKeys.rxBufferProfile, "Direct-peer setting \"rxBufferProfile\"", RxBufferProfile.self),
            .choice(AppStorageKeys.preview, "Direct-peer setting \"preview\"", DirectPeerSessionPreviewMode.self)
        ]
    }

    private static var windowsLoLaChecks: [StoredValueCheck] {
        let group = "LoLa connector setting"
        return [
            .choice(AppStorageKeys.windowsLoLaRole, "\(group) \"role\"", ExternalConnectorSessionRole.self),
            .port(AppStorageKeys.windowsLoLaControlPort, "\(group) \"controlPort\""),
            .port(AppStorageKeys.windowsLoLaAudioPort, "\(group) \"audioPort\""),
            .port(AppStorageKeys.windowsLoLaVideoPort, "\(group) \"videoPort\""),
            .choice(AppStorageKeys.windowsLoLaMediaMode, "\(group) \"mediaMode\"", ExternalConnectorMediaMode.self),
            .choice(AppStorageKeys.windowsLoLaPayloadMode, "\(group) \"payloadMode\"", LoLaVideoPayloadKind.self),
            .choice(AppStorageKeys.windowsLoLaAudioDeviceMode, "\(group) \"audioDeviceMode\"", LoLaAudioDeviceMode.self)
        ]
    }

    private static var connectorChecks: [StoredValueCheck] {
        connectorChecks(
            "JackTrip connector setting",
            role: AppStorageKeys.jackTripRole,
            media: AppStorageKeys.jackTripMediaMode,
            ports: [AppStorageKeys.jackTripAudioPort, AppStorageKeys.jackTripPeerAudioPort, AppStorageKeys.jackTripVideoPort]
        ) + connectorChecks(
            "UltraGrid connector setting",
            role: AppStorageKeys.ultraGridRole,
            media: AppStorageKeys.ultraGridMediaMode,
            ports: [
                AppStorageKeys.ultraGridAudioPort,
                AppStorageKeys.ultraGridPeerAudioPort,
                AppStorageKeys.ultraGridVideoPort
            ]
        )
    }

    private static func connectorChecks(
        _ group: String,
        role: String,
        media: String,
        ports: [String]
    ) -> [StoredValueCheck] {
        [
            .choice(role, "\(group) \"role\"", ExternalConnectorSessionRole.self),
            .choice(media, "\(group) \"mediaMode\"", ExternalConnectorMediaMode.self)
        ] + zip(ports, ["audioPort", "peerAudioPort", "videoPort"]).map {
            .port($0, "\(group) \"\($1)\"")
        }
    }
}
