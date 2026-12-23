import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Builds the media evidence of a LoLa dry run and of a live session before its handshake, without the network.
enum LoLaConnectorInMemoryMedia {
    /// What a live session may show before its handshake. Nil when the configured video would need the camera.
    static func beforeHandshake(
        _ configuration: ExternalConnectorSessionConfiguration
    ) throws -> LoLaCompatibilityMediaSessionReport? {
        guard !configuration.mediaMode.hasVideo || configuration.lolaVideoPayload == .generated else {
            return nil
        }
        return try build(configuration)
    }

    /// The media a dry run shows.
    static func build(
        _ configuration: ExternalConnectorSessionConfiguration
    ) throws -> LoLaCompatibilityMediaSessionReport {
        switch configuration.role {
        case .tx:
            return try LoLaCompatibilityMediaSession.transmitReport(configuration: configuration)
        case .rx:
            let source = loLaLoopbackTransmitConfiguration(from: configuration)
            let frames = try LoLaCompatibilityMediaSession.buildTransmitFrames(
                configuration: source
            )
            return try LoLaCompatibilityMediaSession.receiveReport(
                configuration: configuration,
                encodedFrames: frames.map(\.encodedFrame)
            )
        case .txRx:
            return try LoLaCompatibilityMediaSession.bidirectionalReport(
                configuration: configuration,
                frameCountPerStream: configuration.mediaPacketCount
            )
        }
    }
}
