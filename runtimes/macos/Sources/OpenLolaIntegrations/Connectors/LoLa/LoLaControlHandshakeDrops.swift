import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Decides which handshake datagrams are thrown away and paces the wait so a flood cannot take a whole core.
import Darwin

/// Datagrams thrown away in a row before the wait pauses once.
let lolaHandshakeDropsPerPause = 64
let lolaHandshakeDropPauseMicroseconds: useconds_t = 1_000

/// Only the peer's host counts; an unspecified peer accepts every host.
func lolaHandshakeSenderIsPeer(_ senderHost: String, peer: String) -> Bool {
    peer.isEmpty || peer == "0.0.0.0" || lolaIPv4AddressMatches(senderHost, expected: peer)
}

/// What one handshake has thrown away. A reference, so every copy of the exchange state counts into it.
/// One handshake thread owns it.
final class LoLaHandshakeDrops {
    let peer: String
    private(set) var foreignDatagramCount = 0
    private var droppedInRow = 0

    init(peer: String = "") {
        self.peer = peer
    }

    func dropForeign() {
        foreignDatagramCount += 1
        drop()
    }

    func drop() {
        droppedInRow += 1
        guard droppedInRow >= lolaHandshakeDropsPerPause else { return }
        droppedInRow = 0
        usleep(lolaHandshakeDropPauseMicroseconds)
    }

    func accept() {
        droppedInRow = 0
    }
}
