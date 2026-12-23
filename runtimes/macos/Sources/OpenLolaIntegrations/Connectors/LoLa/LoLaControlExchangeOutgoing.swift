import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Handles LoLaControlExchangeOutgoing control exchange, keeping control-plane details distinct from media data flow.
import Darwin
import Foundation
import OpenLolaSessionDomain

/// Newest sent, received and opaque entries an exchange keeps for the report.
let maxLoLaHandshakeEvidenceEntries = 64
/// Longest the initiator tries QUICKCONN beyond its handshake limit.
let lolaQuickConnectGraceSeconds: TimeInterval = 5

struct LoLaReceivedControlMessage {
    var message: String
    var rawDatagram: [UInt8]?
    var senderHost: String
    var senderPort: UInt16
    var bytesTransferred: Int
    var opaqueDatagram: LoLaOpaqueControlDatagram?
    var failure: LoLaControlExchangeAttempt?

    init(
        message: String,
        rawDatagram: [UInt8]? = nil,
        senderHost: String,
        senderPort: UInt16,
        bytesTransferred: Int,
        opaqueDatagram: LoLaOpaqueControlDatagram? = nil,
        failure: LoLaControlExchangeAttempt? = nil
    ) {
        self.message = message
        self.rawDatagram = rawDatagram
        self.senderHost = senderHost
        self.senderPort = senderPort
        self.bytesTransferred = bytesTransferred
        self.opaqueDatagram = opaqueDatagram
        self.failure = failure
    }
}

struct LoLaParsedControlMessage {
    var parsed: (name: String, fields: [String: String])
    var failure: LoLaControlExchangeAttempt?
}

protocol LoLaOutgoingControlTransport: AnyObject {
    func prepare(configuration: ExternalConnectorSessionConfiguration) throws
    func send(_ message: String, host: String, port: UInt16) throws -> Int
    func receive(
        state: LoLaExchangeState,
        destinationPort: UInt16,
        deadline: MonotonicDeadline,
        parsedMessageName: String?,
        fields: [String: String]
    ) -> LoLaReceivedControlMessage
}

struct LoLaStatusAckValidationContext {
    var state: LoLaExchangeState
    var configuration: ExternalConnectorSessionConfiguration
    var advertisedSourceIP: String
    var sessionID: Int
}

private final class DarwinLoLaOutgoingControlTransport: LoLaOutgoingControlTransport {
    private let descriptor: Int32

    init() throws {
        descriptor = try makeExternalConnectorUdpSocket()
    }

    deinit {
        close(descriptor)
    }

    func duplicateSocketForRetryResponder() throws -> Int32 {
        let duplicateDescriptor = dup(descriptor)
        guard duplicateDescriptor >= 0 else {
            throw ExternalConnectorSessionError.socketFailed("dup errno \(errno)")
        }
        return duplicateDescriptor
    }

    func prepare(configuration: ExternalConnectorSessionConfiguration) throws {
        if shouldBindLoLaTransmitControlPort(configuration) {
            try bindLoLaTransmitControlPort(socket: descriptor, configuration: configuration)
        }
        // Every wait selects against its own deadline; this only bounds a read that select announced.
        try setExternalConnectorReceiveTimeout(socket: descriptor, seconds: 1)
    }

    func send(_ message: String, host: String, port: UInt16) throws -> Int {
        try sendExternalConnectorUdp(message, socket: descriptor, host: host, port: port)
    }

    func receive(
        state: LoLaExchangeState,
        destinationPort: UInt16,
        deadline: MonotonicDeadline,
        parsedMessageName: String?,
        fields: [String: String]
    ) -> LoLaReceivedControlMessage {
        receiveLoLaControlMessage(
            socket: descriptor,
            sentMessages: state.sentMessages,
            receivedMessages: state.receivedMessages,
            bytesTransferred: state.bytesTransferred,
            destinationPort: destinationPort,
            deadline: deadline,
            parsedMessageName: parsedMessageName,
            fields: fields,
            drops: state.drops,
            cancellation: state.cancellation
        )
    }
}

func sendLoLaControlAttempt(
    configuration: ExternalConnectorSessionConfiguration,
    cancellation: LoLaSessionCancellation
) throws -> LoLaControlExchangeAttempt {
    let transport = try DarwinLoLaOutgoingControlTransport()
    var attempt = try sendLoLaControlAttempt(
        configuration: configuration,
        transport: transport,
        cancellation: cancellation
    )
    if attempt.runtimeError == nil {
        attempt.terminalSession = try makeLoLaControlTerminalSession(
            configuration: configuration,
            exchange: attempt.exchange,
            send: { message in
                try transport.send(message, host: configuration.peer, port: configuration.controlPort)
            },
            duplicateSocketForRetryResponder: { try transport.duplicateSocketForRetryResponder() },
            cancellation: cancellation.makeChild()
        )
    }
    return attempt
}

func sendLoLaControlAttempt(
    configuration: ExternalConnectorSessionConfiguration,
    transport: LoLaOutgoingControlTransport,
    cancellation: LoLaSessionCancellation = LoLaSessionCancellation()
) throws -> LoLaControlExchangeAttempt {
    guard !configuration.peer.isEmpty else {
        throw ExternalConnectorSessionError.lolaRequiresPeerForTx
    }
    try transport.prepare(configuration: configuration)

    var state = LoLaExchangeState(drops: LoLaHandshakeDrops(peer: configuration.peer), cancellation: cancellation)
    let limit = TimeInterval(configuration.loLaInitiatorHandshakeSeconds)
    let deadline = MonotonicDeadline(seconds: limit)
    do {
        let sessionID = try lolaControlSessionID(configuration.sessionID)
        let advertisedSourceIP = try lolaControlAdvertisedSourceIP(configuration)

        let parsedStatusAck = try completeLoLaStatusCheckPhase(
            configuration: configuration,
            transport: transport,
            state: &state,
            advertisedSourceIP: advertisedSourceIP,
            sessionID: sessionID,
            deadline: deadline
        )

        if let failure = parsedStatusAck.failure { return failure }

        let parsedQuickConnectAck = try completeLoLaQuickConnectPhase(
            configuration: configuration,
            transport: transport,
            state: &state,
            advertisedSourceIP: advertisedSourceIP,
            parsedStatusAck: parsedStatusAck,
            deadline: MonotonicDeadline(
                seconds: max(deadline.remainingSeconds, min(limit, lolaQuickConnectGraceSeconds))
            )
        )
        if let failure = parsedQuickConnectAck.failure { return failure }

        return state.success(
            parsedMessageName: parsedQuickConnectAck.parsed.name,
            fields: parsedQuickConnectAck.parsed.fields
        )
    } catch {
        return state.failure(parsedMessageName: nil, fields: [:], runtimeError: error)
    }
}

private func completeLoLaStatusCheckPhase(
    configuration: ExternalConnectorSessionConfiguration,
    transport: LoLaOutgoingControlTransport,
    state: inout LoLaExchangeState,
    advertisedSourceIP: String,
    sessionID: Int,
    deadline: MonotonicDeadline
) throws -> LoLaParsedControlMessage {
    try state.throwIfStopped()
    try state.offer {
        try sendLoLaStatusCheck(
            configuration: configuration,
            transport: transport,
            state: &$0,
            advertisedSourceIP: advertisedSourceIP,
            sessionID: sessionID
        )
    }

    let statusAck = try receiveLoLaOutgoingHandshakeMessageWithRetries(
        transport: transport,
        state: &state,
        destinationPort: configuration.controlPort,
        deadline: deadline,
        peerReject: try lolaQuickConnectPeerRejectExpectation(
            configuration: configuration, sourceIP: advertisedSourceIP),
        resend: { state in
            try sendLoLaStatusCheck(
                configuration: configuration,
                transport: transport,
                state: &state,
                advertisedSourceIP: advertisedSourceIP,
                sessionID: sessionID
            )
        }
    ) { parsed, received, state in
        validateLoLaStatusAck(
            parsed,
            received: received,
            context: .init(
                state: state,
                configuration: configuration,
                advertisedSourceIP: advertisedSourceIP,
                sessionID: sessionID
            )
        )
    }
    if let failure = statusAck.failure {
        guard isLoLaReceiveTimedOutFailure(failure) else {
            return LoLaParsedControlMessage(parsed: ("", [:]), failure: failure)
        }
        let fallback = try sendLoLaQuickConnectFallback(
            configuration: configuration,
            transport: transport,
            advertisedSourceIP: advertisedSourceIP,
            state: state
        )
        return LoLaParsedControlMessage(parsed: ("", [:]), failure: fallback)
    }

    return statusAck
}

private func completeLoLaQuickConnectPhase(
    configuration: ExternalConnectorSessionConfiguration,
    transport: LoLaOutgoingControlTransport,
    state: inout LoLaExchangeState,
    advertisedSourceIP: String,
    parsedStatusAck: LoLaParsedControlMessage,
    deadline: MonotonicDeadline
) throws -> LoLaParsedControlMessage {
    try state.throwIfStopped()
    try state.offer {
        try sendLoLaQuickConnect(
            configuration: configuration, transport: transport, state: &$0, sourceIP: advertisedSourceIP
        )
    }
    return try receiveLoLaOutgoingHandshakeMessageWithRetries(
        transport: transport,
        state: &state,
        destinationPort: configuration.controlPort,
        deadline: deadline,
        parsedMessageName: parsedStatusAck.parsed.name,
        fields: parsedStatusAck.parsed.fields,
        peerReject: try lolaQuickConnectPeerRejectExpectation(
            configuration: configuration, sourceIP: advertisedSourceIP),
        resend: { state in
            try sendLoLaQuickConnect(
                configuration: configuration,
                transport: transport,
                state: &state,
                sourceIP: advertisedSourceIP
            )
        }
    ) { parsed, received, state in
        try validateLoLaQuickConnectAck(
            parsed,
            received: received,
            state: state,
            configuration: configuration,
            sourceIP: advertisedSourceIP
        )
    }
}

private func sendLoLaQuickConnectFallback(
    configuration: ExternalConnectorSessionConfiguration,
    transport: LoLaOutgoingControlTransport,
    advertisedSourceIP: String,
    state: LoLaExchangeState
) throws -> LoLaControlExchangeAttempt {
    var state = state
    try state.throwIfStopped()
    try state.offer {
        try sendLoLaQuickConnect(
            configuration: configuration, transport: transport, state: &$0, sourceIP: advertisedSourceIP
        )
    }

    let limit = TimeInterval(configuration.loLaInitiatorHandshakeSeconds)
    let quickConnectAck = try receiveLoLaOutgoingHandshakeMessageWithRetries(
        transport: transport,
        state: &state,
        destinationPort: configuration.controlPort,
        deadline: MonotonicDeadline(seconds: min(limit, lolaQuickConnectGraceSeconds)),
        peerReject: try lolaQuickConnectPeerRejectExpectation(
            configuration: configuration, sourceIP: advertisedSourceIP),
        resend: { state in
            try sendLoLaQuickConnect(
                configuration: configuration,
                transport: transport,
                state: &state,
                sourceIP: advertisedSourceIP
            )
        }
    ) { parsed, received, state in
        try validateLoLaQuickConnectAck(
            parsed,
            received: received,
            state: state,
            configuration: configuration,
            sourceIP: advertisedSourceIP
        )
    }
    if let failure = quickConnectAck.failure { return failure }
    return state.success(
        parsedMessageName: quickConnectAck.parsed.name, fields: quickConnectAck.parsed.fields)
}

func completeLoLaQuickConnectFallbackResponse(
    _ quickConnectAck: LoLaReceivedControlMessage,
    configuration: ExternalConnectorSessionConfiguration,
    sourceIP: String,
    state: inout LoLaExchangeState
) throws -> LoLaControlExchangeAttempt {
    let parsedQuickConnectAck = parseLoLaExchangeControlMessage(quickConnectAck, state: &state)
    if let failure = parsedQuickConnectAck.failure { return failure }
    if let failure = try validateLoLaQuickConnectAck(
        parsedQuickConnectAck,
        received: quickConnectAck,
        state: state,
        configuration: configuration,
        sourceIP: sourceIP
    ) { return failure }
    return state.success(
        parsedMessageName: parsedQuickConnectAck.parsed.name,
        fields: parsedQuickConnectAck.parsed.fields
    )
}

private func sendLoLaStatusCheck(
    configuration: ExternalConnectorSessionConfiguration,
    transport: LoLaOutgoingControlTransport,
    state: inout LoLaExchangeState,
    advertisedSourceIP: String,
    sessionID: Int
) throws {
    let checkStatus = LoLaCompatibilityControlMessage.checkStatus(
        sourceIP: advertisedSourceIP,
        destinationIP: configuration.peer,
        sessionID: sessionID
    )
    let byteCount = try transport.send(
        checkStatus,
        host: configuration.peer,
        port: configuration.controlPort
    )
    state.recordSent(checkStatus, byteCount: byteCount)
}

private func sendLoLaQuickConnect(
    configuration: ExternalConnectorSessionConfiguration,
    transport: LoLaOutgoingControlTransport,
    state: inout LoLaExchangeState,
    sourceIP: String
) throws {
    let quickConnect = try lolaQuickConnectMessage(configuration: configuration, sourceIP: sourceIP)
    let byteCount = try transport.send(
        quickConnect,
        host: configuration.peer,
        port: configuration.controlPort
    )
    state.recordSent(quickConnect, byteCount: byteCount)
}

func receiveLoLaOutgoingHandshakeMessage(
    transport: LoLaOutgoingControlTransport,
    state: inout LoLaExchangeState,
    destinationPort: UInt16,
    deadline: MonotonicDeadline,
    parsedMessageName: String? = nil,
    fields: [String: String] = [:],
    peerReject: LoLaPeerRejectExpectation? = nil,
    validate: (LoLaParsedControlMessage, LoLaReceivedControlMessage, LoLaExchangeState) throws
        -> LoLaControlExchangeAttempt?
) throws -> LoLaParsedControlMessage {
    while true {
        let received = transport.receive(
            state: state,
            destinationPort: destinationPort,
            deadline: deadline,
            parsedMessageName: parsedMessageName,
            fields: fields
        )
        if let failure = received.failure {
            return LoLaParsedControlMessage(
                parsed: ("", [:]),
                failure: state.failure(
                    parsedMessageName: parsedMessageName,
                    fields: fields,
                    runtimeError: lolaControlAttemptRuntimeError(failure)
                )
            )
        }
        do {
            let candidate = LoLaParsedControlMessage(
                parsed: try decodeLoLaReceivedControlDatagram(received),
                failure: nil
            )
            if let rejected = lolaTerminalPeerReject(
                candidate, received: received, state: &state, expectation: peerReject,
                parsedMessageName: parsedMessageName, fields: fields
            ) { return rejected }
            if try validate(candidate, received, state) == nil {
                state.drops.accept()
                return parseLoLaExchangeControlMessage(
                    received,
                    state: &state,
                    parsedMessageName: parsedMessageName,
                    fields: fields
                )
            }
        } catch {
            // The packet is intentionally discarded below. Its full bytes never enter a report.
        }
        state.recordDiscarded(received)
    }
}

func parseLoLaExchangeControlMessage(
    _ received: LoLaReceivedControlMessage,
    state: inout LoLaExchangeState,
    parsedMessageName: String? = nil,
    fields: [String: String] = [:]
) -> LoLaParsedControlMessage {
    // Copies, because the bounded arrays are observed properties: two inout accesses would overlap.
    var receivedMessages = state.receivedMessages
    var bytesTransferred = state.bytesTransferred
    var opaqueControlDatagrams = state.opaqueControlDatagrams
    let parsed = parseReceivedLoLaControlMessage(
        received,
        sentMessages: state.sentMessages,
        receivedMessages: &receivedMessages,
        bytesTransferred: &bytesTransferred,
        opaqueControlDatagrams: &opaqueControlDatagrams,
        parsedMessageName: parsedMessageName,
        fields: fields
    )
    state.receivedMessages = receivedMessages
    state.bytesTransferred = bytesTransferred
    state.opaqueControlDatagrams = opaqueControlDatagrams
    return parsed
}

func validateLoLaStatusAck(
    _ parsedStatusAck: LoLaParsedControlMessage,
    received statusAck: LoLaReceivedControlMessage,
    context: LoLaStatusAckValidationContext
) -> LoLaControlExchangeAttempt? {
    validateLoLaOutgoingAck(
        parsedStatusAck,
        received: statusAck,
        state: context.state,
        expectedName: "/MESG_CHECKLOLASTATUS_ACK",
        expectedFields: lolaExpectedStatusAckFields(
            sourceIP: context.advertisedSourceIP,
            destinationIP: context.configuration.peer,
            sessionID: context.sessionID
        ),
        expectedSenderHost: context.configuration.peer,
        expectedSenderPort: context.configuration.controlPort
    )
}

func validateLoLaQuickConnectAck(
    _ parsedQuickConnectAck: LoLaParsedControlMessage,
    received quickConnectAck: LoLaReceivedControlMessage,
    state: LoLaExchangeState,
    configuration: ExternalConnectorSessionConfiguration,
    sourceIP: String
) throws -> LoLaControlExchangeAttempt? {
    validateLoLaOutgoingAck(
        parsedQuickConnectAck,
        received: quickConnectAck,
        state: state,
        expectedName: "/MESG_QUICKCONN_ACK",
        expectedFields: try lolaExpectedQuickConnectFields(configuration: configuration, sourceIP: sourceIP),
        expectedSenderHost: configuration.peer,
        expectedSenderPort: configuration.controlPort
    )
}

func validateLoLaOutgoingAck(
    _ parsedAck: LoLaParsedControlMessage,
    received ack: LoLaReceivedControlMessage,
    state: LoLaExchangeState,
    expectedName: String,
    expectedFields: [String: String],
    expectedSenderHost: String,
    expectedSenderPort: UInt16
) -> LoLaControlExchangeAttempt? {
    lolaOutgoingHandshakeFailure(
        context: LoLaHandshakeValidationFailureContext(
            sentMessages: state.sentMessages,
            receivedMessages: state.receivedMessages,
            opaqueControlDatagrams: state.opaqueControlDatagrams,
            bytesTransferred: state.bytesTransferred,
            parsedMessageName: parsedAck.parsed.name,
            fields: parsedAck.parsed.fields,
            message: ack.message,
            senderHost: ack.senderHost,
            senderPort: ack.senderPort
        ),
        expectedName: expectedName,
        expectedFields: expectedFields,
        expectedSenderHost: expectedSenderHost,
        expectedSenderPort: expectedSenderPort
    )
}
