import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Fills the TCP hub handshake section of a JackTrip report, which no session performs.
import Foundation
extension JackTripCompatibilityRunner {
    /// Hub mode has no native runtime, so no session performs a handshake and the report claims none.
    static func tcpHandshakeReport() -> JackTripTCPHandshakeReport {
        JackTripTCPHandshakeReport(
            mode: .none,
            state: .notApplicable,
            clientUDPPort: 0,
            serverUDPPort: 0,
            remoteClientName: nil,
            clientRequestByteCount: 0,
            serverResponseByteCount: 0,
            credentialFrameByteCount: 0,
            notes: "TCP hub handshake is disabled for this JackTrip session."
        )
    }
}
