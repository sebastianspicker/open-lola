import OpenLolaSessionDomain
import OpenLolaContracts
// Sends probe datagrams without waiting and tries a briefly refused send again inside the pacing interval.
import Darwin
import Dispatch
import Foundation

enum UdpPcmProbeSendOutcome: Equatable {
    case sent
    /// The kernel did not take this datagram this time.
    case busy
    /// An earlier datagram was answered with "port unreachable".
    case refused
}

extension UdpDatagramSendResult {
    /// For callers that cannot go on without this datagram; the error names why the kernel did not take it.
    package func requireSent() throws {
        switch self {
        case .sent:
            return
        case .wouldBlock:
            throw UdpPcmRouteProbeError.sendFailed(EWOULDBLOCK)
        case .dropped(let code):
            throw UdpPcmRouteProbeError.sendFailed(code)
        }
    }
}

private let probeSendRetryMicroseconds: UInt64 = 250
private let probeSendMaximumRetries = 4

func sendProbeDatagram(_ data: Data, socket: Int32) throws -> UdpPcmProbeSendOutcome {
    let (sent, savedErrno) = data.withUnsafeBytes { bytes in
        let result = send(socket, bytes.baseAddress, bytes.count, MSG_DONTWAIT)
        return (result, errno)
    }
    if sent < 0 && savedErrno == ECONNREFUSED {
        return .refused
    }
    let result = try udpDatagramSendResult(
        sentByteCount: sent,
        expectedByteCount: data.count,
        savedErrno: savedErrno,
        nonBlocking: true
    )
    return result == .sent ? .sent : .busy
}

/// Always tries a refused send once more after a short wait, and further only before `retryDeadline`.
func sendWithShortRetry(retryDeadline: UInt64, attempt: () throws -> Bool) rethrows -> Bool {
    if try attempt() {
        return true
    }
    var retries = 0
    repeat {
        sleepRouteMicroseconds(probeSendRetryMicroseconds)
        if try attempt() {
            return true
        }
        retries += 1
    } while retries < probeSendMaximumRetries
        && DispatchTime.now().uptimeNanoseconds + probeSendRetryMicroseconds * 1_000 < retryDeadline
    return false
}
