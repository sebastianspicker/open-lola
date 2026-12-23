import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Builds the LoLa UDP receive report from accepted datagrams, packet counts, and timeout state.
import Foundation

extension LoLaUdpMediaReceiveRunner {
    static func report(
        configuration: LoLaUdpMediaReceiveRunConfiguration,
        datagrams: [LoLaUdpMediaDatagram]
    ) throws -> LoLaCompatibilityMediaSessionReport {
        let encodedFrames = try datagrams.map {
            try udpDatagramWireFrame($0, configuration: configuration).encoded()
        }
        return try report(
            configuration: configuration,
            encodedFrames: encodedFrames,
            datagramCount: datagrams.count,
            countingMalformed: false
        )
    }

    /// The report of a live session: a datagram that fails a check is counted and never costs the report.
    static func liveReport(
        configuration: LoLaUdpMediaReceiveRunConfiguration,
        datagrams: [LoLaUdpMediaDatagram]
    ) -> LoLaCompatibilityMediaSessionReport {
        let encodedFrames = datagrams.compactMap {
            try? udpDatagramWireFrame($0, configuration: configuration).encoded()
        }
        do {
            var result = try report(
                configuration: configuration,
                encodedFrames: encodedFrames,
                datagramCount: datagrams.count,
                countingMalformed: true
            )
            let unframed = datagrams.count - encodedFrames.count
            if unframed > 0 {
                result.receivedMedia?.malformedDatagrams += unframed
                result.verdict = .fail
                result.runtimeError = "malformed LoLa media payloads: "
                    + "\(result.receivedMedia?.malformedDatagrams ?? unframed)"
            }
            return result
        } catch {
            return failureReport(configuration: configuration, error: error, receivedDatagramCount: datagrams.count)
        }
    }

    private static func report(
        configuration: LoLaUdpMediaReceiveRunConfiguration,
        encodedFrames: [Data],
        datagramCount: Int,
        countingMalformed: Bool
    ) throws -> LoLaCompatibilityMediaSessionReport {
        var report = try LoLaCompatibilityMediaSession.receiveReport(
            configuration: ExternalConnectorSessionConfiguration(.init(
  connector: .lola,
  role: .rx,
  peer: configuration.peer,
  outputPath: configuration.outputPath
) { input in
  input.localHost = configuration.localHost
  input.dryRun = configuration.dryRun
  input.mediaMode = configuration.mediaMode
  input.audioPort = configuration.audioPort
  input.videoPort = configuration.videoPort
  input.channels = configuration.channels
  input.sampleRateHertz = configuration.sampleRateHertz
  input.framesPerPacket = configuration.framesPerPacket
}),
            encodedFrames: encodedFrames,
            countingMalformed: countingMalformed
        )
        report.id = "lola-udp-media-rx"
        report.realLinkTransmitted = !configuration.dryRun && datagramCount > 0
        report.notes = "LoLa UDP media RX decoded \(datagramCount) payload datagrams from "
            + "\(configuration.dryRun ? "memory source" : "UDP sockets") with timeout "
            + "\(configuration.timeoutSeconds)s. PASS still requires a responding LoLa peer and "
            + "captured payload grammar."
            + (report.receivedMedia.map { " " + $0.note } ?? "")
        return report
    }

    /// `received` holds what arrived before the time was over; it stays in the report as evidence.
    static func timeoutReport(
        configuration: LoLaUdpMediaReceiveRunConfiguration,
        received: [LoLaUdpMediaDatagram] = []
    ) -> LoLaCompatibilityMediaSessionReport {
        let expectation = "Expected \(configuration.maxDatagrams) datagram(s) on "
            + "audio port \(configuration.audioPort) and video port \(configuration.videoPort) from "
            + "peer \(configuration.peer)."
        guard received.isEmpty else {
            var report = liveReport(configuration: configuration, datagrams: received)
            report.id = "lola-udp-media-rx-timeout"
            report.verdict = .fail
            report.runtimeError = String(describing: ExternalConnectorSessionError.receiveTimedOut)
            report.expectedDatagramCount = configuration.maxDatagrams
            report.notes = "LoLa UDP media RX received \(received.count) of \(configuration.maxDatagrams) "
                + "datagram(s) before timeout \(configuration.timeoutSeconds)s. \(expectation)"
                + (report.receivedMedia.map { " " + $0.note } ?? "")
            return report
        }
        return makeLoLaMediaSessionReport(LoLaCompatibilityMediaSessionReportDraft(
            id: "lola-udp-media-rx-timeout",
            role: .rx,
            mediaMode: configuration.mediaMode,
            frames: [],
            realLinkTransmitted: false,
            verdict: .fail,
            runtimeError: String(describing: ExternalConnectorSessionError.receiveTimedOut),
            localHost: configuration.localHost,
            peer: configuration.peer,
            audioPort: configuration.audioPort,
            videoPort: configuration.videoPort,
            timeoutSeconds: configuration.timeoutSeconds,
            expectedDatagramCount: configuration.maxDatagrams,
            notes: "LoLa UDP media RX received no media datagrams before timeout "
                + "\(configuration.timeoutSeconds)s. \(expectation)"
        ))
    }

    static func failureReport(
        configuration: LoLaUdpMediaReceiveRunConfiguration,
        error: Error,
        receivedDatagramCount: Int?
    ) -> LoLaCompatibilityMediaSessionReport {
        let receivedDescription = receivedDatagramCount.map { "\($0)" } ?? "unknown"
        return makeLoLaMediaSessionReport(LoLaCompatibilityMediaSessionReportDraft(
            id: "lola-udp-media-rx-failure",
            role: .rx,
            mediaMode: configuration.mediaMode,
            frames: [],
            realLinkTransmitted: !configuration.dryRun && (receivedDatagramCount ?? 0) > 0,
            verdict: .fail,
            runtimeError: String(describing: error),
            localHost: configuration.localHost,
            peer: configuration.peer,
            audioPort: configuration.audioPort,
            videoPort: configuration.videoPort,
            timeoutSeconds: configuration.timeoutSeconds,
            expectedDatagramCount: configuration.maxDatagrams,
            notes: "LoLa UDP media RX failed while receiving or validating media datagrams after "
                + "\(receivedDescription) datagram(s). Expected \(configuration.maxDatagrams) datagram(s) "
                + "on audio port \(configuration.audioPort) and video port \(configuration.videoPort) from "
                + "peer \(configuration.peer)."
        ))
    }
}

extension LoLaCompatibilityMediaSessionReport {
    /// A live session keeps only a sample of its datagrams, so its counts come from the session counters.
    /// `sent` is the report of the transmit side of the same session.
    mutating func countLiveSession(
        received: LoLaAudioReceiveFreshnessSnapshot,
        sent: LoLaCompatibilityMediaSessionReport? = nil
    ) {
        audioFrameCount = received.audioDatagrams + (sent?.audioFrameCount ?? 0)
        videoFrameCount = received.videoDatagrams + (sent?.videoFrameCount ?? 0)
        receivedMedia?.audioDatagrams = received.audioDatagrams
        receivedMedia?.videoDatagrams = received.videoDatagrams
    }
}
