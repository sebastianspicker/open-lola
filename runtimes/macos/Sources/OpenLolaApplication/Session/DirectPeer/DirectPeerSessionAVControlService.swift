import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Coordinates direct-peer session execution and its result lifecycle, keeping runtime side effects separate from protocol values and validation policy.
import Foundation

enum DirectPeerAVControlStopReason: Equatable, Sendable {
    case peerMediaPause
    case terminal
}

struct DirectPeerAVControlServiceResult: Equatable, Sendable {
    var controlMessagesReceived = 0
    var controlMessagesDropped = 0
    var stopReason: DirectPeerAVControlStopReason?
}

func serviceDirectPeerAVControl(
    runner: inout PeerSessionRunner,
    control: DirectPeerSessionControlSocket,
    remoteControl: SessionNetworkEndpoint,
    maxControlDatagrams: Int = 8
) throws -> DirectPeerAVControlServiceResult {
    var result = DirectPeerAVControlServiceResult()
    var drained = 0
    drain: while drained < maxControlDatagrams {
        guard let message = try control.receiveMessageIfAvailable(expectedSource: remoteControl) else {
            break
        }
        drained += 1
        switch message.type {
        case .audioMetadata, .mediaStart, .mediaPause, .metrics, .error, .shutdown:
            do {
                try runner.receiveControlMessages([message])
                result.controlMessagesReceived += 1
            } catch {
                // Media is running: a repeated, late or invalid message must not end the session.
                result.controlMessagesDropped += 1
                continue
            }
            if message.type == .mediaPause {
                result.stopReason = .peerMediaPause
                break drain
            }
            if message.type == .shutdown || (message.error?.fatal ?? false) {
                result.stopReason = .terminal
                break drain
            }
        default:
            result.controlMessagesDropped += 1
        }
    }
    return result
}

/// Tells the peer that this side ends with an error. Best effort: the original error is what the caller throws.
func sendDirectPeerAVSessionError(
    _ reason: String,
    runner: PeerSessionRunner,
    control: DirectPeerSessionControlSocket,
    remoteControl: SessionNetworkEndpoint
) {
    guard let sessionID = runner.acceptedConfiguration?.sessionID else { return }
    let message = SessionControlMessage.error(SessionErrorMessage(
        sessionID: sessionID,
        code: "session-failed",
        message: String(reason.prefix(512)),
        fatal: true
    ))
    try? control.send(message, to: remoteControl)
}

/// Notices when the peer goes quiet, without ending the run: a short network outage must not stop a session.
struct DirectPeerAVPeerSilence {
    static let reportedNanoseconds: UInt64 = 5_000_000_000
    private var arrivals = 0
    private var lastArrivalNanoseconds: UInt64

    init(startNanoseconds: UInt64) {
        lastArrivalNanoseconds = startNanoseconds
    }

    mutating func observe(arrivals current: Int, nowNanoseconds: UInt64) {
        guard current != arrivals else { return }
        arrivals = current
        lastArrivalNanoseconds = nowNanoseconds
    }

    func note(endNanoseconds: UInt64) -> String? {
        let silent = endNanoseconds > lastArrivalNanoseconds ? endNanoseconds - lastArrivalNanoseconds : 0
        guard silent >= Self.reportedNanoseconds else { return nil }
        return "Nothing arrived from the peer during the last \(silent / 1_000_000_000) s of the run."
    }
}
