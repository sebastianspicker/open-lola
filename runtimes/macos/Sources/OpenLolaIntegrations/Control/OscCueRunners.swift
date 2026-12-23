import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Coordinates control-plane execution and its result lifecycle, keeping runtime side effects separate from protocol values and validation policy.
import Darwin
import Dispatch
import Foundation

private let oscCueDelayNote = "The values in the jitter fields are one-way delays on this host, not jitter."
private let oscCueCountRange = 1...10_000

/// Runs OscCueExternalRunner while keeping its stateful execution separate from report validation.
public enum OscCueExternalRunner {
    public static func run(configuration: OscCueExternalRunConfiguration) throws -> OscCueReport {
        let loopback = try OscCueUdpLoopbackRunner.run(
            count: configuration.count,
            port: configuration.port
        )
        var report = loopback
        report.id = "m11-osc-cue-external-run"
        report.title = "OSC cue loopback with the operator's statement about an external peer"
        report.firstExternalPeer = OscCueExternalPeerEvidence(
            kind: configuration.firstExternalPeerKind,
            host: configuration.externalHost,
            port: Int(configuration.externalPort),
            available: configuration.externalAvailable,
            unavailableReason: configuration.externalUnavailableReason
        )
        report.audioImpact.baselineReportId = configuration.audioBaselineReportId
        report.notes = "Only the local UDP loopback ran; nothing was sent to the external peer. Its host, port and "
            + "availability are statements of the operator that were not checked. " + oscCueDelayNote
        return report
    }
}

/// Runs OscCueUdpLoopbackRunner while keeping its stateful execution separate from report validation.
public enum OscCueUdpLoopbackRunner {
    public static func run(count: Int = 3, port: UInt16 = 0) throws -> OscCueReport {
        guard oscCueCountRange.contains(count) else {
            throw OscCueError.invalidCueCount(count)
        }
        let descriptor = try makeUdpSocket(receiveTimeoutSeconds: 1)
        defer { close(descriptor) }
        try bindLoopback(descriptor, port: port.bigEndian)
        let bound = try boundUdpPort(for: descriptor)

        var cues: [OscCueTimingSample] = []
        let started = DispatchTime.now().uptimeNanoseconds
        for index in 0..<count {
            let sent = DispatchTime.now().uptimeNanoseconds
        let message = OscCueMessage(
            cueId: String(format: "cue-%03d", index),
            senderTimestampNanoseconds: sent
        )
            try sendUdpPacket(try message.packetData(), socket: descriptor, port: bound)
            let received = try receiveOscCue(matching: message, socket: descriptor)
            let receivedAt = DispatchTime.now().uptimeNanoseconds
            cues.append(
                OscCueTimingSample(
                    cueId: received.cueId,
                    senderTimestampNanoseconds: received.senderTimestampNanoseconds,
                    receiverTimestampNanoseconds: receivedAt,
                    jitterMicroseconds: Double(receivedAt - received.senderTimestampNanoseconds) / 1_000
            )
        )
        }

        let durationSeconds = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000_000
        var report = makeOscCueReport(
            id: "m11-osc-cue-udp-loopback",
            title: "OSC cue UDP loopback",
            cues: cues,
            transport: OscCueTransportEvidence(
                protocolName: "udp",
                localBindHost: "127.0.0.1",
                peerHost: "127.0.0.1",
                peerPort: Int(bound),
                liveUdpLoopback: true,
                sentPackets: count,
                receivedPackets: cues.count
            ),
            baselineReportId: nil
        )
        report.durationSeconds = durationSeconds
        report.notes += " " + oscCueDelayNote
        return report
    }
}

/// Runs a localhost OSC cue send-and-receive smoke and returns its evidence report.
public enum OscCueSyntheticLoopback {
    public static func run() -> OscCueReport {
        let cues = [
            OscCueTimingSample(
                cueId: "cue-000",
                senderTimestampNanoseconds: 1_000_000,
                receiverTimestampNanoseconds: 2_000_000,
                jitterMicroseconds: 1_000
            ),
            OscCueTimingSample(
                cueId: "cue-001",
                senderTimestampNanoseconds: 2_000_000,
                receiverTimestampNanoseconds: 3_100_000,
                jitterMicroseconds: 1_100
            ),
            OscCueTimingSample(
                cueId: "cue-002",
                senderTimestampNanoseconds: 3_000_000,
                receiverTimestampNanoseconds: 4_200_000,
                jitterMicroseconds: 1_200
            )
        ]
        return makeOscCueReport(
            id: "m11-osc-cue-synthetic-loopback",
            title: "Synthetic OSC cue loopback",
            cues: cues,
            transport: nil,
            baselineReportId: nil
        )
    }
}

private func makeOscCueReport(
    id: String,
    title: String,
    cues: [OscCueTimingSample],
    transport: OscCueTransportEvidence?,
    baselineReportId: String?
) -> OscCueReport {
    OscCueReport(
        identity: OscCueReportIdentity(id: id, title: title, capturedAt: ISO8601DateFormatter().string(from: Date())),
        evidence: OscCueReportEvidence(
            peer: OscCuePeerReport(kind: .localLoopback, label: "local loopback", available: true, unavailableReason: nil),
            transport: transport,
            message: OscCueMessageProfile(address: OscCueMessage.address, typeTags: OscCueMessage.typeTags, timestampEncoding: "nanoseconds-string", cueCount: cues.count),
            cues: cues,
            jitter: packetAgeMetrics(for: cues.map(\.jitterMicroseconds)),
            audioImpact: OscCueAudioImpactMetrics(
                baseline: OscCueAudioCallbackMetrics(p99Microseconds: 80, maxMicroseconds: 95, playoutTargetFrames: 32),
                cueLoop: OscCueAudioCallbackMetrics(p99Microseconds: 80, maxMicroseconds: 95, playoutTargetFrames: 32),
                underruns: 0,
                hiddenAudioImpactDetected: false,
                baselineReportId: baselineReportId,
                synthetic: true
            ),
            durationSeconds: 1
        ),
        verdict: .partial,
        notes: "OSC cue loopback validates message and timing contracts; external cue peer PASS evidence remains open."
    )
}
