// Maps DirectP2PSessionRunArgumentSupport CLI input into core calls, keeping argument normalization outside domain services.
import OpenLolaCore

func directP2PSessionRunAllowedArguments() -> Set<String> {
    Set([
        "--media", "--output", "--packets", "--duration-seconds",
        "--role", "--local-peer", "--remote-peer", "--local-host", "--remote-host",
        "--control-port", "--remote-control-port", "--audio-port", "--video-port", "--metrics-port",
        "--channels", "--audio-device-uid", "--input-uid", "--output-uid",
        "--av-profile", "--rx-buffer-profile", "--preview", "--quality-policy",
        "--audio-transport", "--audio-compression", "--video-compression",
        "--aoip-sdp-output", "--aoip-sdp-input",
        "--sample-rate", "--frames", "--sample-format", "--input-channels", "--output-channels",
        "--video-device-id", "--video-width", "--video-height", "--video-pixel-format",
        "--video-frame-rate", "--video-stream-id", "--dscp", "--timeout-seconds",
        "--verdict", "--measured-evidence-kind", "--source-peer-label", "--receiver-peer-label",
        "--route-label", "--packet-capture-path", "--packet-capture-artifact-path",
        "--packet-capture-artifact-captured", "--packet-capture-sha256",
        "--dscp-observation", "--dscp-observed", "--dscp-classification", "--dscp-capture-point",
        "--dscp-artifact-path", "--dscp-artifact-captured", "--dscp-artifact-sha256",
        "--clock-sync-summary", "--clock-source", "--clock-method", "--clock-max-offset-microseconds",
        "--clock-artifact-path", "--clock-artifact-captured", "--clock-artifact-sha256",
        "--raw-video-receive-evidence", "--measured-duration-seconds",
        "--fastest-baseline-report-id", "--fastest-baseline-report-path",
        "--fastest-baseline-comparison-path", "--fastest-baseline-audio-p99-us",
        "--fastest-av-audio-p99-us", "--fastest-audio-latency-equal",
        "--fastest-rx-buffer-equal", "--fastest-loss-jitter-equal",
        "--rx-proof-output", "--auto-evidence-output", "--ready-file"
    ])
}

func directP2PSessionRunPublicArguments() -> Set<String> {
    directP2PSessionRunAllowedArguments().subtracting(["--audio-compression"])
}

/// Options every mode reads: the output, the measured evidence recorded in the report and the audio transport,
/// which a mode without video only takes as `openlola-raw`.
private let directP2PEveryModeArguments: Set<String> = [
    "--media", "--output", "--audio-transport", "--audio-compression", "--auto-evidence-output",
    "--verdict", "--measured-evidence-kind", "--source-peer-label", "--receiver-peer-label",
    "--route-label", "--packet-capture-path", "--packet-capture-artifact-path",
    "--packet-capture-artifact-captured", "--packet-capture-sha256",
    "--dscp-observation", "--dscp-observed", "--dscp-classification", "--dscp-capture-point",
    "--dscp-artifact-path", "--dscp-artifact-captured", "--dscp-artifact-sha256",
    "--clock-sync-summary", "--clock-source", "--clock-method", "--clock-max-offset-microseconds",
    "--clock-artifact-path", "--clock-artifact-captured", "--clock-artifact-sha256",
    "--raw-video-receive-evidence", "--measured-duration-seconds"
]

/// Options that the audio-only session with manual addresses reads and the localhost loopback does not.
private let directP2PManualAddressArguments: Set<String> = [
    "--role", "--local-peer", "--remote-peer", "--local-host", "--remote-host",
    "--control-port", "--remote-control-port", "--audio-port", "--video-port", "--metrics-port",
    "--channels", "--dscp", "--timeout-seconds", "--ready-file"
]

/// Refuses options that the chosen mode would ignore, as the run would be another one than the operator asked for.
/// The audio-video mode reads every option but `--packets`, which `directP2PSessionRunPacketCount` refuses.
func directP2PValidateMediaScopedArguments(
    _ values: [String: String],
    mediaMode: DirectPeerSessionMediaMode
) throws {
    guard mediaMode != .audioVideo else {
        return
    }
    let manual = values["--role"] != nil
    var used = directP2PEveryModeArguments.union(["--packets"])
    if manual {
        used.formUnion(directP2PManualAddressArguments)
    }
    // Measured evidence takes the run duration when it has no duration of its own.
    if directP2PHasMeasuredEvidence(values), values["--measured-duration-seconds"] == nil {
        used.insert("--duration-seconds")
    }
    // A loopback sends without DSCP, but its evidence files record the value that was asked for.
    if values["--auto-evidence-output"] != nil
        || (directP2PHasMeasuredEvidence(values)
            && (values["--dscp-artifact-path"] != nil || values["--dscp-observed"] != nil)) {
        used.insert("--dscp")
    }
    let refused = values.keys.filter { !used.contains($0) }.sorted()
    // An address without --role is the likelier slip than a missing --media, so it is named first.
    guard let ignored = refused.first(where: directP2PManualAddressArguments.contains) ?? refused.first else {
        return
    }
    let mode = manual
        ? "the audio-only session (--role without --media audio-video)"
        : "the localhost loopback (no --role)"
    let need = !manual && directP2PManualAddressArguments.contains(ignored)
        ? "--role initiator|responder"
        : "--media audio-video"
    throw CommandError.invalidArgument("\(ignored) is not used by \(mode); it needs \(need)")
}
