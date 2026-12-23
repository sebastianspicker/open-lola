import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Defines connector-specific fallback values used when optional session arguments are omitted.
import Foundation

/// The value is passed to `/usr/bin/env`, which would read a leading `-` as an option and `=` as an assignment.
func validatedExternalExecutable(_ value: String, field: String) throws -> String {
    guard !value.isEmpty else {
        throw ExternalConnectorSessionError.emptyField(field)
    }
    guard !value.hasPrefix("-"), !value.contains("=") else {
        throw ExternalConnectorSessionError.invalidExecutable(value)
    }
    return value
}

func requiredVideoExecutable(
    _ configuration: ExternalConnectorSessionConfiguration,
    defaultName: String
) throws -> String {
    if let executable = configuration.videoExecutable {
        return try validatedExternalExecutable(executable, field: "video-executable")
    }
    return defaultName
}

func parseExternalConnectorKind(_ value: String) throws -> ExternalConnectorKind {
    switch value {
    case "lola":
        return .lola
    case "mvtp-ultragrid", "mvtpUltraGrid", "ultragrid":
        return .mvtpUltraGrid
    case "jacktrip", "jackTrip":
        return .jackTrip
    default:
        throw ExternalConnectorSessionError.invalidConnector(value)
    }
}

func parseExternalConnectorMediaMode(_ value: String) throws -> ExternalConnectorMediaMode {
    switch value {
    case "audio":
        return .audio
    case "video":
        return .video
    case "audio-video", "audioVideo", "av":
        return .audioVideo
    default:
        throw ExternalConnectorSessionError.invalidMediaMode(value)
    }
}

func parseExternalConnectorSessionRole(_ value: String) throws -> ExternalConnectorSessionRole {
    switch value {
    case "tx":
        return .tx
    case "rx":
        return .rx
    case "tx-rx", "txRx", "rxtx", "rx-tx", "bidirectional", "duplex", "full-duplex":
        return .txRx
    default:
        throw ExternalConnectorSessionError.invalidRole(value)
    }
}

func parseLoLaControlSide(_ value: String) throws -> LoLaControlSide {
    guard let side = LoLaControlSide(rawValue: value) else {
        throw ExternalConnectorSessionError.invalidLoLaControlSide(value)
    }
    return side
}

let externalConnectorTcpControlRefusal =
    "tcp: LoLa control uses UDP; use --control-transport udp or leave the option out"

func parseExternalConnectorControlTransport(_ value: String) throws -> ExternalConnectorControlTransport {
    switch value {
    case "udp":
        return .udp
    case "tcp":
        throw ExternalConnectorSessionError.invalidControlTransport(externalConnectorTcpControlRefusal)
    default:
        throw ExternalConnectorSessionError.invalidControlTransport(value)
    }
}

func parseUltraGridTopologyMode(_ value: String) throws -> UltraGridTopologyMode {
    switch value {
    case "direct-peer", "directPeer", "direct", "peer":
        return .directPeer
    case "server-client", "serverClient", "nat", "server-client-nat":
        return .serverClient
    default:
        throw ExternalConnectorSessionError.unknownArgument("--ultragrid-topology \(value)")
    }
}

func parseUltraGridTopologyRole(_ value: String) throws -> UltraGridTopologyRole {
    switch value {
    case "direct":
        return .direct
    case "server", "listen", "listener":
        return .server
    case "client", "caller":
        return .client
    default:
        throw ExternalConnectorSessionError.unknownArgument("--ultragrid-topology-role \(value)")
    }
}

func parseUltraGridRTPPayloadType(_ key: String, _ values: [String: String]) throws -> UInt8? {
    guard let parsed = try optionalExternalConnectorNonNegativeInteger(key, values) else {
        return nil
    }
    guard parsed <= 127 else {
        throw ExternalConnectorSessionError.invalidPositiveInteger(key, String(parsed))
    }
    return UInt8(parsed)
}

func parseUltraGridFECMode(_ value: String) throws -> UltraGridFECMode {
    switch value {
    case "none", "off", "disabled":
        return .none
    case "single-parity", "xor", "xor-parity":
        return .singleParity
    default:
        throw ExternalConnectorSessionError.unknownArgument("--ultragrid-fec \(value)")
    }
}

func parseUltraGridEncryptionMode(_ value: String) throws -> UltraGridEncryptionMode {
    switch value {
    case "none", "off", "disabled":
        return .none
    case "aes-128-gcm", "gcm", "enabled", "on":
        return .aes128GCM
    default:
        throw ExternalConnectorSessionError.unknownArgument("--ultragrid-encryption \(value)")
    }
}

func parseUltraGridControlMode(_ value: String) throws -> UltraGridControlMode {
    switch value {
    case "disabled", "none", "off":
        return .disabled
    case "local-tcp", "localTcp", "tcp":
        return .localTCP
    default:
        throw ExternalConnectorSessionError.unknownArgument("--ultragrid-control \(value)")
    }
}

func parseLoLaVideoPayloadKind(_ value: String) throws -> LoLaVideoPayloadKind {
    guard let kind = LoLaVideoPayloadKind(rawValue: value) else {
        throw ExternalConnectorSessionError.unknownArgument("--lola-video-payload \(value)")
    }
    return kind
}

func parseJackTripAudioBackend(_ value: String) throws -> JackTripAudioBackend {
    switch value {
    case "coreaudio", "core-audio", "native-coreaudio":
        return .coreAudio
    case "jack", "jackd", "jack-graph", "jack-graph-backend":
        return .jackGraph
    default:
        throw ExternalConnectorSessionError.unknownArgument("--jacktrip-audio-backend \(value)")
    }
}

func parseJackTripPacketHeaderMode(_ value: String) throws -> JackTripPacketHeaderMode {
    switch value {
    case "default":
        return .default
    case "jamlink", "jamlink-header":
        return .jamLink
    case "empty", "empty-header":
        return .empty
    default:
        throw ExternalConnectorSessionError.unknownArgument("--jacktrip-header \(value)")
    }
}

func parseJackTripTransportMode(_ value: String) throws -> JackTripTransportMode {
    switch value {
    case "udp":
        return .udp
    case "webrtc", "web-rtc", "data-channel", "webrtc-data-channel":
        return .webRTC
    case "webtransport", "web-transport", "quic":
        return .webTransport
    default:
        throw ExternalConnectorSessionError.unknownArgument("--jacktrip-transport \(value)")
    }
}

func parseJackTripPluginMode(_ value: String) throws -> JackTripPluginMode {
    switch value {
    case "disabled", "none", "off":
        return .disabled
    case "audio-bridge", "plugin", "plugins", "vst3", "au":
        return .audioBridge
    default:
        throw ExternalConnectorSessionError.unknownArgument("--jacktrip-plugin \(value)")
    }
}

func parseJackTripPayloadEncoding(_ value: String) throws -> JackTripPayloadEncoding {
    switch value {
    case "pcm", "raw-pcm":
        return .pcm
    case "opus", "opus-celt", "opus-celt-low-delay", "non-pcm-audio":
        return .opusCELTLowDelay
    default:
        throw ExternalConnectorSessionError.unknownArgument("--jacktrip-payload-encoding \(value)")
    }
}

func parseExternalConnectorKeyValueArguments(
    _ arguments: [String],
    allowed: Set<String>
) throws -> [String: String] {
    try KeyValueArgumentParser(allowedKeys: allowed).parse(
        arguments,
        mapError: mapExternalConnectorKeyValueError
    )
}

func parseExternalConnectorKeyValueArguments(
    _ arguments: [String],
    allowed: Set<String>,
    repeatableKeys: Set<String>
) throws -> KeyValueArgumentParser.ParsedArguments {
    try KeyValueArgumentParser(allowedKeys: allowed).parseCollectingRepeated(
        arguments,
        repeatableKeys: repeatableKeys,
        mapError: mapExternalConnectorKeyValueError
    )
}

private func mapExternalConnectorKeyValueError(_ error: KeyValueArgumentError) -> ExternalConnectorSessionError {
    switch error {
    case let .unknownArgument(argument):
        return .unknownArgument(argument)
    case let .duplicateArgument(argument):
        return .duplicateArgument(argument)
    case let .missingValue(argument):
        return .missingValue(argument)
    }
}

func validateMediaMode(
    _ mediaMode: ExternalConnectorMediaMode,
    connector: ExternalConnectorKind
) throws {
    if connector == .jackTrip, mediaMode == .video {
        throw ExternalConnectorSessionError.connectorDoesNotSupportMediaMode(connector, mediaMode)
    }
}

func validateTransmitPeer(_ configuration: ExternalConnectorSessionConfiguration) throws {
    guard configuration.role.transmits, configuration.peer.isEmpty else {
        return
    }
    if configuration.connector == .lola {
        throw ExternalConnectorSessionError.lolaRequiresPeerForTx
    }
    throw ExternalConnectorSessionError.connectorRequiresPeerForTx(configuration.connector)
}

/// Live media receive trusts only the configured peer, so a missing or wildcard peer fails closed.
func validateReceivePeer(_ configuration: ExternalConnectorSessionConfiguration) throws {
    guard configuration.role.receives, configuration.peer.isEmpty || configuration.peer == "0.0.0.0" else {
        return
    }
    throw ExternalConnectorSessionError.connectorRequiresPeerForRx(configuration.connector)
}

enum ExternalConnectorProcessArgumentClass {
    case peerHost
    case jackTripAudioDevice
    case jackTripRemoteClientName
    case ultraGridControlCommand
    case ultraGridModule
    case ultraGridPortMap
}

func validateExternalConnectorProcessArgument(
    _ value: String,
    field: String,
    argumentClass: ExternalConnectorProcessArgumentClass
) throws -> String {
    guard !value.isEmpty else {
        return value
    }
    guard !value.hasPrefix("-") else {
        throw ExternalConnectorSessionError.invalidProcessArgument(field, value)
    }
    let allowed = externalConnectorProcessArgumentCharacterSet(argumentClass)
    guard value.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
        throw ExternalConnectorSessionError.invalidProcessArgument(field, value)
    }
    return value
}

private func externalConnectorProcessArgumentCharacterSet(
    _ argumentClass: ExternalConnectorProcessArgumentClass
) -> CharacterSet {
    CharacterSet.alphanumerics.union(CharacterSet(charactersIn: allowedProcessArgumentPunctuation(argumentClass)))
}

private func allowedProcessArgumentPunctuation(
    _ argumentClass: ExternalConnectorProcessArgumentClass
) -> String {
    switch argumentClass {
    case .peerHost:
        return "._:-[]"
    case .jackTripAudioDevice:
        return " ._:/+-"
    case .jackTripRemoteClientName:
        return " ._:+-"
    case .ultraGridControlCommand:
        return " ._:/,+-=@[]"
    case .ultraGridModule:
        return " ._:/,+-=@"
    case .ultraGridPortMap:
        return ":"
    }
}

func parseFixtureBytes(_ value: String, field: String) throws -> Data {
    let prefix = "fixture:"
    guard value.hasPrefix(prefix) else {
        throw ExternalConnectorSessionError.invalidProcessArgument(field, value)
    }
    let hex = String(value.dropFirst(prefix.count))
    guard !hex.isEmpty, hex.count.isMultiple(of: 2) else {
        throw ExternalConnectorSessionError.invalidProcessArgument(field, value)
    }
    var bytes = [UInt8]()
    bytes.reserveCapacity(hex.count / 2)
    var index = hex.startIndex
    while index < hex.endIndex {
        let next = hex.index(index, offsetBy: 2)
        guard let byte = UInt8(hex[index..<next], radix: 16) else {
            throw ExternalConnectorSessionError.invalidProcessArgument(field, value)
        }
        bytes.append(byte)
        index = next
    }
    return Data(bytes)
}

func repeatedFixtureData(_ data: Data, byteCount: Int) -> Data {
    guard byteCount > 0, !data.isEmpty else {
        return Data()
    }
    var output = Data()
    output.reserveCapacity(byteCount)
    while output.count < byteCount {
        output.append(data.prefix(byteCount - output.count))
    }
    return output
}
