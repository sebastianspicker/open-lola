import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Shares the one signal that ends a connector session early: an operator stop or the peer's own end.
import Foundation

/// Longest a cancellable media receive waits on its sockets before it checks
/// the cancellation flag again.
let lolaSessionCancellationPollSeconds: TimeInterval = 0.05

/// The reason of a session that SIGINT or SIGTERM ended.
public let externalConnectorOperatorStopReason = "stopped by operator"

/// Thrown out of a wait that an operator stop or the peer ended; the loop around it ends as it does at its deadline.
struct ExternalConnectorSessionStopped: Error, CustomStringConvertible {
    var description: String { externalConnectorOperatorStopReason }
}

/// Every wait, media loop and child process of a connector session polls one of these;
/// every access goes through `lock`.
public final class LoLaSessionCancellation: @unchecked Sendable {
    private let parent: LoLaSessionCancellation?
    private let lock = NSLock()
    private var storedReason: String?
    private var storedPeerMessage: String?

    public init() {
        parent = nil
    }

    private init(parent: LoLaSessionCancellation) {
        self.parent = parent
    }

    /// A cancellation for one session: it also ends when this one ends, and ending it leaves this one alone.
    func makeChild() -> LoLaSessionCancellation {
        LoLaSessionCancellation(parent: self)
    }

    public var isCancelled: Bool { reason != nil }

    public var reason: String? {
        lock.lock()
        defer { lock.unlock() }
        return storedReason ?? parent?.reason
    }

    /// The validated control message that ended the session, for the report.
    var peerMessage: String? {
        lock.lock()
        defer { lock.unlock() }
        return storedPeerMessage
    }

    /// The first cancellation wins; later calls keep the original reason.
    public func cancel(reason: String) {
        cancel(reason: reason, peerMessage: nil)
    }

    func cancel(reason: String, peerMessage: String?) {
        lock.lock()
        defer { lock.unlock() }
        guard storedReason == nil, parent?.isCancelled != true else { return }
        storedReason = reason
        storedPeerMessage = peerMessage
    }
}

/// `deadline` to wait for, cut into slices so that a stop ends the wait; nil once the session is stopped.
func externalConnectorWaitSlice(
    until deadline: DispatchTime,
    cancellation: LoLaSessionCancellation?
) -> DispatchTime? {
    guard let cancellation else { return deadline }
    return cancellation.isCancelled ? nil : loLaCancellationWaitDeadline(deadline)
}

/// Cancels the session when the pinned peer sends `/MESG_DISCONNECT` from its
/// control port with the negotiated SRCIP/DSTIP/SID. Returns true when the
/// datagram ended the session.
func lolaRetryResponderHandlePeerDisconnect(
    configuration: ExternalConnectorSessionConfiguration,
    message: String,
    parsed: (name: String, fields: [String: String]),
    senderHost: String,
    senderPort: UInt16,
    terminalSession: LoLaControlTerminalSession?
) -> Bool {
    // Both peers use the same control port, and the Rust station pins the
    // full source address; a datagram from any other port is not the peer.
    guard parsed.name == "/MESG_DISCONNECT", let terminalSession,
          senderPort == configuration.controlPort else {
        return false
    }
    let mismatch = lolaIncomingHandshakeFailure(
        context: LoLaHandshakeValidationFailureContext(
            sentMessages: [],
            receivedMessages: [message],
            opaqueControlDatagrams: [],
            bytesTransferred: message.utf8.count,
            parsedMessageName: parsed.name,
            fields: parsed.fields,
            message: message
        ),
        expectedName: "/MESG_DISCONNECT",
        localHost: configuration.localHost,
        requiresMediaFields: false,
        senderHost: senderHost,
        peer: configuration.peer
    )
    guard mismatch == nil,
          lolaIPv4AddressMatches(parsed.fields["SRCIP"], expected: terminalSession.destinationIP),
          parsed.fields["SID"] == String(terminalSession.sessionID) else {
        return false
    }
    terminalSession.cancellation.cancel(reason: "peer disconnected", peerMessage: message)
    return true
}

/// Bounds capture readiness and sleep waits so all media workers observe peer shutdown.
func loLaCancellationWaitDeadline(_ deadline: DispatchTime) -> DispatchTime {
    let poll = DispatchTime.now() + lolaSessionCancellationPollSeconds
    return DispatchTime(uptimeNanoseconds: min(deadline.uptimeNanoseconds, poll.uptimeNanoseconds))
}

func loLaCancellableMediaSleepUntil(_ deadline: DispatchTime, cancellation: LoLaSessionCancellation) {
    while !cancellation.isCancelled, DispatchTime.now().uptimeNanoseconds < deadline.uptimeNanoseconds {
        loLaUdpMediaSleepUntil(loLaCancellationWaitDeadline(deadline))
    }
}
