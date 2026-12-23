import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Builds UltraGrid executable arguments for topology, devices, codecs, FEC, encryption, and control.
enum UltraGridDeviceDefaults {
    static let videoDisplay = "gl"

    static func videoCapture(width: Int, height: Int, frameRate: Int) -> String {
        "testcard:\(width):\(height):\(frameRate):RGB"
    }
}

func buildUltraGridPlan(
    _ configuration: ExternalConnectorSessionConfiguration
) throws -> ExternalConnectorLaunchPlan {
    try validateUltraGridTopology(configuration)
    if configuration.ultraGridTopologyMode == .directPeer {
        try validateReceivePeer(configuration)
    }
    try validateUltraGridVideoDefaults(configuration)
    try validateUltraGridVideoFrame(configuration)
    return makeExternalConnectorLaunchPlan(
        configuration: configuration,
        details: ExternalConnectorLaunchPlanDetails(
        execution: .init(
            launchKind: .internalUltraGridMvtp,
            arguments: try ultraGridLaunchArguments(configuration)
        ),
        mediaProfile: try ExternalConnectorMediaProfile.build(configuration: configuration),
        protocolFacts: ultraGridProtocolFacts,
        sourceReferences: ultraGridSourceReferences,
        evidenceBoundary: UltraGridCompatibility.evidenceBoundary
        )
    )
}

private func ultraGridLaunchArguments(
    _ configuration: ExternalConnectorSessionConfiguration
) throws -> [String] {
    let peerArgument = try validateExternalConnectorProcessArgument(
        configuration.peer,
        field: "peer",
        argumentClass: .peerHost
    )
    var arguments = try ultraGridBaseArguments(configuration)
    arguments += try ultraGridMediaArguments(configuration)
    arguments += try ultraGridModeArguments(configuration)
    if configuration.ultraGridEncryptionMode != .none {
        arguments += ["--encryption-passphrase", "<redacted>"]
    }
    if !peerArgument.isEmpty {
        arguments += ["--peer", peerArgument]
    }
    return arguments
}

private func ultraGridBaseArguments(
    _ configuration: ExternalConnectorSessionConfiguration
) throws -> [String] {
    [
        "native-mvtp",
        "--pt-video", String(UltraGridCompatibility.videoPayloadType),
        "--pt-audio", String(UltraGridCompatibility.audioPayloadType),
        "--ports", try ultraGridPortMap(
            videoTxPort: configuration.videoPort,
            videoRxPort: configuration.videoPort,
            audioTxPort: configuration.audioPort,
            audioRxPort: configuration.audioPort
        )
    ]
}

/// Only what this role really uses is listed, under the name of the source that the runtime selects.
private func ultraGridMediaArguments(
    _ configuration: ExternalConnectorSessionConfiguration
) throws -> [String] {
    try validateUltraGridModuleArguments(configuration)
    var arguments: [String] = []
    if configuration.role.receives {
        if configuration.mediaMode.hasVideo, configuration.videoDisplay == "appkit" {
            arguments += ["--video-display", "appkit"]
        }
        if configuration.mediaMode.hasAudio, let playback = configuration.audioPlayback,
           playback.hasPrefix("coreaudio:") {
            arguments += ["--audio-playback", playback]
        }
    }
    if configuration.role.transmits {
        if configuration.mediaMode.hasVideo {
            let source = try UltraGridSessionMediaProvider.videoSource(configuration)
            let device = source.isLive ? configuration.videoCapture : nil
            arguments += ["--video-capture", device ?? source.reportLabel]
        }
        if configuration.mediaMode.hasAudio {
            let source = try UltraGridSessionMediaProvider.audioSource(configuration)
            let device = source.isLive ? configuration.audioCapture : nil
            arguments += ["--audio-capture", device ?? source.reportLabel]
        }
    }
    return arguments
}

private func validateUltraGridModuleArguments(_ configuration: ExternalConnectorSessionConfiguration) throws {
    let values = [
        ("videoCapture", configuration.videoCapture),
        ("audioCapture", configuration.audioCapture),
        ("videoDisplay", configuration.videoDisplay),
        ("audioPlayback", configuration.audioPlayback)
    ]
    for (field, value) in values {
        guard let value else { continue }
        _ = try validateExternalConnectorProcessArgument(value, field: field, argumentClass: .ultraGridModule)
    }
}

private func ultraGridModeArguments(
    _ configuration: ExternalConnectorSessionConfiguration
) throws -> [String] {
    var arguments = [
        "--topology", configuration.ultraGridTopologyMode.rawValue,
        "--topology-role", configuration.ultraGridTopologyRole.rawValue,
        "--pt-audio-negotiated", String(configuration.ultraGridAudioPayloadType),
        "--pt-video-negotiated", String(configuration.ultraGridVideoPayloadType),
        "--fec", configuration.ultraGridFECMode.rawValue,
        "--encryption", configuration.ultraGridEncryptionMode.rawValue,
        "--control", configuration.ultraGridControlMode.rawValue
    ]
    arguments += ultraGridControlArguments(configuration)
    for command in configuration.ultraGridControlCommands {
        arguments += ["--control-command", try command.encodedLine().trimmingCharacters(in: .whitespacesAndNewlines)]
    }
    return arguments
}

private func ultraGridControlArguments(_ configuration: ExternalConnectorSessionConfiguration) -> [String] {
    guard configuration.ultraGridControlMode != .disabled else {
        return []
    }
    let controlPort = configuration.controlPort == 0
        ? UltraGridControlReportBuilder.defaultControlPort
        : configuration.controlPort
    return ["--control-port", String(controlPort)]
}

private let ultraGridProtocolFacts = [
    "Open LoLa uses a Swift-native RTP/MVTP runtime for mvtp-ultragrid " +
        "sessions instead of launching uv as the primary runtime",
    "UltraGrid-compatible RTP payload type 20 carries the first-slice raw video fragment payloads",
    "UltraGrid-compatible RTP payload type 21 carries the first-slice PCM audio payloads",
    "Dynamic RTP payload negotiation can map configured payload types to " +
        "implemented PCM audio, raw-video, RTP/JPEG, and RTP/H.264 codecs",
    "UltraGrid-compatible RTP payload type 22 carries a bounded single-parity " +
        "FEC envelope for local loss recovery; reference LDGM parity still requires measured peer evidence",
    "UltraGrid-compatible RTP payload types 24 and 25 carry AES-128-GCM " +
        "encrypted raw-video and PCM-audio packet payloads with redacted key material in reports",
    "UltraGrid control socket commands are modeled as CRLF-delimited TCP " +
        "command frames without claiming reference peer control-plane success",
    "open-lola keeps UltraGrid capture/playback/display module names as " +
        "reference metadata for parity and hardware wiring checks",
    "UltraGrid public NAT documentation identifies UDP 5004 for video and 5006 for audio by default",
    "UltraGrid server-client topology is modeled explicitly without converting " +
        "local listener readiness into field-route evidence"
]

private let ultraGridSourceReferences = [
    "https://github.com/CESNET/UltraGrid",
    "https://raw.githubusercontent.com/CESNET/UltraGrid/master/README.md",
    "https://github.com/CESNET/UltraGrid/wiki/NAT-traversal",
    "https://github.com/CESNET/UltraGrid/wiki/Development#packet-formats",
    "https://raw.githubusercontent.com/wiki/CESNET/UltraGrid/Encryption.md",
    "https://raw.githubusercontent.com/CESNET/UltraGrid/master/src/rtp/rtp_types.h",
    "https://raw.githubusercontent.com/CESNET/UltraGrid/master/src/crypto/openssl_encrypt.c",
    "https://raw.githubusercontent.com/CESNET/UltraGrid/master/src/crypto/openssl_decrypt.c",
    "https://raw.githubusercontent.com/wiki/CESNET/UltraGrid/UltraGrid-packet-types.md",
    "https://www.rfc-editor.org/rfc/rfc2435",
    "https://www.rfc-editor.org/rfc/rfc6184",
    "https://raw.githubusercontent.com/CESNET/UltraGrid/master/src/control_socket.cpp"
]

func ultraGridPeerRequired(_ configuration: ExternalConnectorSessionConfiguration) -> Bool {
    if configuration.ultraGridTopologyMode == .serverClient,
       configuration.ultraGridTopologyRole == .server {
        // Native server mode can listen without a peer, but this runner has no
        // dynamic source-to-transmit endpoint handoff. A physical TX role must
        // therefore provide an explicit destination.
        return !configuration.dryRun && configuration.role.transmits
    }
    return configuration.role.transmits
        || configuration.role == .txRx
        || configuration.ultraGridTopologyMode == .directPeer
}

private func validateUltraGridTopology(_ configuration: ExternalConnectorSessionConfiguration) throws {
    switch (configuration.ultraGridTopologyMode, configuration.ultraGridTopologyRole) {
    case (.directPeer, .direct), (.serverClient, .server), (.serverClient, .client):
        break
    default:
        throw ExternalConnectorSessionError.unsupportedRuntimeMode(
            "ultragrid-topology-\(configuration.ultraGridTopologyMode.rawValue)-" +
                "\(configuration.ultraGridTopologyRole.rawValue)"
        )
    }
    if ultraGridPeerRequired(configuration), configuration.peer.isEmpty {
        throw ExternalConnectorSessionError.missingRequiredArgument("--peer")
    }
}

private func validateUltraGridVideoDefaults(_ configuration: ExternalConnectorSessionConfiguration) throws {
    guard configuration.mediaMode.hasVideo, configuration.videoCapture == nil else {
        return
    }
    try validateUltraGridPositiveInteger(configuration.videoWidth, "videoWidth")
    try validateUltraGridPositiveInteger(configuration.videoHeight, "videoHeight")
    try validateUltraGridPositiveInteger(configuration.videoFrameRate, "videoFrameRate")
}

/// Refuses, before anything is opened, a picture that the sender or the receiver could only fail on later.
private func validateUltraGridVideoFrame(_ configuration: ExternalConnectorSessionConfiguration) throws {
    guard configuration.mediaMode.hasVideo else { return }
    guard [8, 24, 32].contains(configuration.videoBitsPerPixel) else {
        throw ExternalConnectorSessionError.unsupportedRuntimeMode(
            "--video-bpp \(configuration.videoBitsPerPixel) is not supported for UltraGrid raw video; use 8, 24 or 32"
        )
    }
    guard configuration.ultraGridFECMode == .singleParity, configuration.role.transmits else { return }
    let frameBytes = try ultraGridRawVideoWireFrameByteCount(
        width: configuration.videoWidth,
        height: configuration.videoHeight,
        bitsPerPixel: configuration.videoBitsPerPixel
    )
    let fragments = (frameBytes + ultraGridVideoFragmentByteCount - 1) / ultraGridVideoFragmentByteCount
    let limit = UltraGridFECPayloadHeader.maximumPacketCount
    guard fragments > limit else { return }
    let bytesPerPixel = configuration.videoBitsPerPixel == 32 ? 4 : 3
    let pixels = limit * ultraGridVideoFragmentByteCount / bytesPerPixel
    // The largest frame of the same shape.
    let aspect = Double(configuration.videoWidth) / Double(configuration.videoHeight)
    let width = max(1, min(pixels, Int((Double(pixels) * aspect).squareRoot())))
    throw ExternalConnectorSessionError.unsupportedRuntimeMode(
        "--ultragrid-fec single-parity covers at most \(limit) fragments per frame, and "
            + "\(configuration.videoWidth)x\(configuration.videoHeight) at \(configuration.videoBitsPerPixel) bpp "
            + "needs \(fragments); the largest frame that works has \(pixels) pixels, "
            + "for example \(width)x\(pixels / width)"
    )
}

private func validateUltraGridPositiveInteger(_ value: Int, _ field: String) throws {
    guard value > 0 else {
        throw ExternalConnectorSessionError.invalidPositiveInteger(field, String(value))
    }
}

private func ultraGridPortMap(
    videoTxPort: UInt16,
    videoRxPort: UInt16,
    audioTxPort: UInt16,
    audioRxPort: UInt16
) throws -> String {
    try validateUltraGridPort(videoTxPort, "ultragrid.videoTxPort")
    try validateUltraGridPort(videoRxPort, "ultragrid.videoRxPort")
    try validateUltraGridPort(audioTxPort, "ultragrid.audioTxPort")
    try validateUltraGridPort(audioRxPort, "ultragrid.audioRxPort")
    return try validateExternalConnectorProcessArgument(
        "\(videoTxPort):\(videoRxPort):\(audioTxPort):\(audioRxPort)",
        field: "ultragrid.portMap",
        argumentClass: .ultraGridPortMap
    )
}

private func validateUltraGridPort(_ port: UInt16, _ field: String) throws {
    guard port > 0 else {
        throw ExternalConnectorSessionError.invalidPort(field, String(port))
    }
}
