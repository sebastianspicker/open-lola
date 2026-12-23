import OpenLolaSessionDomain
import OpenLolaTransport
// Carries the control messages of one peer's session setup over UDP: repeats its own while it waits for the
// peer, and answers the peer's repeats.
import Dispatch
import Foundation

struct DirectPeerSetupTiming: Sendable {
    /// Long enough that a healthy setup sends nothing twice: a peer of an earlier release ends on a repeat.
    var firstRepeatNanoseconds: UInt64 = 1_000_000_000
    var repeatNanoseconds: UInt64 = 250_000_000
    /// The shortest time between two answers to repeats of one message.
    var answerSpacingNanoseconds: UInt64 = 100_000_000
    var rejectionSpacingNanoseconds: UInt64 = 50_000_000
}

#if DEBUG
/// Shortens the setup intervals, so that tests of lost messages do not wait for the real ones.
enum DirectPeerSetupTimingTesting {
    nonisolated(unsafe) static var timing: DirectPeerSetupTiming?
}
#endif

/// The setup of one peer, from its hello or the peer's until the peer's media start.
///
/// Only the responder answers repeats. The initiator repeats on its own timer and never sends because of a
/// repeat, so two peers cannot keep each other sending.
struct DirectPeerSetupExchange {
    /// Messages of a later step that can overtake the awaited one; they are held until their turn.
    private static let earlyTypes: [SessionControlMessageType: Set<SessionControlMessageType>] = [
        .hello: [.capabilities],
        .sessionAccept: [.audioMetadata, .mediaStart],
        .audioMetadata: [.mediaStart]
    ]

    private let control: DirectPeerSessionControlSocket
    private let remote: SessionNetworkEndpoint
    private let role: DirectPeerSessionManualRole
    private let timing: DirectPeerSetupTiming
    /// Own messages the peer may still lack, in the order sent.
    private var outstanding: [Data] = []
    private var outstandingType: SessionControlMessageType?
    private var transmissions = 0
    /// Why the system last refused an own message, for the timeout text.
    private var lastRefusal: String?
    private var nextRepeatNanoseconds: UInt64 = 0
    private var sent: [SessionControlMessageType: Data] = [:]
    private var accepted: [SessionControlMessageType: Data] = [:]
    private var answeredNanoseconds: [SessionControlMessageType: UInt64] = [:]
    private var early: [SessionControlMessageType: (message: SessionControlMessage, data: Data)] = [:]

    init(
        control: DirectPeerSessionControlSocket,
        remote: SessionNetworkEndpoint,
        role: DirectPeerSessionManualRole,
        timing: DirectPeerSetupTiming? = nil
    ) {
        self.control = control
        self.remote = remote
        self.role = role
        #if DEBUG
        self.timing = timing ?? DirectPeerSetupTimingTesting.timing ?? DirectPeerSetupTiming()
        #else
        self.timing = timing ?? DirectPeerSetupTiming()
        #endif
    }

    /// Sends the messages of the next step. With `keepingEarlier` the peer may still lack the previous ones too.
    mutating func send(_ messages: [SessionControlMessage], keepingEarlier: Bool = false) throws {
        if !keepingEarlier {
            outstanding = []
        }
        var allSent = true
        for message in messages {
            let data = try DirectPeerSessionControlSocket.datagram(for: message)
            sent[message.type] = data
            outstanding.append(data)
            outstandingType = message.type
            // A peer that is still off or starting is no reason to end: the message counts as lost.
            allSent = try offer(data) && allSent
        }
        transmissions = 1
        // What reached nobody can be repeated early without disturbing a peer of an earlier release.
        let wait = allSent ? timing.firstRepeatNanoseconds : timing.repeatNanoseconds
        nextRepeatNanoseconds = DispatchTime.now().uptimeNanoseconds &+ wait
    }

    private mutating func offer(_ data: Data) throws -> Bool {
        switch try control.offer(datagram: data, to: remote) {
        case .sent:
            return true
        case .wouldBlock:
            lastRefusal = "the send buffer was full"
        case .dropped(let code):
            lastRefusal = String(cString: strerror(code))
        }
        return false
    }

    /// Waits for the peer's message of `expected` type and hands it to `apply`. What belongs to another attempt
    /// or step is counted and left out: a side that was started again must not end on the other's repeats.
    mutating func receive(
        _ expected: SessionControlMessageType,
        label: String,
        runner: inout PeerSessionRunner,
        apply: (inout PeerSessionRunner, SessionControlMessage) throws -> Void = { try $0.receiveControlMessages([$1]) }
    ) throws {
        if let held = early.removeValue(forKey: expected) {
            try apply(&runner, held.message)
            accepted[expected] = held.data
            return
        }
        // Monotonic, and set once: neither repeats of this side nor of the peer extend it.
        let deadline = DispatchTime.now().uptimeNanoseconds &+ control.receiveTimeoutNanoseconds
        while DispatchTime.now().uptimeNanoseconds < deadline {
            repeatIfDue()
            if expected == .mediaStart, runner.notePeerMediaArrival() {
                return
            }
            guard let data = try control.receiveDatagramIfAvailable(expectedSource: remote) else {
                try control.waitForDatagram(until: deadline)
                continue
            }
            guard !handledRepeat(data), let message = control.decode(data) else {
                continue
            }
            if message.type == .sessionReject, role == .initiator, let rejection = message.rejection {
                // Once the session is accepted, a rejection is a stray one.
                guard accepted[.sessionAccept] == nil else { continue }
                throw DirectPeerSessionRejectedError(peerReason: rejection.reason)
            }
            if Self.earlyTypes[expected]?.contains(message.type) == true {
                early[message.type] = (message, data)
                continue
            }
            if let reason = runner.fatalPeerError(message) {
                throw DirectPeerSessionPeerFailedError(peerReason: reason)
            }
            if expected == .sessionPropose, try runner.acceptsRestartedPeer(message) {
                accepted[message.type] = data
                answer(message.type)
                continue
            }
            guard fits(message.type, awaiting: expected), !runner.belongsToAnotherSession(message) else {
                control.noteUnusedMessage()
                continue
            }
            try apply(&runner, message)
            accepted[message.type] = data
            if message.type != .audioMetadata || expected == .audioMetadata {
                return
            }
        }
        throw DirectPeerSessionSocketRunnerError.timedOutWaitingForControlMessage(timeoutDescription(label))
    }

    /// Tells the peer why this side refuses, three times because any one datagram can be lost.
    func reject(_ reason: String) {
        let message = SessionControlMessage.sessionReject(SessionRejection(reason: reason, recoverable: false))
        guard let data = try? DirectPeerSessionControlSocket.datagram(for: message) else {
            return
        }
        for attempt in 0..<3 {
            if attempt > 0 {
                Thread.sleep(forTimeInterval: Double(timing.rejectionSpacingNanoseconds) / 1_000_000_000)
            }
            // The caller ends with its own error; a peer that is gone must not replace it.
            try? control.send(datagram: data, to: remote)
        }
    }

    private mutating func repeatIfDue() {
        let now = DispatchTime.now().uptimeNanoseconds
        guard !outstanding.isEmpty, now >= nextRepeatNanoseconds else {
            return
        }
        for data in outstanding {
            // A network that is briefly away is what the repeat is for; the next one follows.
            _ = try? offer(data)
        }
        transmissions += 1
        nextRepeatNanoseconds = now &+ timing.repeatNanoseconds
    }

    /// True for bytes already accepted from the peer: they never reach the state machine again.
    private mutating func handledRepeat(_ data: Data) -> Bool {
        guard let type = accepted.first(where: { $0.value == data })?.key else {
            return false
        }
        // The hello and capabilities carry no session, so after the proposal only another attempt repeats them.
        let isOver = (type == .hello || type == .capabilities) && accepted[.sessionPropose] != nil
        if role == .responder, !isOver {
            answer(type)
        }
        return true
    }

    /// Sends the responder's counterpart of a repeated message again, at a bounded rate.
    private mutating func answer(_ type: SessionControlMessageType) {
        guard let answer = sent[type == .sessionPropose ? .sessionAccept : type] else {
            return
        }
        let now = DispatchTime.now().uptimeNanoseconds
        if let last = answeredNanoseconds[type], now &- last < timing.answerSpacingNanoseconds {
            return
        }
        answeredNanoseconds[type] = now
        _ = try? offer(answer)
    }

    /// While a side waits for the media start, the peer may also send its metadata again, pause or stop. The last
    /// two end the wait; the media loop then ends the run.
    private func fits(_ type: SessionControlMessageType, awaiting expected: SessionControlMessageType) -> Bool {
        type == expected || (expected == .mediaStart && [.audioMetadata, .mediaPause, .shutdown].contains(type))
    }

    private func timeoutDescription(_ label: String) -> String {
        let own = outstandingType.map { "own \($0.rawValue) sent \(transmissions) times" } ?? "nothing sent yet"
        let refusal = lastRefusal.map { ", last refused send: \($0)" } ?? ""
        return "\(label) (\(own)\(refusal), dropped datagrams: \(control.droppedDatagrams))"
    }
}

extension PeerSessionRunner {
    /// The text of an error with which the peer ended this session; nil for anything else.
    func fatalPeerError(_ message: SessionControlMessage) -> String? {
        guard message.type == .error, let error = message.error, error.fatal,
              acceptedConfiguration != nil, acceptsErrorMessage(error) else {
            return nil
        }
        return error.message
    }

    /// True for a message that names a session other than the proposed or accepted one.
    func belongsToAnotherSession(_ message: SessionControlMessage) -> Bool {
        guard let own = acceptedConfiguration?.sessionID ?? lastSentSessionProposal()?.sessionID,
              let named = message.configuration?.sessionID ?? message.mediaCommand?.sessionID else {
            return false
        }
        return named != own
    }

    /// A proposer that was started again introduces itself anew; its proposal is judged by what it says now.
    mutating func acceptsRestartedPeer(_ message: SessionControlMessage) throws -> Bool {
        do {
            switch message.type {
            case .hello:
                remoteHelloPeer = try validatedHelloPeer(message)
            case .capabilities:
                remoteCapabilities = try validatedPeerCapabilities(message)
            default:
                return false
            }
            return true
        } catch PeerSessionRunnerError.unsupportedControlMessage {
            return false
        }
    }

    /// A peer sends media only after its setup, so its media stands in for a media start that was lost.
    mutating func notePeerMediaArrival() -> Bool {
        guard state == .mediaStarting, audioTransport?.hasDatagramFromConnectedPeer() == true else {
            return false
        }
        peerMediaStarted = true
        state = .running
        return true
    }
}
