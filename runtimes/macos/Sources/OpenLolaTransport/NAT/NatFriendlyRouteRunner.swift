import OpenLolaSessionDomain
import OpenLolaContracts
// Coordinates NAT traversal execution and its result lifecycle, keeping runtime side effects separate from protocol values and validation policy.
import Darwin
import Dispatch
import Foundation
import OpenLolaEvidenceModels

private enum NatRelayClient {
    /// The relay does not answer, so the registration goes out several times before any media does.
    private static let registrationCopies = 5
    private static let registrationIntervalMicroseconds: UInt64 = 50_000

    static func register(
        socket: Int32,
        configuration: NatFriendlyRouteRunConfiguration,
        relayEndpoint: NatEndpoint,
        debug: inout DebugTrace
    ) throws {
        try connectUdpSocket(socket, host: relayEndpoint.host, port: relayEndpoint.port.bigEndian)
        let request = NatRelayRegistrationRequest(
            sessionID: configuration.sessionID,
            peerID: configuration.peerID
        )
        let data = try JSONEncoder().encode(request)
        var sentCopies = 0
        for copy in 0..<registrationCopies {
            if copy > 0 {
                sleepRouteMicroseconds(registrationIntervalMicroseconds)
            }
            if try sendProbeDatagram(data, socket: socket) == .sent {
                sentCopies += 1
            }
        }
        debug.record(
            event: "nat-relay-fallback-registered",
            fields: ["relayEndpoint": endpointDescription(relayEndpoint), "sentCopies": "\(sentCopies)"]
        )
    }
}

struct NatDirectTraversalResult {
    let succeeded: Bool
    let rttMicroseconds: Double?
    let keepaliveAttempts: Int
}

private struct NatFriendlyRouteAttemptResult {
    let directTraversalResult: NatDirectTraversalResult
    let loopback: UdpPcmLoopbackReport?
    let compatibilityMode: NatFriendlyCompatibilityMode
    let relayUsed: Bool
}

private struct NatFriendlyRouteMetrics {
    let directTraversalRtt: Double?
    let relayFallbackRtt: Double?
    let addedLatency: Double
    let loopbackSucceeded: Bool
}

struct NatTraversalKeepaliveMessage: Codable {
    var magic: String
    var sessionID: String
    var peerID: String
    var sequence: UInt64
    var sentAtNanoseconds: UInt64
    var ackSequence: UInt64?
}

struct NatKeepaliveExchangeState {
    /// Sequence of the latest attempt; an acknowledgement names the attempt it answers.
    var sequence: UInt64
    let timeoutNanoseconds: UInt64
    var attempts = 0
    var lastSend: UInt64 = 0
    /// The latest unanswered attempts, the oldest overwritten first; sequence 0 marks a free slot.
    var outstanding = [(sequence: UInt64, sentAt: UInt64)](repeating: (0, 0), count: 64)
    /// Named in the periodic keepalive, so that the peer learns it was heard.
    var lastPeerSequence: UInt64?
    var sawPeerKeepalive = false
    var rttMicroseconds: Double?

    var nextSequence: UInt64 { sequence &+ 1 }

    mutating func recordKeepaliveSent(at now: UInt64) {
        sequence = nextSequence
        outstanding[attempts % outstanding.count] = (sequence, now)
        attempts += 1
        lastSend = now
    }

    mutating func recordAcknowledgedKeepalive(
        _ message: NatTraversalKeepaliveMessage,
        receivedAt now: UInt64
    ) {
        // Peer uptime is not comparable to this process's monotonic clock.
        guard let acknowledged = message.ackSequence, acknowledged != 0,
              let index = outstanding.firstIndex(where: { $0.sequence == acknowledged }),
              now >= outstanding[index].sentAt else {
            return
        }
        rttMicroseconds = Double(now - outstanding[index].sentAt) / 1_000
        outstanding[index] = (0, 0)
    }
}

/// Runs NatFriendlyRouteRunner while keeping its stateful execution separate from report validation.
public enum NatFriendlyRouteRunner {
    public static func run(
        configuration: NatFriendlyRouteRunConfiguration
    ) throws -> (report: NatFriendlyRouteReport, debugTrace: DebugTrace?) {
        var debug = DebugTrace()
        recordRouteStart(configuration: configuration, debug: &debug)
        let clientResult = try NatRendezvousClient.openRegisteredSocket(
            configuration: NatRendezvousClientConfiguration(
                sessionID: configuration.sessionID,
                peerID: configuration.peerID,
                localEndpoint: NatEndpoint(
                    host: configuration.bindHost,
                    port: configuration.localUdpPort
                ),
                rendezvousEndpoint: NatEndpoint(
                    host: configuration.rendezvousHost,
                    port: configuration.rendezvousPort
                ),
                timeoutSeconds: configuration.durationSeconds
            )
        )
        defer { close(clientResult.socket) }
        let observedEndpoint = clientResult.response?.observedExternalEndpoint
        let peerEndpoint = clientResult.response?.peerEndpoint
        recordRendezvousRegistration(
            clientResult: clientResult,
            observedEndpoint: observedEndpoint,
            peerEndpoint: peerEndpoint,
            debug: &debug
        )
        let attempt = try runRouteAttempt(
            socket: clientResult.socket,
            configuration: configuration,
            localEndpoint: clientResult.localEndpoint,
            peerEndpoint: peerEndpoint,
            debug: &debug
        )
        let report = makeNatFriendlyRouteReport(
            configuration: configuration,
            localEndpoint: clientResult.localEndpoint,
            observedEndpoint: observedEndpoint,
            peerEndpoint: peerEndpoint,
            attempt: attempt
        )
        return (report, configuration.debugOutputPath == nil ? nil : debug)
    }

    private static func recordRouteStart(
        configuration: NatFriendlyRouteRunConfiguration,
        debug: inout DebugTrace
    ) {
        debug.record(
            event: "nat-route-start",
            fields: [
                "role": configuration.role.rawValue,
                "sessionID": configuration.sessionID,
                "peerID": configuration.peerID
            ]
        )
    }

    private static func recordRendezvousRegistration(
        clientResult: NatRegisteredSocket,
        observedEndpoint: NatEndpoint?,
        peerEndpoint: NatEndpoint?,
        debug: inout DebugTrace
    ) {
        debug.record(
            event: "nat-rendezvous-registration",
            fields: [
                "attempts": "\(clientResult.attempts)",
                "observedExternalEndpoint": observedEndpoint.map(endpointDescription) ?? "none",
                "peerEndpoint": peerEndpoint.map(endpointDescription) ?? "none"
            ]
        )
    }

    private static func runRouteAttempt(
        socket: Int32,
        configuration: NatFriendlyRouteRunConfiguration,
        localEndpoint: NatEndpoint,
        peerEndpoint: NatEndpoint?,
        debug: inout DebugTrace
    ) throws -> NatFriendlyRouteAttemptResult {
        let directTraversalResult: NatDirectTraversalResult
        var loopback: UdpPcmLoopbackReport?
        var compatibilityMode = NatFriendlyCompatibilityMode.directTraversal
        var relayUsed = false
        guard let peerEndpoint else {
            return noPeerRouteAttemptResult()
        }
        directTraversalResult = try NatDirectTraversalRunner.establish(
            socket: socket,
            configuration: configuration,
            peerEndpoint: peerEndpoint,
            debug: &debug
        )
        if directTraversalResult.succeeded {
            loopback = try runDirectTraversalLoopback(
                socket: socket,
                configuration: configuration,
                localEndpoint: localEndpoint,
                peerEndpoint: peerEndpoint,
                debug: &debug
            )
        } else if let relayEndpoint = relayEndpoint(from: configuration) {
            loopback = try runRelayFallbackLoopback(
                socket: socket,
                configuration: configuration,
                localEndpoint: localEndpoint,
                peerEndpoint: relayEndpoint,
                debug: &debug
            )
            compatibilityMode = .relayFallback
            relayUsed = true
        }
        return NatFriendlyRouteAttemptResult(
            directTraversalResult: directTraversalResult,
            loopback: loopback,
            compatibilityMode: compatibilityMode,
            relayUsed: relayUsed
        )
    }

    private static func noPeerRouteAttemptResult() -> NatFriendlyRouteAttemptResult {
        NatFriendlyRouteAttemptResult(
            directTraversalResult: NatDirectTraversalResult(
                succeeded: false,
                rttMicroseconds: nil,
                keepaliveAttempts: 0
            ),
            loopback: nil,
            compatibilityMode: .directTraversal,
            relayUsed: false
        )
    }

    private static func runDirectTraversalLoopback(
        socket: Int32,
        configuration: NatFriendlyRouteRunConfiguration,
        localEndpoint: NatEndpoint,
        peerEndpoint: NatEndpoint,
        debug: inout DebugTrace
    ) throws -> UdpPcmLoopbackReport {
        try drainNatTraversalKeepalives(socket: socket, debug: &debug)
        return try runNatRouteLoopback(
            socket: socket,
            configuration: configuration,
            localEndpoint: localEndpoint,
            peerEndpoint: peerEndpoint,
            debug: &debug
        )
    }

    private static func runRelayFallbackLoopback(
        socket: Int32,
        configuration: NatFriendlyRouteRunConfiguration,
        localEndpoint: NatEndpoint,
        peerEndpoint: NatEndpoint,
        debug: inout DebugTrace
    ) throws -> UdpPcmLoopbackReport {
        debug.record(
            event: "nat-relay-fallback-start",
            fields: ["relayEndpoint": endpointDescription(peerEndpoint)]
        )
        try NatRelayClient.register(
            socket: socket,
            configuration: configuration,
            relayEndpoint: peerEndpoint,
            debug: &debug
        )
        var loopback = try runNatRouteLoopback(
            socket: socket,
            configuration: configuration,
            localEndpoint: localEndpoint,
            peerEndpoint: peerEndpoint,
            debug: &debug
        )
        loopback.notes += " Measured through the self-hosted UDP relay fallback. " +
            "This is compatibility evidence only."
        return loopback
    }

    private static func runNatRouteLoopback(
        socket: Int32,
        configuration: NatFriendlyRouteRunConfiguration,
        localEndpoint: NatEndpoint,
        peerEndpoint: NatEndpoint,
        debug: inout DebugTrace
    ) throws -> UdpPcmLoopbackReport {
        let loopbackConfiguration = makeNatLoopbackConfiguration(
            configuration: configuration,
            localEndpoint: localEndpoint,
            peerEndpoint: peerEndpoint
        )
        if configuration.role == .sender {
            sleepRouteMicroseconds(200_000)
        }
        return try UdpPcmLoopbackEstablishedSocketRunner.run(
            socket: socket,
            configuration: loopbackConfiguration,
            debug: &debug
        )
    }

    private static func makeNatFriendlyRouteReport(
        configuration: NatFriendlyRouteRunConfiguration,
        localEndpoint: NatEndpoint,
        observedEndpoint: NatEndpoint?,
        peerEndpoint: NatEndpoint?,
        attempt: NatFriendlyRouteAttemptResult
    ) -> NatFriendlyRouteReport {
        let routeMetrics = natFriendlyRouteMetrics(
            configuration: configuration,
            attempt: attempt
        )
        var input = NatFriendlyRouteReportInput()
        input.id = "nat-friendly-route-\(configuration.peerID)-\(Int(Date().timeIntervalSince1970))"
        input.capturedAt = currentNatTimestamp()
        input.sessionID = configuration.sessionID
        input.peerID = configuration.peerID
        input.role = configuration.role
        input.rendezvousEndpoint = NatEndpoint(
            host: configuration.rendezvousHost,
            port: configuration.rendezvousPort
        )
        input.localEndpoint = localEndpoint
        input.compatibilityMode = attempt.compatibilityMode
        input.rawP2PPreferred = true
        input.traversal = NatTraversalEvidence(
            observedExternalEndpoint: observedEndpoint,
            peerEndpoint: peerEndpoint,
            directCandidateDiscovered: peerEndpoint != nil,
            directTraversalSucceeded: attempt.directTraversalResult.succeeded && routeMetrics.loopbackSucceeded,
            relayUsed: attempt.relayUsed,
            keepaliveIntervalMilliseconds: configuration.keepaliveIntervalMilliseconds,
            directTraversalRttMicroseconds: routeMetrics.directTraversalRtt,
            relayFallbackRttMicroseconds: routeMetrics.relayFallbackRtt,
            rawRouteRttMicroseconds: configuration.rawRouteRttMicroseconds,
            addedLatencyMicroseconds: routeMetrics.addedLatency
        )
        input.loopback = attempt.loopback
        input.verdict = .partial
        input.notes = attempt.compatibilityMode == .relayFallback
            ? "NAT-friendly relay fallback after failed direct traversal. Relay evidence is " +
            "compatibility-only; raw direct P2P remains fastest-path default."
            : "NAT-friendly direct traversal handoff. Raw direct P2P remains fastest-path " +
            "default unless measured evidence promotes path."
        return NatFriendlyRouteReport(input)
    }
}

private func natFriendlyRouteMetrics(
    configuration: NatFriendlyRouteRunConfiguration,
    attempt: NatFriendlyRouteAttemptResult
) -> NatFriendlyRouteMetrics {
    let activeRouteRtt = attempt.loopback?.metrics.rtt.p50Microseconds
        ?? attempt.directTraversalResult.rttMicroseconds
    let directTraversalRtt = attempt.relayUsed
        ? attempt.directTraversalResult.rttMicroseconds
        : activeRouteRtt
    return NatFriendlyRouteMetrics(
        directTraversalRtt: directTraversalRtt,
        relayFallbackRtt: attempt.relayUsed ? attempt.loopback?.metrics.rtt.p50Microseconds : nil,
        addedLatency: addedLatencyMicroseconds(
            directTraversalRtt: activeRouteRtt,
            rawRouteRtt: configuration.rawRouteRttMicroseconds
        ),
        loopbackSucceeded: attempt.loopback.map(loopbackPathSucceeded) ?? false
    )
}

private func loopbackPathSucceeded(_ report: UdpPcmLoopbackReport) -> Bool {
    report.metrics.byteExactEcho && report.metrics.packetsEchoed > 0
}
