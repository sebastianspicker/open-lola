import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Re-sends an unanswered LoLa handshake datagram at a bounded interval until the negotiation deadline.
import Foundation

/// Interval after which an unanswered handshake datagram is sent again. LoLa
/// control is plain UDP, so one lost request must not consume the whole
/// negotiation window; responders answer every repeat identically.
let lolaHandshakeRetryIntervalSeconds: TimeInterval = 0.5
/// How long a request is repeated at that interval, and the interval after that.
let lolaHandshakeFastRetrySeconds: TimeInterval = 5
let lolaHandshakeSlowRetryIntervalSeconds: TimeInterval = 2

func receiveLoLaOutgoingHandshakeMessageWithRetries(
    transport: LoLaOutgoingControlTransport,
    state: inout LoLaExchangeState,
    destinationPort: UInt16,
    deadline: MonotonicDeadline,
    parsedMessageName: String? = nil,
    fields: [String: String] = [:],
    peerReject: LoLaPeerRejectExpectation? = nil,
    resend: (inout LoLaExchangeState) throws -> Void,
    validate: (LoLaParsedControlMessage, LoLaReceivedControlMessage, LoLaExchangeState) throws
        -> LoLaControlExchangeAttempt?
) throws -> LoLaParsedControlMessage {
    let fastRetries = MonotonicDeadline(seconds: lolaHandshakeFastRetrySeconds)
    while true {
        let interval = fastRetries.hasTimeRemaining
            ? lolaHandshakeRetryIntervalSeconds
            : lolaHandshakeSlowRetryIntervalSeconds
        let parsed = try receiveLoLaOutgoingHandshakeMessage(
            transport: transport,
            state: &state,
            destinationPort: destinationPort,
            deadline: MonotonicDeadline(seconds: min(deadline.remainingSeconds, interval)),
            parsedMessageName: parsedMessageName,
            fields: fields,
            peerReject: peerReject,
            validate: validate
        )
        guard var failure = parsed.failure, isLoLaReceiveTimedOutFailure(failure) else {
            return parsed
        }
        guard deadline.hasTimeRemaining else {
            if let refusal = state.lastSendRefusal {
                failure.runtimeError = (failure.runtimeError ?? "timed out") + "; the last message was not sent: \(refusal)"
            }
            return LoLaParsedControlMessage(parsed: parsed.parsed, failure: failure)
        }
        try state.offer(resend)
    }
}
