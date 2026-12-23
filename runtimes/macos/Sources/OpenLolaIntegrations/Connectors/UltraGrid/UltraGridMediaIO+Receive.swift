import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Preserves UltraGrid socket receive ordering while isolating bounded drain and completion policy.
import Dispatch
import Foundation

struct UltraGridBoundReceiveExchange {
    let request: UltraGridMediaReceiveRequest
    let audioSocket: Int32
    let videoSocket: Int32
    let state: UltraGridConcurrentReceiveState
    let transmitTask: UltraGridConcurrentTransmitTask
    let receiver: UltraGridSocketMediaReceiver

    func run() throws -> (transmitted: Int, received: UltraGridCompatibilityReceiveResult) {
        let outcome = try receiveOutcome()
        try waitForTransmit(outcome: outcome)
        return (transmittedCount(outcome: outcome), receiveResult(outcome: outcome))
    }

    private func receiveOutcome() throws -> UltraGridConcurrentReceiveOutcome {
        do {
            return try UltraGridFullDuplexReceiveLoop(
                request: request, audioSocket: audioSocket, videoSocket: videoSocket, state: state, receiver: receiver
            ).run()
        } catch {
            _ = transmitTask.wait(untilNanoseconds: state.snapshot().deadlineNanoseconds)
            throw error
        }
    }

    private func waitForTransmit(outcome: UltraGridConcurrentReceiveOutcome) throws {
        let deadline = state.snapshot().deadlineNanoseconds
        let completionDeadline = request.runUntilDeadline
            ? ultraGridReceiveDeadlineNanoseconds(nowNanoseconds: deadline, timeoutSeconds: 1)
            : deadline
        guard transmitTask.wait(untilNanoseconds: completionDeadline) == .success else {
            throw UltraGridCompatibilityError.receiveTimeout(
                expected: request.expectedDatagrams, actual: outcome.ledger.receivedDatagramCount
            )
        }
        if case let .failure(error)? = transmitResult(outcome: outcome) { throw error }
    }

    private func transmittedCount(outcome: UltraGridConcurrentReceiveOutcome) -> Int {
        guard case let .success(value)? = transmitResult(outcome: outcome) else { return 0 }
        return value.successfulDatagramCount
    }

    private func transmitResult(
        outcome: UltraGridConcurrentReceiveOutcome
    ) -> Result<UltraGridCompatibilityTransmitResult, Error>? {
        state.snapshot().transmitResult ?? outcome.transmitResult
    }

    private func receiveResult(outcome: UltraGridConcurrentReceiveOutcome) -> UltraGridCompatibilityReceiveResult {
        UltraGridCompatibilityReceiveResult(
            ledger: outcome.ledger,
            stopped: request.cancellation?.isCancelled ?? false
        )
    }
}

struct UltraGridFullDuplexReceiveLoop {
    let request: UltraGridMediaReceiveRequest
    let audioSocket: Int32
    let videoSocket: Int32
    let state: UltraGridConcurrentReceiveState
    let receiver: UltraGridSocketMediaReceiver

    func run() throws -> UltraGridConcurrentReceiveOutcome {
        let cipher = request.encryptionConfiguration.map(UltraGridMediaCipher.init)
        var ledger = makeLedger(cipher)
        var buffers = UltraGridReceiveBuffers()
        while true {
            let status = try checkedStatus()
            if let outcome = completedOutcome(status: status, ledger: ledger) { return outcome }
            try ultraGridReceiveAvailable(
                endpoints: UltraGridReceiveEndpoints(
                    receiver: receiver,
                    request: request,
                    audioSocket: audioSocket,
                    videoSocket: videoSocket,
                    cipher: cipher
                ),
                ledger: &ledger, buffers: &buffers, packetLimit: ultraGridSocketPerStreamDrainPacketLimit
            )
            let afterDrain = state.snapshot()
            if let outcome = completedOutcome(status: afterDrain, ledger: ledger) { return outcome }
            try wait(status: afterDrain)
        }
    }

    private func makeLedger(_ cipher: UltraGridMediaCipher?) -> UltraGridSocketReceiveEvidenceLedger {
        ultraGridReceiveLedger(request, cipher: cipher, evidenceLimit: ultraGridSocketConcurrentReceiveEvidenceLimit)
    }

    private func checkedStatus() throws -> UltraGridConcurrentReceiveState.Snapshot {
        let status = state.snapshot()
        if status.finished { state.consumeReadiness() }
        if case let .failure(error)? = status.transmitResult { throw error }
        return status
    }

    private func completedOutcome(
        status: UltraGridConcurrentReceiveState.Snapshot,
        ledger: UltraGridSocketReceiveEvidenceLedger
    ) -> UltraGridConcurrentReceiveOutcome? {
        if DispatchTime.now().uptimeNanoseconds >= status.deadlineNanoseconds
            || request.cancellation?.isCancelled == true {
            return outcome(status: status, ledger: ledger)
        }
        if request.runUntilDeadline { return nil }
        let expected = ultraGridExpectedFullDuplexReceiveCount(
            requestedDatagrams: request.expectedDatagrams, transmitResult: status.transmitResult
        )
        return ultraGridFullDuplexReceiveIsComplete(
            transmissionFinished: status.finished, expectedDatagrams: expected,
            receivedDatagramCount: ledger.receivedDatagramCount
        ) ? outcome(status: status, ledger: ledger) : nil
    }

    private func outcome(
        status: UltraGridConcurrentReceiveState.Snapshot,
        ledger: UltraGridSocketReceiveEvidenceLedger
    ) -> UltraGridConcurrentReceiveOutcome {
        UltraGridConcurrentReceiveOutcome(ledger: ledger, transmitResult: status.transmitResult)
    }

    private func wait(status: UltraGridConcurrentReceiveState.Snapshot) throws {
        let now = DispatchTime.now().uptimeNanoseconds
        guard now < status.deadlineNanoseconds else { return }
        var descriptors = [audioSocket, videoSocket]
        if !status.finished, let completion = state.readinessDescriptor { descriptors.append(completion) }
        _ = try waitForReadableSockets(
            sockets: descriptors, timeoutMicroseconds: ultraGridWaitMicroseconds(status.deadlineNanoseconds - now)
        )
    }
}

struct UltraGridStandaloneReceiveLoop {
    let request: UltraGridMediaReceiveRequest
    let audioSocket: Int32
    let videoSocket: Int32
    let receiver: UltraGridSocketMediaReceiver

    func run() throws -> UltraGridCompatibilityReceiveResult {
        let cipher = request.encryptionConfiguration.map(UltraGridMediaCipher.init)
        var ledger = makeLedger(cipher)
        let deadline = request.deadlineNanoseconds ?? ultraGridReceiveDeadlineNanoseconds(
            nowNanoseconds: DispatchTime.now().uptimeNanoseconds, timeoutSeconds: request.timeoutSeconds
        )
        var buffers = UltraGridReceiveBuffers()
        while (request.runUntilDeadline || ledger.receivedDatagramCount < request.expectedDatagrams),
              DispatchTime.now().uptimeNanoseconds < deadline, request.cancellation?.isCancelled != true {
            try ultraGridReceiveAvailable(
                endpoints: UltraGridReceiveEndpoints(
                    receiver: receiver,
                    request: request,
                    audioSocket: audioSocket,
                    videoSocket: videoSocket,
                    cipher: cipher
                ),
                ledger: &ledger, buffers: &buffers, packetLimit: packetLimit(ledger)
            )
            try waitIfNeeded(ledger: ledger, deadline: deadline)
        }
        return UltraGridCompatibilityReceiveResult(
            ledger: ledger, stopped: request.cancellation?.isCancelled ?? false
        )
    }

    private func makeLedger(_ cipher: UltraGridMediaCipher?) -> UltraGridSocketReceiveEvidenceLedger {
        ultraGridReceiveLedger(
            request,
            cipher: cipher,
            evidenceLimit: request.runUntilDeadline
                ? ultraGridSocketConcurrentReceiveEvidenceLimit
                : min(max(0, request.expectedDatagrams), ultraGridSocketConcurrentReceiveEvidenceLimit)
        )
    }

    private func packetLimit(_ ledger: UltraGridSocketReceiveEvidenceLedger) -> Int {
        request.runUntilDeadline
            ? ultraGridSocketPerStreamDrainPacketLimit
            : min(ultraGridSocketPerStreamDrainPacketLimit, max(0, request.expectedDatagrams - ledger.receivedDatagramCount))
    }

    private func waitIfNeeded(ledger: UltraGridSocketReceiveEvidenceLedger, deadline: UInt64) throws {
        guard request.runUntilDeadline || ledger.receivedDatagramCount < request.expectedDatagrams else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        guard now < deadline else { return }
        _ = try waitForReadableSockets(
            sockets: [audioSocket, videoSocket], timeoutMicroseconds: ultraGridWaitMicroseconds(deadline - now)
        )
    }
}

private func ultraGridReceiveLedger(
    _ request: UltraGridMediaReceiveRequest,
    cipher: UltraGridMediaCipher?,
    evidenceLimit: Int
) -> UltraGridSocketReceiveEvidenceLedger {
    UltraGridSocketReceiveEvidenceLedger(
        evidenceLimit: evidenceLimit,
        observer: UltraGridIncrementalReceiveObserver(
            cipher: cipher,
            previewAdapter: request.previewAdapter,
            audioPlayout: request.audioPlayout,
            countsBoundaryFramesSeparately: request.runUntilDeadline,
            nowNanoseconds: request.nowNanoseconds
        ),
        peer: request.peer,
        nowNanoseconds: request.nowNanoseconds
    )
}

/// One wait of a receive loop, short enough that a stop ends it.
private func ultraGridWaitMicroseconds(_ remainingNanoseconds: UInt64) -> UInt64 {
    max(1, min(remainingNanoseconds / 1_000, UInt64(lolaSessionCancellationPollSeconds * 1_000_000)))
}

private struct UltraGridReceiveBuffers {
    var audio: [UInt8] = []
    var video: [UInt8] = []
}

private struct UltraGridReceiveEndpoints {
    let receiver: UltraGridSocketMediaReceiver
    let request: UltraGridMediaReceiveRequest
    let audioSocket: Int32
    let videoSocket: Int32
    let cipher: UltraGridMediaCipher?
}

private func ultraGridReceiveAvailable(
    endpoints: UltraGridReceiveEndpoints,
    ledger: inout UltraGridSocketReceiveEvidenceLedger,
    buffers: inout UltraGridReceiveBuffers,
    packetLimit: Int
) throws {
    try endpoints.receiver.receiveAvailable(
        ultraGridSocketReceiveRequest(
            endpoints.request,
            socket: endpoints.audioSocket,
            cipher: endpoints.cipher,
            port: endpoints.request.audioPort,
            stream: .audio
        ),
        into: &ledger, buffer: &buffers.audio, packetLimit: packetLimit
    )
    try endpoints.receiver.receiveAvailable(
        ultraGridSocketReceiveRequest(
            endpoints.request,
            socket: endpoints.videoSocket,
            cipher: endpoints.cipher,
            port: endpoints.request.videoPort,
            stream: .video
        ),
        into: &ledger, buffer: &buffers.video, packetLimit: packetLimit
    )
}

private func ultraGridSocketReceiveRequest(
    _ request: UltraGridMediaReceiveRequest,
    socket: Int32,
    cipher: UltraGridMediaCipher?,
    port: UInt16,
    stream: LoLaCompatibilityMediaStream
) -> UltraGridSocketReceiveAvailableRequest {
    UltraGridSocketReceiveAvailableRequest(
        socket: socket, port: port, stream: stream,
        payloadRegistry: request.payloadRegistry, cipher: cipher
    )
}

/// Returns accepted datagrams and the total count observed during a receive attempt.
public struct UltraGridCompatibilityReceiveResult: Sendable {
    public var datagrams: [UltraGridCompatibilityDatagram]
    public var receivedDatagramCount: Int
    /// What was not taken: another sender's, unencrypted with encryption on, or not decodable.
    var refusals = ExternalConnectorRefusals()
    var senderTakeoverCount = 0
    /// Nil when `datagrams` is all that was received.
    var totals: UltraGridStreamTotals?
    var incrementalSummary: UltraGridIncrementalReceiveSummary?

    public init(
        datagrams: [UltraGridCompatibilityDatagram],
        receivedDatagramCount: Int? = nil
    ) {
        self.datagrams = datagrams
        self.receivedDatagramCount = receivedDatagramCount ?? datagrams.count
    }

    init(ledger: UltraGridSocketReceiveEvidenceLedger, stopped: Bool) {
        datagrams = ledger.evidence
        receivedDatagramCount = ledger.receivedDatagramCount
        refusals = ledger.refusals
        senderTakeoverCount = ledger.senderTakeoverCount
        totals = ledger.totals
        incrementalSummary = ledger.observationSummary(stopped: stopped)
    }
}
