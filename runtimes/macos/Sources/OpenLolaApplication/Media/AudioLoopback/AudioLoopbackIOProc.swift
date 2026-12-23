import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Implements AudioLoopbackIOProc audio-path behavior, isolating device and sample handling from higher-level routing.
import CoreAudio
import Darwin
import Foundation

/// One logical channel: which device buffers it is read from and written to, and how.
private struct AudioLoopbackRoute {
    var inputBuffer: Int
    var inputChannels: Int
    var outputBuffer: Int
    var outputChannels: Int
    var plan: DirectPeerAudioChannelCopyPlan
}

/// State of the one IOProc. Everything the callback reads is built before the device starts.
final class AudioLoopbackIOProcState {
    private static let maximumRecordedCallbackIntervals = 100_000
    private static let microsecondsPerSecond = 1_000_000.0
    private static let bytesPerSample = MemoryLayout<Float>.size

    private let intervalStorage: UnsafeMutablePointer<Double>
    private let intervals: UnsafeMutableBufferPointer<Double>
    private var routes = UnsafeMutableBufferPointer<AudioLoopbackRoute>(start: nil, count: 0)
    private var inputBufferCount = 0
    private var outputBufferCount = 0
    private let inputChannelMap: [Int]
    private let outputChannelMap: [Int]
    private let timebaseNumerator: UInt64
    private let timebaseDenominator: UInt64
    private let expectedIntervalMicroseconds: Double
    private var lastHostTimeNanoseconds: UInt64 = 0
    private var intervalCount = 0
    private var missedDeadlines = 0
    private var callbackCount = 0
    private var failedCopies = 0
    private var droppedIntervalSamples = 0
    private var hostTimeConversionFailures = 0
    private var stopped = false
    private let framesPerBuffer: Int

    init(configuration: AudioLoopbackRunConfiguration) throws {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        self.timebaseNumerator = UInt64(info.numer)
        self.timebaseDenominator = UInt64(info.denom)
        self.expectedIntervalMicroseconds = (
            Double(configuration.framesPerBuffer) / Double(configuration.sampleRateHertz)
        ) * Self.microsecondsPerSecond
        self.framesPerBuffer = configuration.framesPerBuffer
        self.inputChannelMap = configuration.inputChannelMap
        self.outputChannelMap = configuration.outputChannelMap
        let expectedCallbackProduct = configuration.durationSeconds.multipliedReportingOverflow(
            by: configuration.sampleRateHertz
        )
        let uncappedExpectedCallbacks = expectedCallbackProduct.overflow
            ? Self.maximumRecordedCallbackIntervals
            : max(1, expectedCallbackProduct.partialValue / configuration.framesPerBuffer)
        let recordedCallbackCapacity = min(
            uncappedExpectedCallbacks,
            Self.maximumRecordedCallbackIntervals
        )
        let intervalCapacity = recordedCallbackCapacity + 16
        guard let rawIntervals = calloc(intervalCapacity, MemoryLayout<Double>.stride) else {
            throw AudioLoopbackRunError.callbackIntervalBufferAllocationFailed(intervalCapacity)
        }
        self.intervalStorage = rawIntervals.assumingMemoryBound(to: Double.self)
        self.intervals = UnsafeMutableBufferPointer(start: intervalStorage, count: intervalCapacity)
    }

    deinit {
        free(UnsafeMutableRawPointer(intervalStorage))
        routes.deallocate()
    }

    /// Computes the copy plan for the buffers the device really has. Call once, before the IOProc exists.
    func prepare(inputChannelsPerBuffer: [Int], outputChannelsPerBuffer: [Int]) throws {
        let planned = try zip(inputChannelMap, outputChannelMap).map { inputChannel, outputChannel in
            try route(
                from: Self.location(of: inputChannel, in: inputChannelsPerBuffer, direction: "input"),
                to: Self.location(of: outputChannel, in: outputChannelsPerBuffer, direction: "output")
            )
        }
        routes.deallocate()
        routes = .allocate(capacity: planned.count)
        _ = routes.initialize(from: planned)
        inputBufferCount = inputChannelsPerBuffer.count
        outputBufferCount = outputChannelsPerBuffer.count
    }

    private static func location(
        of channel: Int,
        in channelsPerBuffer: [Int],
        direction: String
    ) throws -> (buffer: Int, channel: Int, channels: Int) {
        var first = 0
        for (buffer, channels) in channelsPerBuffer.enumerated() where channels > 0 {
            if channel >= first, channel < first + channels {
                return (buffer, channel - first, channels)
            }
            first += channels
        }
        throw AudioLoopbackRunError.channelNotOnDevice("\(direction) channel \(channel) of \(first)")
    }

    private func route(
        from input: (buffer: Int, channel: Int, channels: Int),
        to output: (buffer: Int, channel: Int, channels: Int)
    ) throws -> AudioLoopbackRoute {
        let request = DirectPeerAudioChannelCopyPlanRequest(
            source: .init(
                channel: input.channel,
                channelCount: input.channels,
                byteCount: framesPerBuffer * input.channels * Self.bytesPerSample
            ),
            destination: .init(
                channel: output.channel,
                channelCount: output.channels,
                byteCount: framesPerBuffer * output.channels * Self.bytesPerSample
            ),
            bytesPerSample: Self.bytesPerSample,
            frameCount: framesPerBuffer
        )
        guard case .valid(let plan) = audioChannelCopyPlan(request: request) else {
            throw AudioLoopbackRunError.channelNotOnDevice("no copy plan for \(framesPerBuffer) frames")
        }
        return AudioLoopbackRoute(
            inputBuffer: input.buffer,
            inputChannels: input.channels,
            outputBuffer: output.buffer,
            outputChannels: output.channels,
            plan: plan
        )
    }

    /// The whole callback: time it, then copy the mapped channels. Unmapped outputs stay silent.
    func process(
        hostTime: UInt64,
        input: UnsafePointer<AudioBufferList>,
        output: UnsafeMutablePointer<AudioBufferList>
    ) -> Bool {
        if let hostTimeNanoseconds = nanosecondsFromHostTime(
            hostTime,
            numerator: timebaseNumerator,
            denominator: timebaseDenominator
        ) {
            recordInterval(hostTimeNanoseconds: hostTimeNanoseconds)
        } else {
            hostTimeConversionFailures += 1
        }
        callbackCount += 1
        let copied = copyMappedChannels(
            input: UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)),
            output: UnsafeMutableAudioBufferListPointer(output)
        )
        if !copied {
            failedCopies += 1
        }
        return copied
    }

    private func copyMappedChannels(
        input: UnsafeMutableAudioBufferListPointer,
        output: UnsafeMutableAudioBufferListPointer
    ) -> Bool {
        for index in 0..<output.count {
            if let data = output[index].mData {
                memset(data, 0, Int(output[index].mDataByteSize))
            }
        }
        guard !routes.isEmpty, input.count == inputBufferCount, output.count == outputBufferCount else {
            return false
        }
        // Every buffer is checked before the first byte is copied, so a failed callback is silent as a whole.
        for index in 0..<routes.count {
            guard matches(input[routes[index].inputBuffer], channels: routes[index].inputChannels),
                  matches(output[routes[index].outputBuffer], channels: routes[index].outputChannels) else {
                return false
            }
        }
        for index in 0..<routes.count {
            guard let source = input[routes[index].inputBuffer].mData,
                  let destination = output[routes[index].outputBuffer].mData else {
                return false
            }
            copyAudioChannelBytes(
                source: UnsafeRawPointer(source),
                destination: destination,
                plan: routes[index].plan,
                bytesPerSample: Self.bytesPerSample,
                frameCount: framesPerBuffer
            )
        }
        return true
    }

    private func matches(_ buffer: AudioBuffer, channels: Int) -> Bool {
        buffer.mData != nil
            && Int(buffer.mNumberChannels) == channels
            && Int(buffer.mDataByteSize) == framesPerBuffer * channels * Self.bytesPerSample
    }

    private func recordInterval(hostTimeNanoseconds: UInt64) {
        guard lastHostTimeNanoseconds > 0 else {
            lastHostTimeNanoseconds = hostTimeNanoseconds
            return
        }

        guard hostTimeNanoseconds > lastHostTimeNanoseconds else {
            droppedIntervalSamples += 1
            return
        }
        let deltaNanoseconds = hostTimeNanoseconds - lastHostTimeNanoseconds
        lastHostTimeNanoseconds = hostTimeNanoseconds
        let deltaMicroseconds = Double(deltaNanoseconds) / 1_000
        if intervalCount < intervals.count {
            intervals[intervalCount] = deltaMicroseconds
            intervalCount += 1
        } else {
            droppedIntervalSamples += 1
        }
        if deltaMicroseconds > expectedIntervalMicroseconds * 1.5 {
            missedDeadlines += 1
        }
    }

    /// An underrun is a callback that could only play silence; an overrun is a gap, in which input was lost.
    func callbackMetrics() -> EndpointCallbackMetrics {
        precondition(stopped, "AudioLoopbackIOProcState metrics must be read after AudioDeviceStop")
        var values = Array(intervals.prefix(intervalCount))
        values.sort()
        return EndpointCallbackMetrics(
            latency: .init(
                p50Microseconds: percentile(values, 0.50, rank: .roundedIndex),
                p95Microseconds: percentile(values, 0.95, rank: .roundedIndex),
                p99Microseconds: percentile(values, 0.99, rank: .roundedIndex),
                maxMicroseconds: values.last ?? 0
            ),
            events: .init(missedDeadlines: missedDeadlines, underruns: failedCopies, overruns: missedDeadlines),
            sampling: .init(
                recordedIntervalSamples: intervalCount,
                droppedIntervalSamples: droppedIntervalSamples,
                hostTimeConversionFailures: hostTimeConversionFailures
            )
        )
    }

    /// There is no network or ring in this run: blocks are callbacks, and every error is a failed copy.
    func handoffMetrics() -> RealtimeAudioHandoffMetrics {
        precondition(stopped, "AudioLoopbackIOProcState handoff metrics must be read after AudioDeviceStop")
        let copied = callbackCount - failedCopies
        let direct = inputChannelMap == outputChannelMap
        return RealtimeAudioHandoffMetrics(
            counters: .init(
                inputBlocks: copied, outputBlocks: callbackCount, networkSendBlocks: 0, networkReceiveBlocks: 0,
                droppedInputBlocks: failedCopies, droppedNetworkBlocks: 0,
                outputUnderrunBlocks: failedCopies, callbackOverrunBlocks: 0
            ),
            buffering: .init(
                latePackets: 0, maximumBufferedBlocks: 0, ringCapacityBlocks: 0, fullCaptureRingBlocks: 0,
                invalidInputBlocks: failedCopies, directInputBlocks: direct ? copied : 0,
                remappedInputBlocks: direct ? 0 : copied, packetFragmentCount: 0
            ),
            observability: .init(
                allocationWarnings: nil, maximumCaptureRingOccupancyBlocks: 0, maximumPlayoutQueueDepthBlocks: 0,
                packetizationDuration: .empty, depacketizationDuration: .empty
            ),
            completion: .init(hiddenPlayoutGrowthDetected: false, shutdownCompleted: true)
        )
    }

    func markStopped() {
        stopped = true
    }
}

// swiftlint:disable:next function_parameter_count
func audioLoopbackIOProc(
    _: AudioObjectID,
    _ inNow: UnsafePointer<AudioTimeStamp>,
    _ inInputData: UnsafePointer<AudioBufferList>,
    _: UnsafePointer<AudioTimeStamp>,
    _ outOutputData: UnsafeMutablePointer<AudioBufferList>,
    _: UnsafePointer<AudioTimeStamp>,
    _ inClientData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let inClientData else {
        return noErr
    }
    let state = Unmanaged<AudioLoopbackIOProcState>
        .fromOpaque(inClientData)
        .takeUnretainedValue()
    return state.process(hostTime: inNow.pointee.mHostTime, input: inInputData, output: outOutputData)
        ? noErr
        : kAudioHardwareBadPropertySizeError
}
