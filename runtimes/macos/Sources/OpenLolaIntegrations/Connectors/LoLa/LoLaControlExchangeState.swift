import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Collects what one LoLa control exchange sent, received and dropped, and turns it into the attempt's result.
import Foundation

struct LoLaExchangeState {
    var sentMessages: [String] = [] { didSet { Self.keepNewest(&sentMessages) } }
    var receivedMessages: [String] = [] { didSet { Self.keepNewest(&receivedMessages) } }
    var opaqueControlDatagrams: [LoLaOpaqueControlDatagram] = [] {
        didSet { Self.keepNewest(&opaqueControlDatagrams) }
    }
    var bytesTransferred = 0
    var drops = LoLaHandshakeDrops()
    var cancellation: LoLaSessionCancellation?
    /// Why the system refused the last message; nil once one was sent.
    var lastSendRefusal: String?

    func throwIfStopped() throws {
        if cancellation?.isCancelled == true { throw ExternalConnectorSessionStopped() }
    }

    private static func keepNewest<Element>(_ entries: inout [Element]) {
        if entries.count > maxLoLaHandshakeEvidenceEntries {
            entries.removeFirst(entries.count - maxLoLaHandshakeEvidenceEntries)
        }
    }

    /// Sends a handshake message. One that the system refuses, because the other computer is still off for example,
    /// is a lost datagram: it is repeated until the deadline, or the peer repeats its request.
    mutating func offer(_ send: (inout LoLaExchangeState) throws -> Void) throws {
        do {
            try send(&self)
        } catch ExternalConnectorSessionError.socketFailed(let reason) where reason.hasPrefix("sendto errno") {
            lastSendRefusal = reason
        }
    }

    mutating func recordSent(_ message: String, byteCount: Int) {
        lastSendRefusal = nil
        bytesTransferred += byteCount
        sentMessages.append(message)
    }

    mutating func recordDiscarded(_ received: LoLaReceivedControlMessage) {
        bytesTransferred += received.bytesTransferred
        if let opaqueDatagram = received.opaqueDatagram {
            opaqueControlDatagrams.append(opaqueDatagram)
        }
        drops.drop()
    }

    private func counting(_ attempt: LoLaControlExchangeAttempt) -> LoLaControlExchangeAttempt {
        var attempt = attempt
        if drops.foreignDatagramCount > 0 {
            attempt.exchange.foreignDatagramCount = drops.foreignDatagramCount
        }
        return attempt
    }

    func success(parsedMessageName: String?, fields: [String: String]) -> LoLaControlExchangeAttempt {
        counting(lolaControlAttemptSuccess(
            sentMessages: sentMessages,
            receivedMessages: receivedMessages,
            opaqueControlDatagrams: opaqueControlDatagrams,
            bytesTransferred: bytesTransferred,
            parsedMessageName: parsedMessageName,
            fields: fields
        ))
    }

    func failure(
        parsedMessageName: String?,
        fields: [String: String],
        runtimeError: Error
    ) -> LoLaControlExchangeAttempt {
        counting(lolaControlAttemptFailure(
            sentMessages: sentMessages,
            receivedMessages: receivedMessages,
            bytesTransferred: bytesTransferred,
            opaqueControlDatagrams: opaqueControlDatagrams,
            parsedMessageName: parsedMessageName,
            fields: fields,
            runtimeError: runtimeError
        ))
    }
}
