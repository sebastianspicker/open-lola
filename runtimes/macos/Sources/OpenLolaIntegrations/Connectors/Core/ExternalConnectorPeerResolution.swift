// Turns the peer of a native connector session into one IPv4 address, once, before anything is opened.
import Darwin
import Dispatch
import Foundation

/// The IPv4 address of `peer`; an empty peer stays empty. A numeric address is not looked up.
func resolvedExternalConnectorPeer(_ peer: String) throws -> String {
    guard !peer.isEmpty else { return peer }
    var hints = addrinfo()
    hints.ai_family = AF_INET
    hints.ai_socktype = SOCK_DGRAM
    var found: UnsafeMutablePointer<addrinfo>?
    let status = getaddrinfo(peer, nil, &hints, &found)
    defer { if let found { freeaddrinfo(found) } }
    var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
    guard status == 0, let address = found?.pointee,
          getnameinfo(
              address.ai_addr, address.ai_addrlen, &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST
          ) == 0 else {
        throw ExternalConnectorSessionError.invalidProcessArgument("peer", "\(peer) has no IPv4 address")
    }
    return String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
}

private final class ExternalConnectorPeerLookup: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Result<String, Error>?

    var result: Result<String, Error>? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// `configuration` with its peer resolved; a dry run resolves nothing. A stop ends the wait for a slow
/// name server.
func resolvingExternalConnectorPeer(
    _ configuration: ExternalConnectorSessionConfiguration,
    cancellation: LoLaSessionCancellation
) throws -> ExternalConnectorSessionConfiguration {
    guard !configuration.dryRun, !configuration.peer.isEmpty else { return configuration }
    let lookup = ExternalConnectorPeerLookup()
    let finished = DispatchGroup()
    let peer = configuration.peer
    DispatchQueue.global(qos: .userInitiated).async(group: finished) {
        lookup.result = Result { try resolvedExternalConnectorPeer(peer) }
    }
    while finished.wait(timeout: .now() + lolaSessionCancellationPollSeconds) != .success {
        if cancellation.isCancelled { throw ExternalConnectorSessionStopped() }
    }
    var resolved = configuration
    resolved.peer = try lookup.result?.get() ?? peer
    return resolved
}

/// The report of a native session that ended while its peer was still a name.
func makeUnresolvedPeerReport(
    configuration: ExternalConnectorSessionConfiguration,
    capturedAt: String,
    plan: ExternalConnectorLaunchPlan,
    error: Error,
    stopReason: String?
) -> ExternalConnectorSessionReport {
    let runtimeError = error is ExternalConnectorSessionStopped ? nil : String(describing: error)
    var input = ExternalConnectorSessionReportInput(
        id: "external-connector-\(configuration.connector.rawValue)-\(configuration.role.rawValue)-native-no-peer",
        capturedAt: capturedAt,
        connector: configuration.connector,
        role: configuration.role,
        dryRun: false,
        plan: plan,
        verdict: runtimeError == nil ? .partial : .fail,
        notes: "The session ended before anything was opened: the peer had no IPv4 address yet."
    )
    input.runtimeError = runtimeError
    input.outcome = .from(runtimeError: runtimeError, stopReason: stopReason)
    return ExternalConnectorSessionReport(input)
}
