import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Validates ExternalConnectorSessionValidation acceptance rules, keeping failure policy close to its contract rather than the runtime path.
/// Longest connector session; larger values overflow the nanosecond deadlines of the media loops.
let maxExternalConnectorDurationSeconds = 30 * 86_400
let maxLoLaHandshakeTimeoutSeconds = 3_600
/// Largest `--media-packets`; far larger values overflow the datagram counts derived from it.
let maxExternalConnectorMediaPackets = 1_000_000_000
/// Largest `--jacktrip-queue-depth`, in blocks.
let maxJackTripQueueDepth = 64

private func validateLoLaControlInputs(_ configuration: ExternalConnectorSessionConfiguration) throws {
    guard configuration.controlTransport != .tcp else {
        throw ExternalConnectorSessionError.invalidControlTransport(externalConnectorTcpControlRefusal)
    }
    if let timeout = configuration.handshakeTimeoutSeconds,
       !(1...maxLoLaHandshakeTimeoutSeconds).contains(timeout) {
        throw ExternalConnectorSessionError.invalidPositiveInteger(
            "--handshake-timeout",
            "\(timeout) is outside 1 to \(maxLoLaHandshakeTimeoutSeconds) seconds"
        )
    }
}

/// Checked while parsing and again before a run, which takes configurations that were not parsed.
func validateExternalConnectorRunLimits(_ configuration: ExternalConnectorSessionConfiguration) throws {
    guard configuration.durationSeconds <= maxExternalConnectorDurationSeconds else {
        throw ExternalConnectorSessionError.invalidPositiveInteger(
            "--duration-seconds",
            "\(configuration.durationSeconds) is above the maximum of "
                + "\(maxExternalConnectorDurationSeconds) seconds (30 days)"
        )
    }
    guard configuration.mediaPacketCount <= maxExternalConnectorMediaPackets else {
        throw ExternalConnectorSessionError.invalidPositiveInteger(
            "--media-packets",
            "\(configuration.mediaPacketCount) is above the maximum of \(maxExternalConnectorMediaPackets)"
        )
    }
}

func validateExternalConnectorRuntimeInputs(
    _ configuration: ExternalConnectorSessionConfiguration
) throws {
    guard configuration.durationSeconds >= 0 else {
        throw ExternalConnectorSessionError.invalidPositiveInteger(
            "durationSeconds",
            String(configuration.durationSeconds)
        )
    }
    try validateExternalConnectorRunLimits(configuration)
    if configuration.connector == .lola {
        try validateLoLaControlInputs(configuration)
        try validateExternalConnectorPort(configuration.controlPort, "controlPort")
        try LoLaVideoPayloadProvider.validateConfiguration(configuration)
    }
    try validateExternalConnectorPort(configuration.audioPort, "audioPort")
    try validateExternalConnectorPort(configuration.videoPort, "videoPort")
    if configuration.connector == .mvtpUltraGrid {
        try validateUltraGridPayloadType(configuration.ultraGridAudioPayloadType, "ultraGrid.audioPayloadType")
        try validateUltraGridPayloadType(configuration.ultraGridVideoPayloadType, "ultraGrid.videoPayloadType")
        if configuration.ultraGridEncryptionMode != .none,
           configuration.ultraGridEncryptionPassphrase?.isEmpty ?? true {
            throw ExternalConnectorSessionError.missingRequiredArgument("--ultragrid-encryption-passphrase")
        }
        if configuration.ultraGridControlMode == .disabled,
           !configuration.ultraGridControlCommands.isEmpty {
            throw ExternalConnectorSessionError.unsupportedRuntimeMode("ultragrid-control-command-without-control")
        }
        for command in configuration.ultraGridControlCommands {
            _ = try command.encodedLine()
        }
        // The control connection is modeled only.
        guard configuration.dryRun || configuration.ultraGridControlMode == .disabled else {
            throw ExternalConnectorSessionError.unsupportedRuntimeMode(
                "ultragrid-control-unwired: --ultragrid-control opens no connection; leave it disabled or keep the dry run"
            )
        }
    }
    if configuration.connector == .jackTrip {
        try validateJackTripRuntimeInputs(configuration)
    }
}

private func validateJackTripRuntimeInputs(_ session: ExternalConnectorSessionConfiguration) throws {
    let configuration = session.jackTrip
    guard (1...maxJackTripQueueDepth).contains(configuration.queueDepth) else {
        throw ExternalConnectorSessionError.invalidPositiveInteger(
            "--jacktrip-queue-depth",
            "\(configuration.queueDepth) is outside 1 to \(maxJackTripQueueDepth)"
        )
    }
    guard configuration.redundancy > 0 else {
        throw ExternalConnectorSessionError.invalidPositiveInteger(
            "jackTrip.redundancy",
            String(configuration.redundancy)
        )
    }
    _ = try JackTripBitResolution(bits: configuration.bitResolutionBits)
    if configuration.topologyMode == .directPeer, configuration.topologyRole != .direct {
        throw ExternalConnectorSessionError.unsupportedRuntimeMode(
            "jacktrip-topology-role-\(configuration.topologyRole.rawValue)"
        )
    }
    if configuration.topologyMode == .hubVirtualStudio, configuration.topologyRole == .direct {
        throw ExternalConnectorSessionError.unsupportedRuntimeMode("jacktrip-topology-role-direct")
    }
    if configuration.hubTCPHandshakeMode == .unauthenticated,
       configuration.topologyMode != .hubVirtualStudio {
        throw ExternalConnectorSessionError.unsupportedRuntimeMode("jacktrip-hub-tcp-handshake-direct-peer")
    }
    if configuration.packetHeaderMode == .empty,
       configuration.redundancy != 1 {
        throw ExternalConnectorSessionError.unsupportedRuntimeMode("jacktrip-empty-header-redundancy")
    }
    try validateJackTripPayloadCodec(session)
    if let remoteClientName = configuration.remoteClientName {
        _ = try validateExternalConnectorProcessArgument(
            remoteClientName,
            field: "jackTrip.remoteClientName",
            argumentClass: .jackTripRemoteClientName
        )
    }
}

private func validateJackTripPayloadCodec(_ session: ExternalConnectorSessionConfiguration) throws {
    if session.jackTrip.payloadEncoding == .opusCELTLowDelay {
        try OpusCELTLowDelayCodecValidation.validate(
            sampleRateHertz: session.sampleRateHertz,
            frameCount: session.framesPerPacket,
            sampleFormat: .float32LittleEndian,
            channelCount: session.channels
        )
    }
}

private func validateUltraGridPayloadType(_ payloadType: UInt8, _ field: String) throws {
    guard payloadType <= 127 else {
        throw ExternalConnectorSessionError.invalidPositiveInteger(field, String(payloadType))
    }
}

private func validateExternalConnectorPort(_ port: UInt16, _ field: String) throws {
    guard port > 0 else {
        throw ExternalConnectorSessionError.invalidPort(field, String(port))
    }
}
