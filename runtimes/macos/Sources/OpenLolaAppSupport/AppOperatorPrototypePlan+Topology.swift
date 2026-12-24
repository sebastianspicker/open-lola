// Topology peer/host labels derived from the operator prototype plan.
import OpenLolaCore

extension AppOperatorPrototypePlan {
    var topologyLocalPeer: String {
        switch sessionMode {
        case .directMacPeer:
            return macA?.peerID ?? "This Mac"
        case .windowsLoLa:
            return "This Mac"
        case .jackTrip, .ultraGrid:
            return "This Mac"
        }
    }

    var topologyRemotePeer: String {
        switch sessionMode {
        case .directMacPeer:
            return macB?.peerID ?? "Second end"
        case .windowsLoLa:
            return "Windows LoLa"
        case .jackTrip, .ultraGrid:
            return "\(sessionMode.displayName)"
        }
    }

    var topologyLocalHost: String {
        switch sessionMode {
        case .directMacPeer:
            return macA?.host ?? windowsLoLaFields.localHost
        case .windowsLoLa:
            return windowsLoLaFields.localHost
        case .jackTrip, .ultraGrid:
            return externalConnectorFields.localHost
        }
    }

    var topologyRemoteHost: String {
        switch sessionMode {
        case .directMacPeer:
            return macB?.host ?? windowsLoLaFields.windowsHost
        case .windowsLoLa:
            return windowsLoLaFields.windowsHost
        case .jackTrip, .ultraGrid:
            return externalConnectorFields.peerHost
        }
    }
}
