// Lists what follows each command name, for the --help of the commands without a help text of their own.
import Foundation

public extension CLICommandCatalog {
    /// Usage of a command that has no detailed help, or nil for a name the catalog does not list.
    static func commandUsageText(for name: String) -> String? {
        guard let group = groups.first(where: { $0.names.contains(name) }),
              let summary = argumentSummary(for: name) else {
            return nil
        }
        var lines = ["Usage: open-lola \(name) \(summary.arguments)".trimmingCharacters(in: .whitespaces)]
        if let description = group.descriptions[name] ?? commandRemarks[name] {
            lines.append(description)
        }
        if summary.options.isEmpty {
            if summary.arguments.isEmpty {
                lines.append("Takes no arguments.")
            }
        } else {
            lines.append("")
            lines.append("Options:")
            lines += stride(from: 0, to: summary.options.count, by: 4).map {
                "  " + summary.options[$0..<min($0 + 4, summary.options.count)].joined(separator: " ")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// The arguments line of a command and, for a command with `--option value` pairs, the options it takes.
    static func argumentSummary(for name: String) -> (arguments: String, options: [String])? {
        if let options = commandOptions[name] {
            return ("--option <value> ...", options.split(separator: " ").map(String.init))
        }
        if let arguments = commandPositionalArguments[name] {
            return (arguments, [])
        }
        if name.hasPrefix("validate-") {
            return ("<report.json>", [])
        }
        let takesNothing = name.hasSuffix("-smoke")
            || ["device-inventory", "native-app-shell-surface-probe", "session-capabilities"].contains(name)
        return takesNothing ? ("", []) : nil
    }
}

/// What the list of options does not show.
private let commandRemarks: [String: String] = [
    "drift-plc-run": "--duration-seconds may be left out: the duration comes from the route report.",
    "hardware-validation-run": "--duration-seconds may be left out: the duration comes from the field-run report."
]

private let commandPositionalArguments: [String: String] = [
    "direct-p2p-localhost-smoke": "[--output <path>]",
    "external-connector-report-run": "--output <path>",
    "latency-profile-benchmark-synthetic-smoke": "[--output <path>]",
    "lola-capture-decode": "--input <capture> --output <report.json>",
    "lola-media-report-run": "--output <path>",
    "udp-pcm-receive-once": "<port>",
    "udp-pcm-send-once": "<host> <port>",
    "validate-udp-pcm-loopback-session": "<report.json> <report.json>",
    "validate-udp-pcm-packet": "<packet-file>",
    "video-capture-inventory": "[--output <path>]"
]

private let nmpPlanOptions = "--local-host --remote-host --output --run-dir --connectors --ultragrid-executable "
    + "--jacktrip-executable --jacktrip-video-executable --media --control-transport --duration-seconds --channels "
    + "--sample-rate --frames --video-width --video-height --video-fps --video-bpp --audio-capture --audio-playback "
    + "--video-capture --video-display --session-id --media-packets"

private let commandOptions: [String: String] = [
    "atem-readonly-probe": "--host --port --timeout-milliseconds --poll-interval-milliseconds --network-interface "
        + "--same-network-as-audio --output",
    "audio-loopback-run": "--input-uid --output-uid --sample-rate --frames --channels --sample-format "
        + "--input-channels --output-channels --preallocated-blocks --mtu --max-fragments --metadata-revision "
        + "--latency-profile --rx-buffer-profile --experimental-8-frame --acknowledge-latency-warning "
        + "--duration-seconds --output",
    "direct-p2p-mesh-runtime-localhost-smoke": "--output --peers --packets",
    "direct-p2p-mesh-topology-synthetic-smoke": "--output --peers",
    "drift-plc-run": "--route-report --duration-seconds --policy --artifact-assessment-completed --artifact-notes "
        + "--output",
    "e2e-benchmark-run": "--audio-benchmark --integrated-av --video-transport --performance-audit "
        + "--duration-seconds --source-session --receiver-session --output",
    "external-connector-connection-plan-run": "--connector --local-host --remote-host --output --run-dir --media "
        + "--control-transport --duration-seconds --channels --sample-rate --frames --control-port --audio-port "
        + "--video-port --video-width --video-height --video-fps --video-bpp --executable --video-executable "
        + "--audio-capture --audio-playback --video-capture --video-display --session-id --media-packets "
        + "--jacktrip-audio-backend "
        + "--jacktrip-topology --jacktrip-topology-role --jacktrip-hub-patch --jacktrip-hub-tcp-handshake "
        + "--jacktrip-remote-client-name --ultragrid-topology --ultragrid-fec",
    "external-connector-executable-preflight-run": "--output --connector --media --ultragrid-executable "
        + "--jacktrip-executable",
    "external-connector-nmp-endpoint-run": "--plan --output --side --dry-run --preflight",
    "external-connector-nmp-plan-run": nmpPlanOptions,
    "external-connector-nmp-preflight-run": "--plan --output",
    "external-connector-nmp-workflow-run": nmpPlanOptions + " --side --dry-run",
    "faster-than-lola-closure-run": "--claim-scope --f01-report --f02-report --f03-report --f04-report "
        + "--f05-report --f06-report --f07-report --f08-report --f09-report --output",
    "field-readiness-run": "--integrated-report --duration-seconds --app-bundle --output-dir",
    "field-runtime-proof-run": "--integrated-report --app-report --recording-report --packaging-report --output",
    "hardware-validation-run": "--reference-rig --rme-fastest-audio --video-capture --atem-control --lighting-gate "
        + "--integrated-profile --field-run-report --duration-seconds --output",
    "integrated-av-run": "--audio-baseline --video-capture --video-transport --video-preview --osc-control "
        + "--atem-readonly --duration-seconds --video-transport-report --output",
    "integrated-profile-run": "--fastest-audio --integrated-av --lighting-control --audio-only --audio-video "
        + "--audio-control --audio-video-control --fastest-audio-report --integrated-av-report "
        + "--lighting-control-report --output",
    "lighting-gate-run": "--audio-baseline --osc-cue-report --protocol --interop-target --universe --network-mode "
        + "--destination --port --isolated-network --explicitly-armed --capture-tool --capture-point "
        + "--duration-seconds --output",
    "lola-packet-fixture-run": "--output --capture-output --local-host --peer --media --channels --sample-rate "
        + "--frames --video-width --video-height --video-bpp --packets",
    "lola-raw-link-rx-run": "--interface --local-ip --peer --output --dry-run --max-frames --frames --media "
        + "--channels --timeout-seconds",
    "lola-raw-link-tx-run": "--interface --source-ip --peer --source-mac --destination-mac --output --dry-run "
        + "--packets --media --channels --sample-rate --frames --video-width --video-height --video-bpp",
    "lola-udp-media-rx-run": "--local-host --peer --output --dry-run --packets --media --audio-port --video-port "
        + "--channels --video-width --video-height --video-bpp --timeout-seconds",
    "lola-udp-media-tx-run": "--local-host --peer --output --dry-run --packets --media --audio-port --video-port "
        + "--channels --frames --video-width --video-height --video-bpp",
    "madi-full-duplex-run": "--session-id --local-peer --remote-peer --local-host --remote-host --port "
        + "--remote-port --sample-rate --frames --channels --sample-format --rx-buffer-profile --duration-packets "
        + "--input-uid --output-uid --drift-frames-per-packet --local-stream-id --remote-stream-id --receiver-mix "
        + "--peer-timeout --output",
    "nat-friendly-route-run": "--role --bind-host --peer-id --rendezvous-host --rendezvous-port --relay-host "
        + "--relay-port --session-id --port --duration-seconds --keepalive-interval-ms --raw-rtt-microseconds "
        + "--output --debug-output",
    "nat-relay-run": "--bind-host --port --session-id --expected-peers --timeout-seconds --output",
    "nat-rendezvous-forwarder-run": "--bind-host --rendezvous-port --forwarder-port --session-id --expected-peers "
        + "--timeout-seconds --output",
    "nat-rendezvous-run": "--bind-host --port --session-id --mode --expected-peers --timeout-seconds --output",
    "native-app-runtime-smoke": "--headless-report --output",
    "network-diagnostics-run": "--peer --ping-count --max-hops --output",
    "open-source-release-readiness-run": "--output",
    "osc-cue-external-run": "--audio-baseline --port --count --first-external-peer --external-host "
        + "--external-port --external-available --external-unavailable-reason --output",
    "osc-cue-run": "--peer --port --count --output",
    "packaging-field-run": "--integrated-report --app-report --recording-report --app-bundle --output-dir --report",
    "recording-session-run": "--integrated-baseline --duration-seconds --output-dir --report --record-audio "
        + "--audio-input-uid --sample-rate --frames --channels --input-channels --sample-format --record-video "
        + "--video-device-id --stream-id --frame-rate --queue-depth",
    "release-hardening-run": "--output",
    "rx-buffer-benchmark-run": "--output --packets",
    "udp-pcm-loopback-run": "--session-id --role --bind-host --peer --port --sample-rate --frames --channels "
        + "--duration-seconds --output --dscp --diagnostics --debug-output",
    "video-capture-run": "--device-id --stream-id --duration-seconds --queue-depth --frame-rate "
        + "--baseline-callback-p99-us --video-callback-p99-us --baseline-callback-max-us --video-callback-max-us "
        + "--baseline-playout-target-frames --video-playout-target-frames --audio-underruns --hidden-audio-impact "
        + "--audio-baseline-report-id --production-hardware --production-model --production-manufacturer "
        + "--production-connection --desktop-video-sdk-status --desktop-video-sdk-notes --verdict --output",
    "video-transport-run": "--mode --stream-id --stream-count --visible-streams --source-role --peer --port "
        + "--duration-seconds --output --width --height --pixel-format --frame-rate --queue-depth "
        + "--max-packet-bytes --route-kind --packet-capture-point"
]
