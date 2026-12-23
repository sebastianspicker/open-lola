// Answers --help for every command before any command runs, so that asking for help opens and writes nothing.
import OpenLolaCore

/// Commands with a help text of their own; every other command is described from the catalog.
private let detailedCommandUsage: [String: @Sendable () -> Void] = [
    "direct-p2p-session-run": printDirectP2PSessionRunUsage,
    "direct-p2p-two-peer-local-run": printDirectP2PTwoPeerLocalRunUsage,
    "direct-p2p-two-peer-plan-run": printDirectP2PTwoPeerPlanRunUsage,
    "direct-p2p-two-peer-prototype-report": { printDirectP2PTwoPeerPrototypeReportUsage() },
    "direct-p2p-two-peer-report": {
        printDirectP2PTwoPeerPrototypeReportUsage(commandName: "direct-p2p-two-peer-report")
    },
    "external-connector-session-run": printExternalConnectorSessionRunUsage,
    "mac-to-mac-connection-preflight-run": printMacToMacConnectionPreflightRunUsage,
    "udp-pcm-route-run": printUdpPcmRouteRunUsage,
    "verify-direct-p2p-session-evidence-bundle": {
        print("Usage: open-lola verify-direct-p2p-session-evidence-bundle <report.json> <bundle-root>")
    }
]

/// The detailed commands that have also taken the word `help` in place of `--help`.
private let commandsTakingHelpWord: Set<String> = [
    "direct-p2p-session-run", "direct-p2p-two-peer-local-run", "direct-p2p-two-peer-plan-run",
    "direct-p2p-two-peer-prototype-report", "direct-p2p-two-peer-report", "external-connector-session-run",
    "mac-to-mac-connection-preflight-run"
]

/// Prints the help for `<command> --help`, `<command> -h` or `help <command>`; false for any other command line.
func printCommandHelpIfRequested(_ arguments: [String]) -> Bool {
    guard arguments.count == 2 else {
        return false
    }
    let name: String
    if arguments[0] == "help" {
        name = arguments[1]
    } else if ["--help", "-h"].contains(arguments[1])
        || arguments[1] == "help" && commandsTakingHelpWord.contains(arguments[0]) {
        name = arguments[0]
    } else {
        return false
    }
    if let printDetailedUsage = detailedCommandUsage[name] {
        printDetailedUsage()
    } else if let usage = CLICommandCatalog.commandUsageText(for: name) {
        print(usage)
    } else {
        return false
    }
    return true
}
