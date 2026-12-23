// Waits for the peer of a MADI run and answers its announcements later on, so that either host may start first.
import Darwin
import Dispatch
import Foundation
import OpenLolaTransport

/// The readiness datagram is the same for an announcement and an answer. They differ in where they come from: a
/// waiting host announces from its media port, and an answer leaves from a socket of its own. Only datagrams from
/// the peer's media port are answered, so an answer is never answered.
final class MadiFullDuplexReadiness {
    static let intervalNanoseconds: UInt64 = 5_000_000
    private static let prefix = Data("open-lola-madi-ready-v1\n".utf8)

    let receiveByteCount: Int
    private let localReady: Data
    private let expectedPeerReady: Data
    private let remoteHost: String
    private let remotePort: UInt16
    private let replySocket: Int32
    private var nextReplyNanoseconds: UInt64 = 0

    init(configuration: MadiFullDuplexSessionConfiguration) throws {
        localReady = Self.datagram(sessionID: configuration.sessionID, peerID: configuration.localPeerID)
        expectedPeerReady = Self.datagram(sessionID: configuration.sessionID, peerID: configuration.remotePeerID)
        receiveByteCount = max(configuration.maxTransmissionUnitBytes, localReady.count, expectedPeerReady.count)
        remoteHost = configuration.remoteEndpoint.host
        remotePort = configuration.remoteEndpoint.port
        replySocket = try makeUdpSocket(receiveTimeoutSeconds: 1)
        do {
            try bindIPv4(replySocket, host: configuration.localEndpoint.host, port: 0)
        } catch {
            closeUdpSocket(replySocket)
            throw error
        }
    }

    deinit {
        closeUdpSocket(replySocket)
    }

    static func datagram(sessionID: String, peerID: String) -> Data {
        Data("open-lola-madi-ready-v1\nsession:\(sessionID)\npeer:\(peerID)".utf8)
    }

    static func isReadinessDatagram(_ data: Data) -> Bool {
        data.starts(with: prefix)
    }

    /// Announces until the peer's readiness or its audio arrives. Strangers' datagrams are read and ignored.
    func waitForPeer(
        socket: Int32,
        timeoutSeconds: Double,
        peerID: String,
        isPeerAudio: (Data) -> Bool,
        buffer: inout [UInt8]
    ) throws {
        let timeout = MadiFullDuplexError.peerReadinessTimeout(peerID: peerID, timeoutSeconds: timeoutSeconds)
        guard timeoutSeconds > 0 else { throw timeout }
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64((timeoutSeconds * 1_000_000_000).rounded(.up))
        var nextAnnouncement: UInt64 = 0
        while DispatchTime.now().uptimeNanoseconds < deadline {
            let now = DispatchTime.now().uptimeNanoseconds
            if now >= nextAnnouncement {
                _ = try send(on: socket)
                nextAnnouncement = now + Self.intervalNanoseconds
            }
            try waitForReadableMadiSocket(socket, deadlineNanoseconds: min(deadline, nextAnnouncement))
            var drained = 0
            while drained < 64, let datagram = try receiveDatagramWithSourceIfAvailable(
                socket: socket, byteCount: receiveByteCount, buffer: &buffer
            ) {
                drained += 1
                if datagram.data == expectedPeerReady {
                    try answer(datagram)
                    return
                }
                if datagram.host == remoteHost, datagram.port == remotePort, isPeerAudio(datagram.data) {
                    return
                }
            }
        }
        throw timeout
    }

    /// Answers the peer's announcement, at most once per interval.
    func answer(_ datagram: UdpDatagramWithSource) throws {
        let now = DispatchTime.now().uptimeNanoseconds
        guard datagram.data == expectedPeerReady, datagram.port == remotePort,
              now >= nextReplyNanoseconds else {
            return
        }
        if try send(on: replySocket) == .sent {
            nextReplyNanoseconds = now + Self.intervalNanoseconds
        }
    }

    private func send(on socket: Int32) throws -> UdpDatagramSendResult {
        try trySendDatagram(
            localReady,
            socket: socket,
            host: remoteHost,
            port: remotePort.bigEndian,
            nonBlocking: true
        )
    }
}

func waitForReadableMadiSocket(_ socket: Int32, deadlineNanoseconds: UInt64) throws {
    let now = DispatchTime.now().uptimeNanoseconds
    guard now < deadlineNanoseconds else {
        return
    }
    let waitNanoseconds = deadlineNanoseconds - now
    let timeoutMicroseconds = max(1, (waitNanoseconds + 999) / 1_000)
    _ = try waitForReadableSockets(
        sockets: [socket],
        timeoutMicroseconds: timeoutMicroseconds
    )
}
