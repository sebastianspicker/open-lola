import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Keeps the shared-deadline UltraGrid exchange orchestration separate from report composition.
import Foundation

struct UltraGridRuntimeMediaExchangeContext {
    let configuration: ExternalConnectorSessionConfiguration
    let transmitter: any UltraGridCompatibilityMediaTransmitting
    let receiver: any UltraGridCompatibilityMediaReceiving
    let mediaProvider: any UltraGridMediaProviding
    let payloadRegistry: UltraGridRTPPayloadRegistry
    let fullDuplexLifecycleLease: UltraGridProviderLifecycleLease?
    let previewAdapter: UltraGridRawVideoPreviewAdapter?
    let audioPlayout: (any UltraGridReceiveAudioPlayout)?
    let deadline: UltraGridRuntimeDeadline?
    let clock: (any UltraGridMonotonicClock)?
    let cancellation: LoLaSessionCancellation?
    let ledger: UltraGridGeneratedDatagramLedger

    init(
        configuration: ExternalConnectorSessionConfiguration,
        transmitter: any UltraGridCompatibilityMediaTransmitting,
        receiver: any UltraGridCompatibilityMediaReceiving,
        mediaProvider: any UltraGridMediaProviding,
        payloadRegistry: UltraGridRTPPayloadRegistry,
        fullDuplexLifecycleLease: UltraGridProviderLifecycleLease?,
        previewAdapter: UltraGridRawVideoPreviewAdapter?,
        audioPlayout: (any UltraGridReceiveAudioPlayout)?,
        durationDeadline: UltraGridRuntimeDeadline?,
        clock: (any UltraGridMonotonicClock)?,
        cancellation: LoLaSessionCancellation? = nil
    ) throws {
        self.cancellation = cancellation
        self.configuration = configuration
        self.transmitter = transmitter
        self.receiver = receiver
        self.mediaProvider = mediaProvider
        self.payloadRegistry = payloadRegistry
        self.fullDuplexLifecycleLease = fullDuplexLifecycleLease
        self.previewAdapter = previewAdapter
        self.audioPlayout = audioPlayout
        deadline = configuration.usesDurationBoundedRuntime
            ? durationDeadline ?? UltraGridRuntimeDeadline(timeoutSeconds: configuration.durationSeconds)
            : nil
        self.clock = configuration.usesDurationBoundedRuntime
            ? clock ?? UltraGridSystemMonotonicClock()
            : clock
        ledger = UltraGridGeneratedDatagramLedger()
    }

    func run() throws -> UltraGridCompatibilityRunner.RuntimeMediaExchange {
        let exchange = try exchangeResult()
        return try makeExchange(transmitted: exchange.transmitted, receiveResult: exchange.receiveResult)
    }

    private func exchangeResult() throws -> (transmitted: Int, receiveResult: UltraGridCompatibilityReceiveResult) {
        if configuration.role.transmits && configuration.role.receives { return try fullDuplexExchange() }
        if configuration.role.transmits { return try transmitOnlyExchange() }
        return try receiveOnlyExchange()
    }

    private func fullDuplexExchange() throws -> (transmitted: Int, receiveResult: UltraGridCompatibilityReceiveResult) {
        var request = try UltraGridCompatibilityRunner.receiveRequest(
            configuration: configuration, expectedReceiveCount: 0, payloadRegistry: payloadRegistry,
            deadlineNanoseconds: deadline?.deadlineNanoseconds,
            previewAdapter: previewAdapter, audioPlayout: audioPlayout
        )
        request.cancellation = cancellation
        let result = try receiver.receiveWhileBound(
            request,
            transmit: transmit
        )
        return (result.transmitted, result.received)
    }

    private func transmitOnlyExchange() throws -> (transmitted: Int, receiveResult: UltraGridCompatibilityReceiveResult) {
        (try transmit().successfulDatagramCount, UltraGridCompatibilityReceiveResult(datagrams: []))
    }

    private func receiveOnlyExchange() throws -> (transmitted: Int, receiveResult: UltraGridCompatibilityReceiveResult) {
        let expected = configuration.usesDurationBoundedRuntime
            ? 0
            : try UltraGridCompatibilityRunner.expectedReceiveDatagramCount(configuration)
        var request = try UltraGridCompatibilityRunner.receiveRequest(
            configuration: configuration, expectedReceiveCount: expected, payloadRegistry: payloadRegistry,
            deadlineNanoseconds: deadline?.deadlineNanoseconds,
            previewAdapter: previewAdapter, audioPlayout: audioPlayout
        )
        request.cancellation = cancellation
        let result = try receiver.receiveResult(request)
        return (0, result)
    }

    private func transmit() throws -> UltraGridCompatibilityTransmitResult {
        defer { fullDuplexLifecycleLease?.finish() }
        let concurrent = transmitter is any UltraGridStreamIndependentTransmitting
        let successful = try transmitter.transmitGenerated(localHost: configuration.localHost, peer: configuration.peer) { emit in
            ledger.videoFailure = try UltraGridCompatibilityDatagramBuilder.forEachDatagram(
                configuration: configuration,
                mediaProvider: mediaProvider,
                deadline: deadline,
                clock: clock,
                cancellation: cancellation,
                emitsStreamsConcurrently: concurrent
            ) { datagram in
                ledger.record(datagram)
                try emit(datagram)
            }
        }
        return UltraGridCompatibilityTransmitResult(
            successfulDatagramCount: successful,
            attemptedDatagramCount: ledger.snapshot().attempted
        )
    }

    private func makeExchange(
        transmitted: Int,
        receiveResult: UltraGridCompatibilityReceiveResult
    ) throws -> UltraGridCompatibilityRunner.RuntimeMediaExchange {
        let generated = ledger.snapshot()
        let expected = try expectedReceiveCount(generated: generated)
        return UltraGridCompatibilityRunner.RuntimeMediaExchange(
            expectedReceiveCount: expected,
            transmittedDatagramCount: transmitted,
            receivedDatagrams: receiveResult.datagrams,
            receivedDatagramCount: receiveResult.receivedDatagramCount,
            reportDatagrams: configuration.role.receives ? receiveResult.datagrams : generated.evidence,
            receiveSummary: receiveResult.incrementalSummary,
            refusals: receiveResult.refusals,
            senderTakeoverCount: receiveResult.senderTakeoverCount,
            totals: configuration.role.receives ? receiveResult.totals : ledger.totals,
            attemptedDatagramCount: generated.attempted,
            videoSendFailure: ledger.videoFailure
        )
    }

    private func expectedReceiveCount(generated: (attempted: Int, evidence: [UltraGridCompatibilityDatagram])) throws -> Int {
        // A run bounded by its duration has no datagram count to reach.
        guard configuration.role.receives, !configuration.usesDurationBoundedRuntime else { return 0 }
        if configuration.role.transmits { return generated.attempted }
        return try UltraGridCompatibilityRunner.expectedReceiveDatagramCount(configuration)
    }
}
