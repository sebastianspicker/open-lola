// Exchanges readiness, sends timed audio blocks, and drains socket input under fixed deadlines for the MADI full-duplex transport.
import Darwin
import Dispatch
import Foundation

/// Executes a bounded madi full duplex socket run and returns accountable MADI full-duplex transport evidence.
public enum MadiFullDuplexSocketRunner {
    public static func run(
        configuration: MadiFullDuplexSessionConfiguration,
        receiverDriftFramesPerPacket: Int = 0
    ) throws -> MadiFullDuplexReport {
        try configuration.validate()

        let socket = try configuredSocket(for: configuration)
        defer { close(socket) }
        var session = try startedSession(configuration: configuration)
        var receiveBuffer = [UInt8](repeating: 0, count: configuration.maxTransmissionUnitBytes)

        let modes = try MadiFullDuplexSocketModes(configuration: configuration)

        let readiness = try MadiFullDuplexReadiness(configuration: configuration)
        try readiness.waitForPeer(
            socket: socket,
            timeoutSeconds: configuration.peerBindTimeoutSeconds,
            peerID: configuration.remotePeerID,
            isPeerAudio: { data in
                (try? UdpPcmV2Packet.decode(data)).map(session.acceptsRemoteFormat) ?? false
            },
            buffer: &receiveBuffer
        )
        try runPacketLoop(
            socket: socket,
            session: &session,
            configuration: configuration,
            localMode: modes.local,
            readiness: readiness,
            receiveBuffer: &receiveBuffer
        )
        try drainRemotePackets(
            socket: socket,
            session: &session,
            configuration: configuration,
            readiness: readiness,
            expectedCompletedBlocks: configuration.packetCount
        )

        try applyDriftSimulation(
            to: &session,
            configuration: configuration,
            remoteMode: modes.remote,
            receiverDriftFramesPerPacket: receiverDriftFramesPerPacket
        )
        let report = makeNetworkRuntimeReport(configuration: configuration, session: session)
        try report.validate()
        return report
    }

    private static func configuredSocket(for configuration: MadiFullDuplexSessionConfiguration) throws -> Int32 {
        let socket = try makeUdpSocket(
            receiveTimeoutSeconds: 1,
            bufferProfile: .realtimeAudio
        )
        try bindIPv4(
            socket,
            host: configuration.localEndpoint.host,
            port: configuration.localEndpoint.port.bigEndian
        )
        try setNonBlocking(socket)
        return socket
    }

    private static func startedSession(
configuration: MadiFullDuplexSessionConfiguration
) throws -> MadiFullDuplexSession {
        var session = try MadiFullDuplexSession(configuration: configuration)
        try session.start()
        return session
    }

    private static func applyDriftSimulation(
        to session: inout MadiFullDuplexSession,
        configuration: MadiFullDuplexSessionConfiguration,
        remoteMode: AudioTransportMode,
        receiverDriftFramesPerPacket: Int
    ) throws {
        let simulation = try MadiFullDuplexClockDriftSimulator.run(
            sampleCount: max(2, configuration.packetCount),
            senderFrameStep: remoteMode.framesPerPacket,
            receiverFrameStep: remoteMode.framesPerPacket + receiverDriftFramesPerPacket,
            correctionPolicy: configuration.correctionPolicy
        )
        session.applyDriftSimulation(simulation)
    }

    private static func makeNetworkRuntimeReport(
        configuration: MadiFullDuplexSessionConfiguration,
        session: MadiFullDuplexSession
    ) -> MadiFullDuplexReport {
        MadiFullDuplexReport(
            id: "m05-madi-full-duplex-network-run",
            title: "M05 MADI full-duplex UDP runtime run",
            capturedAt: ISO8601DateFormatter().string(from: Date()),
            runMode: .networkRuntime,
            localPeerID: configuration.localPeerID,
            remotePeerID: configuration.remotePeerID,
            localEndpoint: configuration.localEndpoint,
            remoteEndpoint: configuration.remoteEndpoint,
            audioPair: configuration.audioPair,
            metrics: session.metrics,
            receiverMix: receiverMixEvidence(
                configuration: configuration,
                metrics: session.metrics,
                lastAppliedRevision: session.lastReceiverMixRevision,
                outputChannelCount: session.lastReceiverOutputChannelCount
            ),
            verdict: .partial,
            notes: "Socket-backed UDP PCM v2 model run using synthetic capture payloads and a model render "
                + "callback. It did not exercise ADC/interface input, Core Audio capture/output, DAC/interface "
                + "output, or physical MADI end-to-end latency. Packetized model fragments and kernel-accepted "
                + "socket fragments are reported separately. PASS still requires physical two-peer RME MADI "
                + "Core Audio evidence and packet capture."
        )
    }

    private static func runPacketLoop(
        socket: Int32,
        session: inout MadiFullDuplexSession,
        configuration: MadiFullDuplexSessionConfiguration,
        localMode: AudioTransportMode,
        readiness: MadiFullDuplexReadiness,
        receiveBuffer: inout [UInt8]
    ) throws {
        let intervalNanoseconds = packetIntervalNanoseconds(
            UdpPcmPacketMode(
                sampleRateHertz: localMode.sampleRateHertz,
                framesPerPacket: localMode.framesPerPacket,
                channelCount: localMode.channelCount,
                sampleFormat: localMode.sampleFormat
            )
        )
        let context = MadiFullDuplexPacketLoopContext(
            socket: socket,
            configuration: configuration,
            localMode: localMode,
            readiness: readiness
        )
        var slotStartNanoseconds = DispatchTime.now().uptimeNanoseconds
        var skippedSlots = 0

        for index in 0..<configuration.packetCount {
            let timing = madiRealtimeSlotTiming(
                nowNanoseconds: DispatchTime.now().uptimeNanoseconds,
                scheduledStartNanoseconds: slotStartNanoseconds,
                intervalNanoseconds: intervalNanoseconds
            )
            slotStartNanoseconds = timing.nextSlotStartNanoseconds
            guard timing.shouldTransmit else {
                session.recordSocketDeadlineDrop()
                skippedSlots += 1
                continue
            }
            try playSkippedSlots(
                skippedSlots,
                socket: socket,
                session: &session,
                deadlineNanoseconds: timing.nextSlotStartNanoseconds,
                readiness: readiness,
                receiveBuffer: &receiveBuffer
            )
            skippedSlots = 0
            try runPacketLoopIteration(
                index: index,
                timing: timing,
                context: context,
                session: &session,
                receiveBuffer: &receiveBuffer
            )
        }
        // Slots skipped at the very end count as well; what arrives now is still played below.
        try playSkippedSlots(
            skippedSlots,
            socket: socket,
            session: &session,
            deadlineNanoseconds: DispatchTime.now().uptimeNanoseconds + intervalNanoseconds,
            readiness: readiness,
            receiveBuffer: &receiveBuffer
        )
    }

    /// Playout time went on while this host skipped slots: what arrived meanwhile is played, and every other
    /// skipped slot is an underrun. Without this, playout would stay behind, and a peer that skipped the same
    /// slots would from then on be too far ahead for the receive buffer.
    static func playSkippedSlots(
        _ skippedSlots: Int,
        socket: Int32,
        session: inout MadiFullDuplexSession,
        deadlineNanoseconds: UInt64,
        readiness: MadiFullDuplexReadiness,
        receiveBuffer: inout [UInt8]
    ) throws {
        guard skippedSlots > 0 else { return }
        var rendered = 0
        var drained = drainBatchLimit
        while drained == drainBatchLimit {
            let batch = try drainAvailable(
                socket: socket,
                session: &session,
                deadlineNanoseconds: deadlineNanoseconds,
                readiness: readiness,
                receiveBuffer: &receiveBuffer
            )
            drained = batch.drained
            rendered += batch.rendered
        }
        for _ in 0..<max(0, skippedSlots - rendered) {
            _ = try session.renderRemoteAudioCallback()
        }
    }

    private static func runPacketLoopIteration(
        index: Int,
        timing: MadiRealtimeSlotTiming,
        context: MadiFullDuplexPacketLoopContext,
        session: inout MadiFullDuplexSession,
        receiveBuffer: inout [UInt8]
    ) throws {
        sleepUntilUptimeNanoseconds(timing.sendNotBeforeNanoseconds)
        let senderFrameIndex = UInt64(index * context.localMode.framesPerPacket)
        _ = try session.captureLocalPayload(
            startFrame: senderFrameIndex,
            hostTimeNanoseconds: DispatchTime.now().uptimeNanoseconds,
            payload: SyntheticAudioPayload.make(
                seed: index,
                byteCount: context.localMode.payloadByteCount
            )
        )
        let packets = try session.sendNextLocalPackets()
        let sendResult = try sendMadiAudioBlock(packets) { encoded in
            try trySendDatagram(
                encoded,
                socket: context.socket,
                host: context.configuration.remoteEndpoint.host,
                port: context.configuration.remoteEndpoint.port.bigEndian,
                nonBlocking: true
            )
        }
        session.recordSocketTransmit(
            sentFragments: sendResult.sentFragments,
            droppedForBackpressure: sendResult.droppedForBackpressure
        )
        let renderAttempted = try drainUntil(
            socket: context.socket,
            session: &session,
            deadlineNanoseconds: timing.nextSlotStartNanoseconds,
            readiness: context.readiness,
            receiveBuffer: &receiveBuffer
        )
        if !renderAttempted {
            _ = try session.renderRemoteAudioCallback()
        }
        sleepUntilUptimeNanoseconds(timing.nextSlotStartNanoseconds)
    }

    private static let tailQuietNanoseconds: UInt64 = 250_000_000

    /// Plays what is still on its way after the last block was sent. The peer's stream ends here, so a turn
    /// without anything to play is no underrun, and a lost block must not keep the wait going.
    private static func drainRemotePackets(
        socket: Int32,
        session: inout MadiFullDuplexSession,
        configuration: MadiFullDuplexSessionConfiguration,
        readiness: MadiFullDuplexReadiness,
        expectedCompletedBlocks: Int
    ) throws {
        var receiveBuffer = [UInt8](repeating: 0, count: readiness.receiveByteCount)
        let deadline = DispatchTime.now().uptimeNanoseconds + 1_000_000_000
        var quietDeadline = DispatchTime.now().uptimeNanoseconds + tailQuietNanoseconds
        var receivedFragments = session.metrics.receivedFragments
        while DispatchTime.now().uptimeNanoseconds < min(deadline, quietDeadline)
            && session.metrics.renderedReceiveBlocks < expectedCompletedBlocks {
            let renderAttempted = try drainUntil(
                socket: socket,
                session: &session,
                deadlineNanoseconds: DispatchTime.now().uptimeNanoseconds + 1_000_000,
                readiness: readiness,
                receiveBuffer: &receiveBuffer
            )
            if session.metrics.receivedFragments != receivedFragments {
                receivedFragments = session.metrics.receivedFragments
                quietDeadline = DispatchTime.now().uptimeNanoseconds + tailQuietNanoseconds
            }
            if !renderAttempted, session.hasBufferedRemoteBlocks {
                _ = try session.renderRemoteAudioCallback()
            }
        }
    }

    private static func drainUntil(
        socket: Int32,
        session: inout MadiFullDuplexSession,
        deadlineNanoseconds: UInt64,
        readiness: MadiFullDuplexReadiness,
        receiveBuffer: inout [UInt8]
    ) throws -> Bool {
        var renderAttempted = false
        while DispatchTime.now().uptimeNanoseconds < deadlineNanoseconds {
            try waitForReadableMadiSocket(socket, deadlineNanoseconds: deadlineNanoseconds)
            let batch = try drainAvailable(
                socket: socket,
                session: &session,
                deadlineNanoseconds: deadlineNanoseconds,
                readiness: readiness,
                receiveBuffer: &receiveBuffer
            )
            renderAttempted = renderAttempted || batch.rendered > 0
        }
        return renderAttempted
    }

    private static let drainBatchLimit = 64

    /// Takes what the socket already holds, at most one batch, and plays every block that it completes.
    private static func drainAvailable(
        socket: Int32,
        session: inout MadiFullDuplexSession,
        deadlineNanoseconds: UInt64,
        readiness: MadiFullDuplexReadiness,
        receiveBuffer: inout [UInt8]
    ) throws -> (drained: Int, rendered: Int) {
        var drained = 0
        var rendered = 0
        while drained < drainBatchLimit,
              DispatchTime.now().uptimeNanoseconds < deadlineNanoseconds,
              let datagram = try receiveDatagramWithSourceIfAvailable(
            socket: socket,
            byteCount: readiness.receiveByteCount,
            buffer: &receiveBuffer
        ) {
            drained += 1
            let data = datagram.data
            if MadiFullDuplexReadiness.isReadinessDatagram(data) {
                // The peer is still waiting if it announces: answer, also while audio already arrives.
                try readiness.answer(datagram)
                continue
            }
            let packet: UdpPcmV2Packet
            do {
                packet = try UdpPcmV2Packet.decode(data)
            } catch {
                session.recordMalformedDatagram()
                continue
            }
            let results: [MadiReceivePacketResult]
            do {
                results = try session.receiveRemotePackets(
                    [packet],
                    receivedAtHostTimeNanoseconds: DispatchTime.now().uptimeNanoseconds
                )
            } catch let error as MadiReceiveError where error.isRemoteInputError {
                session.recordMalformedDatagram()
                continue
            }
            if results.contains(.queued) {
                _ = try session.renderRemoteAudioCallback()
                rendered += 1
            }
        }
        return (drained, rendered)
    }

}

private struct MadiFullDuplexPacketLoopContext {
    var socket: Int32
    var configuration: MadiFullDuplexSessionConfiguration
    var localMode: AudioTransportMode
    var readiness: MadiFullDuplexReadiness
}

struct MadiRealtimeSlotTiming: Equatable, Sendable {
    var shouldTransmit: Bool
    var sendNotBeforeNanoseconds: UInt64
    var nextSlotStartNanoseconds: UInt64
}

func madiRealtimeSlotTiming(
    nowNanoseconds: UInt64,
    scheduledStartNanoseconds: UInt64,
    intervalNanoseconds: UInt64
) -> MadiRealtimeSlotTiming {
    let interval = max(1, intervalNanoseconds)
    let scheduledEnd = saturatedMadiNanosecondSum(scheduledStartNanoseconds, interval)
    guard nowNanoseconds < scheduledEnd else {
        return MadiRealtimeSlotTiming(
            shouldTransmit: false,
            sendNotBeforeNanoseconds: nowNanoseconds,
            // Preserve the original absolute schedule. The caller advances one
            // logical slot per iteration, dropping every expired quantum
            // instead of stretching the session or bursting stale audio.
            nextSlotStartNanoseconds: scheduledEnd
        )
    }
    return MadiRealtimeSlotTiming(
        shouldTransmit: true,
        sendNotBeforeNanoseconds: scheduledStartNanoseconds,
        nextSlotStartNanoseconds: scheduledEnd
    )
}

private func saturatedMadiNanosecondSum(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
    lhs > UInt64.max - rhs ? UInt64.max : lhs + rhs
}

struct MadiSocketAudioBlockSendResult: Equatable, Sendable {
    var sentFragments: Int
    var droppedForBackpressure: Bool
}

func sendMadiAudioBlock(
    _ packets: [UdpPcmV2Packet],
    send: (Data) throws -> UdpDatagramSendResult
) throws -> MadiSocketAudioBlockSendResult {
    var sentFragments = 0
    for packet in packets {
        guard try send(packet.encoded()) == .sent else {
            return MadiSocketAudioBlockSendResult(
                sentFragments: sentFragments,
                droppedForBackpressure: true
            )
        }
        sentFragments += 1
    }
    return MadiSocketAudioBlockSendResult(
        sentFragments: sentFragments,
        droppedForBackpressure: false
    )
}

private struct MadiFullDuplexSocketModes {
    var local: AudioTransportMode
    var remote: AudioTransportMode

    init(configuration: MadiFullDuplexSessionConfiguration) throws {
        local = try configuration.audioPair.localSendMode(
            maxTransmissionUnitBytes: configuration.maxTransmissionUnitBytes,
            maxFragmentsPerDeadline: configuration.maxFragmentsPerDeadline,
            metadataRevision: configuration.metadataRevision
        )
        remote = try configuration.audioPair.remoteReceiveMode(
            maxTransmissionUnitBytes: configuration.maxTransmissionUnitBytes,
            maxFragmentsPerDeadline: configuration.maxFragmentsPerDeadline,
            metadataRevision: configuration.metadataRevision,
            rxBufferProfile: configuration.rxBufferProfile
        )
    }
}
