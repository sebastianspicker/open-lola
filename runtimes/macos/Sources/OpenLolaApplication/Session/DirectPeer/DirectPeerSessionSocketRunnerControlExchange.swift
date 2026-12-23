import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Coordinates direct-peer session execution and its result lifecycle, keeping runtime side effects separate from protocol values and validation policy.
import Dispatch
import Foundation

extension DirectPeerSessionSocketRunner {
    /// Sends the hello and capabilities, waits for the responder's, proposes and waits for the accept.
    static func completeInitiatorControlHandshake(
        runner: inout PeerSessionRunner,
        setup: inout DirectPeerSetupExchange,
        makeProposal: (inout PeerSessionRunner) throws -> SessionControlMessage
    ) throws {
        try setup.send(try runner.beginHandshake())
        try setup.receive(.hello, label: "responder handshake-1", runner: &runner)
        try setup.receive(.capabilities, label: "responder handshake-2", runner: &runner)
        try setup.send([try makeProposal(&runner)])
        try setup.receive(.sessionAccept, label: "session accept", runner: &runner)
    }

    /// Waits for the initiator and accepts its proposal. A refusal is sent to it before the error is thrown.
    static func completeResponderControlHandshake(
        runner: inout PeerSessionRunner,
        setup: inout DirectPeerSetupExchange,
        validateAccepted: (SessionConfiguration?) throws -> Void = { _ in }
    ) throws {
        var refusedProposal = false
        do {
            try setup.receive(.hello, label: "initiator handshake-1", runner: &runner)
            try setup.receive(.capabilities, label: "initiator handshake-2", runner: &runner)
            try setup.send(try runner.beginHandshake())
            var accept: SessionControlMessage?
            try setup.receive(.sessionPropose, label: "session proposal", runner: &runner) { runner, proposal in
                guard let proposerCapabilities = runner.remoteCapabilities else {
                    throw DirectPeerSessionSocketRunnerError.missingRemoteCapabilities
                }
                do {
                    accept = try runner.acceptProposal(proposal, proposerCapabilities: proposerCapabilities)
                    try validateAccepted(runner.acceptedConfiguration)
                } catch {
                    refusedProposal = true
                    throw error
                }
            }
            if let accept {
                try setup.send([accept])
            }
        } catch {
            if case SessionValidationError.peerMismatch = error {
                setup.reject(directPeerRejectionReason(error))
            } else if refusedProposal {
                setup.reject(directPeerRejectionReason(error))
            }
            throw error
        }
    }

    static func startAndExchangeMediaStart(
        runner: inout PeerSessionRunner,
        setup: inout DirectPeerSetupExchange
    ) throws {
        try runner.startMedia()
        // The peer's metadata does not show that it has this side's, so both are repeated.
        try setup.send([try latestControlMessage(from: runner, label: "media start")], keepingEarlier: true)
        try setup.receive(.mediaStart, label: "peer media start", runner: &runner)
    }

    static func exchangeMediaPauseForStopBoundary(
        runner: inout PeerSessionRunner,
        control: DirectPeerSessionControlSocket,
        remoteControl: SessionNetworkEndpoint,
        peerMediaPauseReceived: Bool,
        reason: String = "audio-video run duration complete",
        timeoutNanoseconds: UInt64 = 1_000_000_000
    ) throws {
        try runner.beginRecovery(reason: reason)
        // A network that is gone at the end must not cost the report of the run.
        let pause = try latestControlMessage(from: runner, label: "media pause")
        _ = try control.offer(datagram: DirectPeerSessionControlSocket.datagram(for: pause), to: remoteControl)
        guard !peerMediaPauseReceived else { return }

        let start = DispatchTime.now().uptimeNanoseconds
        let deadlineResult = start.addingReportingOverflow(timeoutNanoseconds)
        let deadline = deadlineResult.overflow ? UInt64.max : deadlineResult.partialValue
        repeat {
            let result = try serviceDirectPeerAVControl(
                runner: &runner,
                control: control,
                remoteControl: remoteControl
            )
            if result.stopReason != nil {
                return
            }
            Thread.sleep(forTimeInterval: 0.001)
        } while DispatchTime.now().uptimeNanoseconds < deadline
    }

    static func exchangeAudioPackets(
        runner: inout PeerSessionRunner,
        packetCount: Int,
        stopRequest: DirectPeerSessionStopRequest? = nil
    ) throws {
        let validatedPacketCount = try directPeerValidatedPacketCount(packetCount)
        stopRequest?.markMediaStarted()
        // A stop request ends either phase early; the caller still shuts the runner down and builds the report.
        for sequence in 1...validatedPacketCount where stopRequest?.isRequested != true {
            try runner.sendAudioPacket(sequenceNumber: UInt64(sequence))
        }
        for _ in 1...validatedPacketCount where stopRequest?.isRequested != true {
            try runner.receiveMediaPacket()
        }
    }

    static func exchangeTimingProbe(
        runner: inout PeerSessionRunner
    ) throws {
        try runner.sendAudioTimingProbe(sequenceNumber: 1)
        try runner.receiveMediaPacket()
    }

    static func publishAndExchangeAudioMetadata(
        first: inout PeerSessionRunner,
        firstControl: DirectPeerSessionControlSocket,
        second: inout PeerSessionRunner,
        secondControl: DirectPeerSessionControlSocket
    ) throws {
        if let firstMessage = try first.publishAudioMetadata(metadataSnapshot(for: first)) {
            try firstControl.send(firstMessage, to: secondControl.endpoint)
            try receiveControlMessage(
                ofType: .audioMetadata,
                into: &second,
                control: secondControl,
                expectedSource: firstControl.endpoint,
                label: "first audio metadata"
            )
        }
        if let secondMessage = try second.publishAudioMetadata(metadataSnapshot(for: second)) {
            try secondControl.send(secondMessage, to: firstControl.endpoint)
            try receiveControlMessage(
                ofType: .audioMetadata,
                into: &first,
                control: firstControl,
                expectedSource: secondControl.endpoint,
                label: "second audio metadata"
            )
        }
    }

    static func publishAndExchangeAudioMetadata(
        runner: inout PeerSessionRunner,
        setup: inout DirectPeerSetupExchange
    ) throws {
        if let message = try runner.publishAudioMetadata(metadataSnapshot(for: runner)) {
            try setup.send([message])
        }
        try setup.receive(.audioMetadata, label: "peer audio metadata", runner: &runner)
    }

    static func receiveControlMessage(
        ofType expectedType: SessionControlMessageType,
        into runner: inout PeerSessionRunner,
        control: DirectPeerSessionControlSocket,
        expectedSource: SessionNetworkEndpoint,
        label: String,
        maxSkippedMessages: Int = 8
    ) throws {
        for attempt in 0...maxSkippedMessages {
            let message = try control.receiveMessage(
                label: attempt == 0 ? label : "\(label) skipped-\(attempt)",
                expectedSource: expectedSource
            )
            try runner.receiveControlMessages([message])
            if message.type == expectedType {
                return
            }
        }
        throw DirectPeerSessionSocketRunnerError.missingExpectedControlMessage(label)
    }

    static func send(
        _ messages: [SessionControlMessage],
        from socket: DirectPeerSessionControlSocket,
        to endpoint: SessionNetworkEndpoint
    ) throws {
        for message in messages {
            try socket.send(message, to: endpoint)
        }
    }

    private static func latestControlMessage(
        from runner: PeerSessionRunner,
        label: String
    ) throws -> SessionControlMessage {
        guard let message = runner.controlTranscript.last else {
            throw DirectPeerSessionSocketRunnerError.missingExpectedControlMessage(label)
        }
        return message
    }

    private static func metadataSnapshot(for runner: PeerSessionRunner) -> RmeMatrixMetadataSnapshot {
        // Control-plane RME metadata is advisory stereo V1 metadata; full channel capability stays in CapabilitySet.
        let channels = Array(runner.localCapabilities.audio.channelSet.sortedByStableSourceIndex.prefix(2))
        if channels.isEmpty {
            return RmeMatrixMetadataSnapshot.unavailable(
                revision: 1,
                capturedAt: ISO8601DateFormatter().string(from: Date()),
                notes: "No Core Audio channel descriptors were available for advisory metadata."
            )
        }
        return RmeMatrixMetadataSnapshot(
            identity: .init(
                snapshotID: "\(runner.localCapabilities.peer.peerID)-control-metadata-1",
                provider: .coreAudioOnly,
                revision: 1,
                capturedAt: ISO8601DateFormatter().string(from: Date())
            ),
            provenance: .init(
                legalBasis: "Core Audio channel order and open-lola capability document",
                confidence: .highForChannelOrder,
                notes: "Advisory control-plane metadata only; audio playback does not depend on it."
            ),
            matrix: .init(channels: channels, routes: [])
        )
    }
}
