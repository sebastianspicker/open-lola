import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Runs LoLa control retries and records each request, response, timeout, and opaque datagram.
import Darwin
import Dispatch
import Foundation
import OpenLolaSessionDomain

let lolaControlDatagramByteCount = 1024

/// Records the evidence and outcome for LoLa control retry responder report.
public struct LoLaControlRetryResponderReport: Codable, Equatable, Sendable {
    public var started: Bool
    public var localHost: String
    public var controlPort: UInt16
    public var timeoutSeconds: Int
    public var runtimeError: String?
    /// Errors the responder hit after it started, if any.
    public var errorCount: Int?
    /// The most recent of those errors.
    public var lastError: String?
    /// Why the responder stopped before the session ended, if it did.
    public var stopReason: String?
    /// Valid control messages from the negotiated peer that the connector does
    /// not act on (for example the Rust station's SWITCH_ON_BB, CHAT and
    /// SEND_AUDIO_SIGNAL extras), in arrival order. They are not errors.
    public var ignoredControlMessages: [String]?

    public init(
        started: Bool,
        localHost: String,
        controlPort: UInt16,
        timeoutSeconds: Int,
        runtimeError: String? = nil
    ) {
        self.started = started
        self.localHost = localHost
        self.controlPort = controlPort
        self.timeoutSeconds = timeoutSeconds
        self.runtimeError = runtimeError
    }

    public func validate() throws {
        try requireExternalConnectorSessionNonEmpty(localHost, "lolaControlRetryResponder.localHost")
        guard timeoutSeconds > 0 else {
            throw ExternalConnectorSessionError.invalidPositiveInteger(
                "lolaControlRetryResponder.timeoutSeconds",
                String(timeoutSeconds)
            )
        }
        if !started {
            try requireExternalConnectorSessionNonEmpty(
                runtimeError ?? "",
                "lolaControlRetryResponder.runtimeError"
            )
        }
    }
}

struct LoLaControlExchangeAttempt {
    var exchange: LoLaControlExchange
    var runtimeError: String?
    var isTimeout: Bool = false
    /// The operator stopped the session before the handshake was complete.
    var isStopped: Bool = false
    var terminalSession: LoLaControlTerminalSession?
}

func runLoLaControlExchangeAttempt(
    configuration: ExternalConnectorSessionConfiguration,
    onReceiveReady: (@Sendable () -> Void)? = nil,
    cancellation: LoLaSessionCancellation = LoLaSessionCancellation()
) throws -> LoLaControlExchangeAttempt {
    do {
        switch configuration.effectiveLoLaControlSide {
        case .initiator:
            return try sendLoLaControlAttempt(configuration: configuration, cancellation: cancellation)
        case .responder:
            return try receiveLoLaControlAttempt(
                configuration: configuration, onReady: onReceiveReady, cancellation: cancellation)
        }
    } catch {
        return lolaControlAttemptFailure(
            sentMessages: [],
            receivedMessages: [],
            bytesTransferred: 0,
            runtimeError: error
        )
    }
}

private func receiveLoLaControlAttempt(
    configuration: ExternalConnectorSessionConfiguration,
    onReady: (@Sendable () -> Void)? = nil,
    cancellation: LoLaSessionCancellation
) throws -> LoLaControlExchangeAttempt {
    let socket = LoLaControlSocketLease(descriptor: try makeExternalConnectorUdpSocket())
    let descriptor = socket.descriptor
    try prepareLoLaReceiveControlSocket(descriptor, configuration: configuration)
    onReady?()

    var state = LoLaExchangeState(drops: LoLaHandshakeDrops(peer: configuration.peer), cancellation: cancellation)
    let limit = TimeInterval(configuration.loLaResponderHandshakeSeconds)
    let initial = receiveLoLaIncomingHandshakeMessage(
        socket: descriptor,
        state: &state,
        configuration: configuration,
        deadline: MonotonicDeadline(seconds: limit)
    )
    var current = initial.received
    if let failure = current.failure { return failure }
    var parsed = initial.parsed
    if let failure = parsed.failure { return failure }

    do {
        // Starts again once the peer has been heard: a status check and connecting are separate steps.
        let retryResult = try answerLoLaStatusRetries(
            socket: descriptor,
            configuration: configuration,
            state: &state,
            current: &current,
            parsed: &parsed,
            deadline: MonotonicDeadline(seconds: limit)
        )
        if let failure = retryResult { return failure }

        var attempt = try answerLoLaQuickConnect(
            socket: descriptor,
            configuration: configuration,
            state: &state,
            current: current,
            parsed: parsed
        )
        if attempt.runtimeError == nil {
            attempt.terminalSession = try makeLoLaControlTerminalSession(
                configuration: configuration,
                exchange: attempt.exchange,
                send: { [socket] message in
                    try sendExternalConnectorUdp(
                        message,
                        socket: socket.descriptor,
                        host: current.senderHost,
                        port: current.senderPort
                    )
                },
                duplicateSocketForRetryResponder: { [socket] in
                    let duplicateDescriptor = dup(socket.descriptor)
                    guard duplicateDescriptor >= 0 else {
                        throw ExternalConnectorSessionError.socketFailed("dup errno \(errno)")
                    }
                    return duplicateDescriptor
                },
                cancellation: cancellation.makeChild()
            )
        }
        return attempt
    } catch {
        return state.failure(
            parsedMessageName: parsed.parsed.name,
            fields: parsed.parsed.fields,
            runtimeError: error
        )
    }
}

private func prepareLoLaReceiveControlSocket(
    _ descriptor: Int32,
    configuration: ExternalConnectorSessionConfiguration
) throws {
    try bindExternalConnectorUdp(
        socket: descriptor,
        host: configuration.localHost,
        port: configuration.controlPort
    )
    try setExternalConnectorReceiveTimeout(socket: descriptor, seconds: 1)
}

private func receiveLoLaReceiveControlMessage(
    socket descriptor: Int32,
    state: LoLaExchangeState,
    configuration: ExternalConnectorSessionConfiguration,
    deadline: MonotonicDeadline,
    parsed: LoLaParsedControlMessage? = nil
) -> LoLaReceivedControlMessage {
    receiveLoLaControlMessage(
        socket: descriptor,
        sentMessages: state.sentMessages,
        receivedMessages: state.receivedMessages,
        bytesTransferred: state.bytesTransferred,
        destinationPort: configuration.controlPort,
        deadline: deadline,
        parsedMessageName: parsed?.parsed.name,
        fields: parsed?.parsed.fields ?? [:],
        drops: state.drops,
        cancellation: state.cancellation
    )
}

private func receiveLoLaIncomingHandshakeMessage(
    socket descriptor: Int32,
    state: inout LoLaExchangeState,
    configuration: ExternalConnectorSessionConfiguration,
    deadline: MonotonicDeadline,
    previous: LoLaParsedControlMessage? = nil,
    peerEnd: LoLaPeerRejectExpectation? = nil
) -> (received: LoLaReceivedControlMessage, parsed: LoLaParsedControlMessage) {
    while true {
        let received = receiveLoLaReceiveControlMessage(
            socket: descriptor,
            state: state,
            configuration: configuration,
            deadline: deadline,
            parsed: previous
        )
        if let failure = received.failure {
            let rebuiltFailure = state.failure(
                parsedMessageName: previous?.parsed.name,
                fields: previous?.parsed.fields ?? [:],
                runtimeError: lolaControlAttemptRuntimeError(failure)
            )
            var failedReceived = received
            failedReceived.failure = rebuiltFailure
            return (failedReceived, .init(parsed: ("", [:]), failure: rebuiltFailure))
        }
        do {
            let candidate = LoLaParsedControlMessage(
                parsed: try decodeLoLaReceivedControlDatagram(received),
                failure: nil
            )
            if let ended = lolaTerminalPeerReject(
                candidate, received: received, state: &state, expectation: peerEnd,
                parsedMessageName: previous?.parsed.name, fields: previous?.parsed.fields ?? [:]
            ) {
                var endedReceived = received
                endedReceived.failure = ended.failure
                return (endedReceived, ended)
            }
            let requiresMediaFields = candidate.parsed.name == "/MESG_QUICKCONN"
            if candidate.parsed.name == "/MESG_CHECKLOLASTATUS" || requiresMediaFields,
                validateLoLaIncomingHandshake(
                    received,
                    parsed: candidate,
                    state: state,
                    expectation: .init(
                        expectedName: candidate.parsed.name,
                        localHost: configuration.localHost,
                        requiresMediaFields: requiresMediaFields,
                        peer: configuration.peer
                    )
                ) == nil
            {
                state.drops.accept()
                let parsed = parseLoLaExchangeControlMessage(
                    received, state: &state,
                    parsedMessageName: previous?.parsed.name, fields: previous?.parsed.fields ?? [:])
                return (received, parsed)
            }
        } catch {
            // The packet is intentionally discarded below. Its full bytes never enter a report.
        }
        state.recordDiscarded(received)
    }
}

private func answerLoLaStatusRetries(
    socket descriptor: Int32,
    configuration: ExternalConnectorSessionConfiguration,
    state: inout LoLaExchangeState,
    current: inout LoLaReceivedControlMessage,
    parsed: inout LoLaParsedControlMessage,
    deadline: MonotonicDeadline
) throws -> LoLaControlExchangeAttempt? {
    var statusCheckCount = 0
    while parsed.parsed.name == "/MESG_CHECKLOLASTATUS" {
        statusCheckCount += 1
        // Every check is answered, so a flood of them is paced like a flood of junk.
        if statusCheckCount.isMultiple(of: lolaHandshakeDropsPerPause) {
            usleep(lolaHandshakeDropPauseMicroseconds)
        }
        if let failure = validateLoLaStatusCheck(
            current,
            parsed: parsed,
            state: state,
            configuration: configuration
        ) {
            return failure
        }
        try sendLoLaStatusAck(
            socket: descriptor,
            configuration: configuration,
            state: &state,
            current: current,
            parsed: parsed
        )
        let next = receiveLoLaIncomingHandshakeMessage(
            socket: descriptor,
            state: &state,
            configuration: configuration,
            deadline: deadline,
            previous: parsed,
            // From here on the peer's session ID and port are known.
            peerEnd: LoLaPeerRejectExpectation(
                expectedFields: parsed.parsed.fields.filter { ["SRCIP", "DSTIP", "SID"].contains($0.key) },
                expectedSenderHost: current.senderHost,
                expectedSenderPort: current.senderPort
            )
        )
        current = next.received
        if let failure = current.failure { return failure }
        parsed = next.parsed
        if let failure = parsed.failure { return failure }
    }
    return nil
}

private func validateLoLaStatusCheck(
    _ current: LoLaReceivedControlMessage,
    parsed: LoLaParsedControlMessage,
    state: LoLaExchangeState,
    configuration: ExternalConnectorSessionConfiguration
) -> LoLaControlExchangeAttempt? {
    validateLoLaIncomingHandshake(
        current,
        parsed: parsed,
        state: state,
        expectation: LoLaIncomingHandshakeExpectation(
            expectedName: "/MESG_CHECKLOLASTATUS",
            localHost: configuration.localHost,
            requiresMediaFields: false,
            peer: configuration.peer
        )
    )
}

private func sendLoLaStatusAck(
    socket descriptor: Int32,
    configuration: ExternalConnectorSessionConfiguration,
    state: inout LoLaExchangeState,
    current: LoLaReceivedControlMessage,
    parsed: LoLaParsedControlMessage
) throws {
    let ack = try lolaCheckStatusAck(
        configuration: configuration,
        receivedFields: parsed.parsed.fields,
        senderHost: current.senderHost
    )
    try state.offer {
        try sendLoLaReceiveAck(ack, socket: descriptor, state: &$0, current: current)
    }
}

private func sendLoLaReceiveAck(
    _ ack: String,
    socket descriptor: Int32,
    state: inout LoLaExchangeState,
    current: LoLaReceivedControlMessage
) throws {
    let byteCount = try sendExternalConnectorUdp(
        ack,
        socket: descriptor,
        host: current.senderHost,
        port: current.senderPort
    )
    state.recordSent(ack, byteCount: byteCount)
}

private func answerLoLaQuickConnect(
    socket descriptor: Int32,
    configuration: ExternalConnectorSessionConfiguration,
    state: inout LoLaExchangeState,
    current: LoLaReceivedControlMessage,
    parsed: LoLaParsedControlMessage
) throws -> LoLaControlExchangeAttempt {
    if let failure = validateLoLaIncomingHandshake(
        current,
        parsed: parsed,
        state: state,
        expectation: LoLaIncomingHandshakeExpectation(
            expectedName: "/MESG_QUICKCONN",
            localHost: configuration.localHost,
            requiresMediaFields: true,
            peer: configuration.peer
        )
    ) { return failure }
    // A stopped session does not accept the peer: nothing would be left to tell it that the session ended.
    try state.throwIfStopped()
    let response: String
    do {
        response = try lolaQuickConnectAck(
            configuration: configuration,
            receivedFields: parsed.parsed.fields,
            senderHost: current.senderHost
        )
    } catch {
        let rejection = try lolaQuickConnectReject(
            configuration: configuration,
            receivedFields: parsed.parsed.fields,
            senderHost: current.senderHost,
            reason: lolaQuickConnectRejectReason(error)
        )
        try state.offer {
            try sendLoLaReceiveAck(rejection, socket: descriptor, state: &$0, current: current)
        }
        return state.failure(
            parsedMessageName: parsed.parsed.name,
            fields: parsed.parsed.fields,
            runtimeError: error
        )
    }
    // Refused is lost: the retry responder answers the peer's next QUICKCONN.
    try state.offer {
        try sendLoLaReceiveAck(response, socket: descriptor, state: &$0, current: current)
    }

    return state.success(parsedMessageName: parsed.parsed.name, fields: parsed.parsed.fields)
}

private struct LoLaIncomingHandshakeExpectation {
    let expectedName: String
    let localHost: String
    let requiresMediaFields: Bool
    let peer: String
}

private func validateLoLaIncomingHandshake(
    _ current: LoLaReceivedControlMessage,
    parsed: LoLaParsedControlMessage,
    state: LoLaExchangeState,
    expectation: LoLaIncomingHandshakeExpectation
) -> LoLaControlExchangeAttempt? {
    lolaIncomingHandshakeFailure(
        context: LoLaHandshakeValidationFailureContext(
            sentMessages: state.sentMessages,
            receivedMessages: state.receivedMessages,
            opaqueControlDatagrams: state.opaqueControlDatagrams,
            bytesTransferred: state.bytesTransferred,
            parsedMessageName: parsed.parsed.name,
            fields: parsed.parsed.fields,
            message: current.message
        ),
        expectedName: expectation.expectedName,
        localHost: expectation.localHost,
        requiresMediaFields: expectation.requiresMediaFields,
        senderHost: current.senderHost,
        peer: expectation.peer
    )
}
