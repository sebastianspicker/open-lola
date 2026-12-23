import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Implements LoLaCoreAudioLiveBridge audio-path behavior, isolating device and sample handling from higher-level routing.
import CoreAudio
import Dispatch
import Foundation
import os

enum LoLaCoreAudioLiveBridgeError: Error, Equatable, Sendable {
    case missingCaptureDevice
    case missingPlaybackDevice
    case unsupportedDeviceSampleRate(inputUID: String, outputUID: String)
    case malformedAudioPayload(expected: Int, actual: Int)
}

struct LoLaCoreAudioLiveSnapshot: Equatable, Sendable {
    var graphSampleRateHertz: Int
    var capturedBlocks: Int
    var droppedCapturedBlocksBeforeSend: Int
    var preparedAudioPackets: Int
    var receivedAudioPackets: Int
    var queuedPlayoutBlocks: Int
    var droppedPlayoutBlocks: Int
    var playoutSequence = DecodedAudioSequenceCounts()
}

final class LoLaCoreAudioLiveBridge: @unchecked Sendable {
    private let configuration: ExternalConnectorSessionConfiguration
    let graph: DirectPeerRealtimeAudioGraph
    private let graphSampleRateHertz: Int
    private let inputDeviceID: AudioObjectID?
    private let outputDeviceID: AudioObjectID?
    let graphMode: DirectPeerRealtimeAudioGraphMode
    private let playoutSink: DecodedAudioPlayoutSink
    private let lock = NSLock()
    private var started = false
    private var txResampler: LoLaLinearPCMResampler
    private var txFloatAccumulator: [Float] = []
    private var droppedCapturedBlocksBeforeSend = 0
    private var preparedAudioPackets = 0
    /// Where the next captured block starts if none was lost before it.
    private var nextCapturedFrame: UInt64?
    private var skippedPackets = 0
    private var skippedFrameRemainder = 0

    static func makeIfRequested(
        configuration: ExternalConnectorSessionConfiguration
    ) throws -> LoLaCoreAudioLiveBridge? {
        let captureUID = try parseCoreAudioUID(configuration.audioCapture, field: "audioCapture")
        let playbackUID = try parseCoreAudioUID(configuration.audioPlayback, field: "audioPlayback")
        guard captureUID != nil || playbackUID != nil else {
            return nil
        }
        if configuration.role.transmits, captureUID == nil {
            throw LoLaCoreAudioLiveBridgeError.missingCaptureDevice
        }
        if configuration.role.receives, playbackUID == nil {
            throw LoLaCoreAudioLiveBridgeError.missingPlaybackDevice
        }
        return try LoLaCoreAudioLiveBridge(
            configuration: configuration,
            inputDeviceUID: captureUID,
            outputDeviceUID: playbackUID,
            inventory: CoreAudioInventoryReader().capture()
        )
    }

    init(
        configuration: ExternalConnectorSessionConfiguration,
        inputDeviceUID: String?,
        outputDeviceUID: String?,
        inventory: CoreAudioInventoryReport
    ) throws {
        guard !configuration.role.transmits || inputDeviceUID != nil else {
            throw LoLaCoreAudioLiveBridgeError.missingCaptureDevice
        }
        guard !configuration.role.receives || outputDeviceUID != nil else {
            throw LoLaCoreAudioLiveBridgeError.missingPlaybackDevice
        }
        let requestedInputDeviceUID = configuration.role.transmits ? inputDeviceUID : nil
        let requestedOutputDeviceUID = configuration.role.receives ? outputDeviceUID : nil
        let inputDevice = try requestedInputDeviceUID.map { try Self.device($0, in: inventory) }
        let outputDevice = try requestedOutputDeviceUID.map { try Self.device($0, in: inventory) }
        let graphMode: DirectPeerRealtimeAudioGraphMode = switch configuration.role {
        case .tx: .inputOnly
        case .rx: .outputOnly
        case .txRx: .fullDuplex
        }
        let graphSampleRate = try Self.graphSampleRate(
            configuration: configuration,
            inputDevice: inputDevice,
            outputDevice: outputDevice
        )
        let sharedUID = requestedInputDeviceUID ?? requestedOutputDeviceUID ?? ""
        let graphConfiguration = DirectPeerRealtimeAudioGraphConfiguration(
            devices: .init(
                audioDeviceUID: sharedUID,
                inputDeviceUID: requestedInputDeviceUID,
                outputDeviceUID: requestedOutputDeviceUID
            ),
            format: .init(sampleRateHertz: graphSampleRate, framesPerBuffer: configuration.framesPerPacket, channelCount: configuration.channels, sampleFormat: .float32LittleEndian),
            channelMaps: .init(input: Self.inputChannelMap(
                requestedChannels: configuration.channels,
                availableChannels: inputDevice?.inputChannelCount ?? configuration.channels
            ), output: Array(0..<configuration.channels)),
            // Four blocks bound the latency an arrival burst can add (about
            // 5.8 ms at 64 frames / 44.1 kHz) while absorbing ordinary jitter.
            // Captured blocks are sent as soon as they are there, so more room for them adds no latency; it
            // keeps the blocks of a sender that wakes late (about 11 ms at 32 frames / 48 kHz).
            buffering: .init(ringCapacityBlocks: 16, rxBufferPolicy: nil, playoutRingCapacityBlocks: 4)
        )
        _ = try DirectPeerRealtimeAudioGraph.preflight(
            configuration: graphConfiguration,
            inventory: inventory,
            mode: graphMode
        )
        self.configuration = configuration
        let graph = try DirectPeerRealtimeAudioGraph(configuration: graphConfiguration, mode: graphMode)
        self.graph = graph
        self.graphSampleRateHertz = graphSampleRate
        self.inputDeviceID = inputDevice.map { AudioObjectID($0.id) }
        self.outputDeviceID = outputDevice.map { AudioObjectID($0.id) }
        self.graphMode = graphMode
        self.playoutSink = DecodedAudioPlayoutSink(target: graph, outputRate: graphSampleRate, channels: configuration.channels, framesPerBlock: configuration.framesPerPacket)
        self.txResampler = LoLaLinearPCMResampler(
            inputRate: graphSampleRate,
            outputRate: configuration.sampleRateHertz,
            channels: configuration.channels
        )
    }

    private static func device(
        _ uid: String,
        in inventory: CoreAudioInventoryReport
    ) throws -> CoreAudioDeviceInventory {
        guard let device = inventory.devices.first(where: { $0.uid == uid }) else {
            throw DirectPeerAudioGraphError.missingDeviceUID(uid)
        }
        return device
    }

    func start() throws {
        lock.lock()
        let shouldStart = !started
        if shouldStart {
            started = true
            resetTXCaptureState()
        }
        lock.unlock()
        guard shouldStart else {
            return
        }
        do {
            switch graphMode {
            case .fullDuplex:
                guard let inputDeviceID, let outputDeviceID else { throw LoLaCoreAudioLiveBridgeError.missingCaptureDevice }
                try graph.start(inputDeviceID: inputDeviceID, outputDeviceID: outputDeviceID)
            case .inputOnly:
                guard let inputDeviceID else { throw LoLaCoreAudioLiveBridgeError.missingCaptureDevice }
                try graph.start(inputDeviceID: inputDeviceID)
            case .outputOnly:
                guard let outputDeviceID else { throw LoLaCoreAudioLiveBridgeError.missingPlaybackDevice }
                try graph.start(outputDeviceID: outputDeviceID)
            }
            playoutSink.start()
        } catch {
            lock.lock()
            started = false
            lock.unlock()
            throw error
        }
    }

    func stop() {
        lock.lock()
        let shouldStop = started
        started = false
        resetTXCaptureState()
        lock.unlock()
        if shouldStop {
            playoutSink.stop()
            let cleanupResult = graph.stop()
            if !cleanupResult.succeeded {
                os_log(
                    .error,
                    "LoLa Core Audio graph cleanup failures: %{public}@",
                    directPeerRealtimeAudioCleanupFailureSummary(cleanupResult)
                )
            }
        }
    }

    func nextLoLaAudioPayload() throws -> Data? {
        guard graphMode != .outputOnly else { return nil }
        let requiredSamples = configuration.framesPerPacket * configuration.channels
        // A late sender catches up with everything the capture ring still holds.
        while txFloatAccumulator.count < requiredSamples,
              let resampled = graph.withCapturedPayload({ block, payload in
            noteCaptureGap(before: block)
            txResampler.append(Array(payload.bindMemory(to: Float.self)))
            return txResampler.produce()
        }) {
            txFloatAccumulator.append(contentsOf: resampled)
        }
        guard txFloatAccumulator.count >= requiredSamples else {
            return nil
        }
        let block = Array(txFloatAccumulator.prefix(requiredSamples))
        txFloatAccumulator.removeFirst(requiredSamples)
        lock.lock()
        preparedAudioPackets += 1
        lock.unlock()
        return int16LittleEndianData(fromInterleavedFloat: block)
    }

    /// The callback also counts the frames of a block it had to drop, so a jump in the start frames is lost audio.
    /// Its time becomes left-out packet numbers, at the wire's sample rate.
    private func noteCaptureGap(before block: RealtimeAudioFrameBlock) {
        let expected = nextCapturedFrame ?? block.startFrame
        nextCapturedFrame = block.startFrame + UInt64(block.frameCount)
        guard block.startFrame > expected, block.frameCount > 0 else { return }
        txResampler.reset()
        txFloatAccumulator.removeAll(keepingCapacity: true)
        let lostFrames = Int(block.startFrame - expected)
        let framesPerSkip = graphSampleRateHertz * configuration.framesPerPacket
        skippedFrameRemainder += lostFrames * configuration.sampleRateHertz
        skippedPackets += skippedFrameRemainder / framesPerSkip
        skippedFrameRemainder %= framesPerSkip
        lock.lock()
        droppedCapturedBlocksBeforeSend += lostFrames / block.frameCount
        lock.unlock()
    }

    /// For the thread that takes the blocks: the next one starts the numbering.
    func discardCapturedAudio() {
        // Bounded, because the device goes on capturing.
        for _ in 0..<64 where graph.withCapturedPayload({ _, _ in true }) == nil { break }
        lock.lock()
        resetTXCaptureState()
        lock.unlock()
    }

    func takeSkippedPacketCount() -> Int {
        defer { skippedPackets = 0 }
        return skippedPackets
    }

    func nextLoLaAudioPayload(until deadline: DispatchTime) throws -> Data? {
        while DispatchTime.now().uptimeNanoseconds < deadline.uptimeNanoseconds {
            if let payload = try nextLoLaAudioPayload() {
                return payload
            }
            guard graph.waitForCapturedPayload(until: deadline) else {
                return nil
            }
        }
        return nil
    }

    /// Queues one received PCM body. The peer's frames per packet are not
    /// negotiated by LoLa, so any whole number of frames that fits one padded
    /// datagram is accepted; the playout sink re-blocks it to the local graph.
    func enqueueLoLaPlaybackPayload(_ payload: Data, sequence: UInt32? = nil, hostTimeNanoseconds: UInt64) throws {
        guard graphMode != .inputOnly else { return }
        let expected = try LoLaCompatibilityMediaModel.audioPayloadByteCount(channels: configuration.channels)
        do {
            try LoLaCompatibilityMediaCodec.validateAudioPayloadByteCount(
                payload.count,
                channels: configuration.channels
            )
        } catch {
            throw LoLaCoreAudioLiveBridgeError.malformedAudioPayload(expected: expected, actual: payload.count)
        }
        try playoutSink.enqueue(.init(payload: payload, sampleRateHertz: configuration.sampleRateHertz, channels: configuration.channels, representation: .int16LittleEndian), sequence: sequence, hostTimeNanoseconds: hostTimeNanoseconds)
    }

    var snapshot: LoLaCoreAudioLiveSnapshot {
        let graphCounters = graph.runtimeCounters()
        let playout = playoutSink.snapshot
        lock.lock()
        defer { lock.unlock() }
        return LoLaCoreAudioLiveSnapshot(
            graphSampleRateHertz: graphSampleRateHertz,
            capturedBlocks: graphCounters.capturedInputBlocks,
            droppedCapturedBlocksBeforeSend: droppedCapturedBlocksBeforeSend,
            preparedAudioPackets: preparedAudioPackets,
            receivedAudioPackets: playout.receivedBlocks,
            queuedPlayoutBlocks: playout.queuedBlocks,
            droppedPlayoutBlocks: playout.droppedBlocks,
            playoutSequence: playout.sequence
        )
    }

    private func resetTXCaptureState() {
        txResampler.reset()
        txFloatAccumulator.removeAll(keepingCapacity: true)
        nextCapturedFrame = nil
        skippedPackets = 0
        skippedFrameRemainder = 0
    }

    private static func parseCoreAudioUID(_ value: String?, field: String) throws -> String? {
        guard let value else {
            return nil
        }
        let prefix = "coreaudio:"
        guard value.hasPrefix(prefix), value.count > prefix.count else {
            throw ExternalConnectorSessionError.invalidProcessArgument(field, value)
        }
        return String(value.dropFirst(prefix.count))
    }

    private static func graphSampleRate(
        configuration: ExternalConnectorSessionConfiguration,
        inputDevice: CoreAudioDeviceInventory?,
        outputDevice: CoreAudioDeviceInventory?
    ) throws -> Int {
        let candidates = [
            configuration.sampleRateHertz,
            inputDevice?.nominalSampleRateHertz.map { Int($0.rounded()) },
            outputDevice?.nominalSampleRateHertz.map { Int($0.rounded()) },
            48_000,
        44_100
        ].compactMap { $0 }
        for candidate in stableUnique(candidates) {
            let supportedByBothDevices = [inputDevice, outputDevice].compactMap { $0 }.allSatisfy { supports($0, candidate) }
            guard supportedByBothDevices else {
                continue
            }
            return candidate
        }
        throw LoLaCoreAudioLiveBridgeError.unsupportedDeviceSampleRate(
            inputUID: inputDevice?.uid ?? "none",
            outputUID: outputDevice?.uid ?? "none"
        )
    }

    private static func inputChannelMap(requestedChannels: Int, availableChannels: Int) -> [Int] {
        guard availableChannels > 1 else {
            return Array(repeating: 0, count: requestedChannels)
        }
        return (0..<requestedChannels).map { min($0, availableChannels - 1) }
    }

    private static func supports(_ device: CoreAudioDeviceInventory, _ sampleRate: Int) -> Bool {
        device.availableSampleRateRanges.contains {
            Double(sampleRate) >= $0.minimum && Double(sampleRate) <= $0.maximum
        }
    }
}

private func stableUnique(_ values: [Int]) -> [Int] {
    var seen = Set<Int>()
    var output: [Int] = []
    for value in values where !seen.contains(value) {
        seen.insert(value)
        output.append(value)
    }
    return output
}

func int16LittleEndianData(fromInterleavedFloat samples: [Float]) -> Data {
    var data = Data()
    data.reserveCapacity(samples.count * MemoryLayout<Int16>.size)
    for sample in samples {
        let clamped = max(-1.0, min(1.0, sample))
        let intValue = Int16(clamping: Int((clamped * 32767.0).rounded()))
        var littleEndian = intValue.littleEndian
        withUnsafeBytes(of: &littleEndian) {
            data.append(contentsOf: $0)
        }
    }
    return data
}
