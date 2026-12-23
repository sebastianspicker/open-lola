import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Coordinates release-readiness execution and its result lifecycle, keeping runtime side effects separate from protocol values and validation policy.
import Foundation
import Dispatch
import COpenLolaAtomics
import os
#if canImport(CoreAudio)
import CoreAudio
import Darwin
#endif

#if canImport(CoreAudio)
enum CoreAudioRawInputRecorder {
    static func run(
        selection: RecordingAudioCaptureSelection,
        durationSeconds: Int,
        stop: DispatchSemaphore
    ) throws -> RecordingCapturedAudio {
        let plan = try makeRecordingAudioInputPlan(selection: selection, durationSeconds: durationSeconds)
        try requireFloat32InputFormat(deviceID: plan.deviceID)
        let state = try CoreAudioRawInputState(plan: plan)
        let registration = try createRecordingAudioInputIOProc(deviceID: plan.deviceID, state: state)
        defer {
            cleanupRecordingAudioInputIOProc(deviceID: plan.deviceID, registration: registration, state: state)
        }
        return try take(
            state: state,
            durationSeconds: durationSeconds,
            stop: stop,
            device: RecordingAudioDeviceControl(
                start: { AudioDeviceStart(plan.deviceID, registration.ioProcID) },
                stop: { AudioDeviceStop(plan.deviceID, registration.ioProcID) },
                watch: { recordingAudioDeviceFault(plan: plan, uid: selection.inputUID ?? "", state: state) }
            )
        )
    }

    /// Runs the started device until the take ends. Only a failed start throws away nothing but an empty take:
    /// once it ran, whatever arrived is returned, also when the device is gone or cannot be stopped.
    static func take(
        state: CoreAudioRawInputState,
        durationSeconds: Int,
        stop: DispatchSemaphore,
        device: RecordingAudioDeviceControl
    ) throws -> RecordingCapturedAudio {
        try throwRecordingAudioStatus(device.start(), "start recording AudioDeviceIOProc")
        let fault = device.watch()
        let earlyEndReason = RecordingLiveCaptureWait.wait(
            durationSeconds: durationSeconds,
            cancellation: stop,
            started: { state.deliveredCallbacks > 0 },
            endReason: fault
        )
        let stopStatus = device.stop()
        // A callback may still run if the stop failed, so no further one may write before the take is read.
        state.invalidateCallbacks()
        var audio = state.capturedAudio()
        audio.earlyEndReason = earlyEndReason
        if stopStatus != noErr {
            os_log(.error, "AudioDeviceStop failed for recording input with status %{public}d", stopStatus)
            audio.warnings.append("Core Audio could not stop the input device (status \(stopStatus)); the take was kept")
        }
        guard !audio.data.isEmpty else {
            if let earlyEndReason {
                throw RecordingLiveCaptureError.audioTakeEndedWithoutData(earlyEndReason)
            }
            throw RecordingLiveCaptureError.audioCapturedNoBytes
        }
        return audio
    }

    // The IOProc delivers the stream's virtual format; the copy loops only understand Float32.
    private static func requireFloat32InputFormat(deviceID: AudioObjectID) throws {
        let (status, format) = coreAudioStreamFormat(deviceID, kAudioDevicePropertyScopeInput)
        try throwRecordingAudioStatus(status, "read recording input stream format")
        guard recordingInputFormatIsFloat32(format) else {
            throw RecordingLiveCaptureError.audioInputFormatUnsupported(
                "\(format.mBitsPerChannel)-bit, format flags \(format.mFormatFlags); only 32-bit float linear PCM can be recorded"
            )
        }
    }

    private static func makeRecordingAudioInputPlan(
        selection: RecordingAudioCaptureSelection,
        durationSeconds: Int
    ) throws -> RecordingAudioInputPlan {
        let inventory = try CoreAudioInventoryReader().capture()
        guard let uid = selection.inputUID,
              let device = inventory.devices.first(where: { $0.uid == uid }) else {
            throw RecordingLiveCaptureError.audioInputNotFound(selection.inputUID ?? "")
        }
        guard device.inputChannelCount > 0 else {
            throw RecordingLiveCaptureError.audioInputHasNoChannels(uid)
        }
        guard let sampleRate = selection.sampleRateHertz,
              let frames = selection.framesPerBuffer,
              let channelCount = selection.channelCount else {
            throw RecordingLiveCaptureError.audioConfigurationIncomplete
        }
        guard selection.inputChannels.allSatisfy({ $0 < device.inputChannelCount }) else {
            throw RecordingLiveCaptureError.audioChannelOutOfRange
        }
        try requireRecordingSampleRate(deviceHertz: device.nominalSampleRateHertz, requestedHertz: sampleRate)
        return RecordingAudioInputPlan(
            deviceID: AudioObjectID(device.id),
            framesPerBuffer: frames,
            channelCount: channelCount,
            inputChannels: selection.inputChannels,
            sampleFormat: selection.sampleFormat,
            durationSeconds: durationSeconds,
            sampleRateHertz: sampleRate
        )
    }

    private static func createRecordingAudioInputIOProc(
        deviceID: AudioObjectID,
        state: CoreAudioRawInputState
    ) throws -> RecordingAudioInputIOProcRegistration {
        var ioProcID: AudioDeviceIOProcID?
        let retainedState = Unmanaged.passRetained(state)
        let status = AudioDeviceCreateIOProcID(
            deviceID,
            recordingAudioInputIOProc,
            retainedState.toOpaque(),
            &ioProcID
        )
        do {
            try throwRecordingAudioStatus(status, "create recording AudioDeviceIOProcID")
        } catch {
            retainedState.release()
            throw error
        }
        guard let ioProcID else {
            retainedState.release()
            throw RecordingLiveCaptureError.audioDeviceNotRunnable
        }
        return RecordingAudioInputIOProcRegistration(ioProcID: ioProcID, retainedState: retainedState)
    }

    private static func cleanupRecordingAudioInputIOProc(
        deviceID: AudioObjectID,
        registration: RecordingAudioInputIOProcRegistration,
        state: CoreAudioRawInputState
    ) {
        state.invalidateCallbacks()
        let destroyStatus = AudioDeviceDestroyIOProcID(deviceID, registration.ioProcID)
        releaseAudioIOProcState(registration.retainedState, destroyStatus: destroyStatus)
    }
}

/// The three calls of a take, so that it can run without a device.
struct RecordingAudioDeviceControl {
    var start: () -> OSStatus
    var stop: () -> OSStatus
    /// Called once after the start; the result says between waits why the device can no longer record.
    var watch: () -> () -> String?
}

/// The same health rules as for a running session: not alive, another sample rate, or no callbacks.
private func recordingAudioDeviceFault(
    plan: RecordingAudioInputPlan,
    uid: String,
    state: CoreAudioRawInputState
) -> () -> String? {
    let watch = DirectPeerAudioDeviceWatch(
        devices: [DirectPeerAudioDeviceWatch.Device(
            role: "input", uid: uid, id: plan.deviceID, callbacks: { state.deliveredCallbacks }
        )],
        expectedRateHertz: Double(plan.sampleRateHertz),
        nowNanoseconds: DispatchTime.now().uptimeNanoseconds
    )
    return { watch.fault(nowNanoseconds: DispatchTime.now().uptimeNanoseconds)?.description }
}

private struct RecordingAudioInputPlan {
    let deviceID: AudioObjectID
    let framesPerBuffer: Int
    let channelCount: Int
    let inputChannels: [Int]
    let sampleFormat: RecordingAudioSampleFormat
    let durationSeconds: Int
    let sampleRateHertz: Int
}

private struct RecordingAudioInputIOProcRegistration {
    let ioProcID: AudioDeviceIOProcID
    let retainedState: Unmanaged<CoreAudioRawInputState>
}

final class CoreAudioRawInputState {
    private let bufferStorage: RecordingRawByteBuffer
    private let capacity: Int
    private let callbackDurationsStorage: RecordingUInt64Buffer
    private let callbackCapacity: Int
    private let framesPerBuffer: Int
    private let inputChannels: [Int]
    private let bytesPerSample: Int
    private let outputIsFloat32: Bool
    private var callbacksActive = OpenLolaAtomicUInt64()
    // The callback counts in plain values and publishes them when it is done, so that a reader never
    // touches what a still running callback changes; bytes below the published count stay as they are.
    private var writtenBytes = 0
    private var callbackCount = 0
    private var overflowedBuffers = 0
    private var frameCountMismatches = 0
    private var publishedBytes = OpenLolaAtomicUInt64()
    private var publishedCallbackCount = OpenLolaAtomicUInt64()
    private var publishedOverflowedBuffers = OpenLolaAtomicUInt64()
    private var publishedFrameCountMismatches = OpenLolaAtomicUInt64()
    private var deliveries = OpenLolaAtomicUInt64()

    init(
        framesPerBuffer: Int,
        channelCount: Int,
        inputChannels: [Int],
        sampleFormat: RecordingAudioSampleFormat,
        durationSeconds: Int,
        sampleRateHertz: Int
    ) throws {
        self.framesPerBuffer = framesPerBuffer
        self.inputChannels = inputChannels
        self.bytesPerSample = sampleFormat.bytesPerSample
        self.outputIsFloat32 = sampleFormat == .float32LittleEndian
        let size = try recordingAudioTakeSize(
            framesPerBuffer: framesPerBuffer,
            channelCount: channelCount,
            bytesPerSample: sampleFormat.bytesPerSample,
            durationSeconds: durationSeconds,
            sampleRateHertz: sampleRateHertz
        )
        self.callbackCapacity = size.callbackCount
        self.capacity = size.byteCount
        self.bufferStorage = RecordingRawByteBuffer(byteCount: capacity, alignment: 16)
        self.callbackDurationsStorage = RecordingUInt64Buffer(capacity: callbackCapacity)
        open_lola_atomic_u64_init(&callbacksActive, 1)
        open_lola_atomic_u64_init(&publishedBytes, 0)
        open_lola_atomic_u64_init(&publishedCallbackCount, 0)
        open_lola_atomic_u64_init(&publishedOverflowedBuffers, 0)
        open_lola_atomic_u64_init(&publishedFrameCountMismatches, 0)
        open_lola_atomic_u64_init(&deliveries, 0)
    }

    fileprivate convenience init(plan: RecordingAudioInputPlan) throws {
        try self.init(
            framesPerBuffer: plan.framesPerBuffer,
            channelCount: plan.channelCount,
            inputChannels: plan.inputChannels,
            sampleFormat: plan.sampleFormat,
            durationSeconds: plan.durationSeconds,
            sampleRateHertz: plan.sampleRateHertz
        )
    }

    var canRecordCallback: Bool {
        open_lola_atomic_u64_load(&callbacksActive) == 1
    }

    func invalidateCallbacks() {
        open_lola_atomic_u64_store(&callbacksActive, 0)
    }

    /// Moves with every callback, for the device watch.
    var deliveredCallbacks: UInt64 {
        open_lola_atomic_u64_load(&deliveries)
    }

    func record(input: UnsafePointer<AudioBufferList>) {
        let start = DispatchTime.now().uptimeNanoseconds
        _ = open_lola_atomic_u64_fetch_add(&deliveries, 1)
        defer {
            recordCallbackDuration(startNanoseconds: start)
            publishCounts()
        }
        let buffers = ReadOnlyAudioBufferListPointer(input)
        guard buffers.count > 0 else {
            return
        }
        let available = availableFrames(buffers)
        let frames = available // a longer callback is kept whole; the capacity check below bounds the total
        if available != framesPerBuffer {
            frameCountMismatches += 1
        }
        guard let needed = checkedRecordingAudioByteCount(
            frames: frames,
            channels: inputChannels.count,
            bytesPerSample: bytesPerSample
        ) else {
            overflowedBuffers += 1
            return
        }
        let writeEnd = writtenBytes.addingReportingOverflow(needed)
        guard !writeEnd.overflow, writeEnd.partialValue <= capacity else {
            overflowedBuffers += 1
            return
        }
        copyChannels(buffers: buffers, frames: frames, destination: bufferStorage.pointer.advanced(by: writtenBytes))
        writtenBytes += needed
    }

    // Channel numbers count across all buffers, so a split-buffer device maps the way DirectPeer maps it.
    private func availableFrames(_ buffers: ReadOnlyAudioBufferListPointer) -> Int {
        var frames: Int?
        for inputChannel in inputChannels {
            guard let location = readOnlyBufferLocation(forStableChannel: inputChannel, in: buffers) else {
                continue
            }
            let channelFrames = Int(location.buffer.mDataByteSize) / (location.channelCount * MemoryLayout<Float>.size)
            frames = min(frames ?? channelFrames, channelFrames)
        }
        return frames ?? 0
    }

    private func publishCounts() {
        open_lola_atomic_u64_store(&publishedBytes, UInt64(writtenBytes))
        open_lola_atomic_u64_store(&publishedCallbackCount, UInt64(callbackCount))
        open_lola_atomic_u64_store(&publishedOverflowedBuffers, UInt64(overflowedBuffers))
        open_lola_atomic_u64_store(&publishedFrameCountMismatches, UInt64(frameCountMismatches))
    }

    func capturedAudio() -> RecordingCapturedAudio {
        let metrics = callbackMetrics()
        return RecordingCapturedAudio(
            // The Data keeps the take buffer alive instead of copying the whole take again.
            data: Data(
                bytesNoCopy: bufferStorage.pointer,
                count: Int(open_lola_atomic_u64_load(&publishedBytes)),
                deallocator: .custom { [bufferStorage] _, _ in withExtendedLifetime(bufferStorage) {} }
            ),
            callbackP99Microseconds: metrics.p99Microseconds,
            callbackMaxMicroseconds: metrics.maxMicroseconds,
            underruns: Int(open_lola_atomic_u64_load(&publishedOverflowedBuffers)),
            frameCountMismatches: Int(open_lola_atomic_u64_load(&publishedFrameCountMismatches))
        )
    }

    private func recordCallbackDuration(startNanoseconds: UInt64) {
        guard callbackCount < callbackCapacity else {
            return
        }
        callbackDurationsStorage.pointer[callbackCount] = DispatchTime.now().uptimeNanoseconds - startNanoseconds
        callbackCount += 1
    }

    private func callbackMetrics() -> (p99Microseconds: Double?, maxMicroseconds: Double?) {
        let count = Int(open_lola_atomic_u64_load(&publishedCallbackCount))
        guard count > 0 else {
            return (nil, nil)
        }
        let durations = (0..<count).map { callbackDurationsStorage.pointer[$0] }.sorted()
        return (
            percentile(durations.map(Double.init), 0.99, rank: .nearestRank) / 1_000.0,
            Double(durations[durations.count - 1]) / 1_000.0
        )
    }

    private func copyChannels(
        buffers: ReadOnlyAudioBufferListPointer,
        frames: Int,
        destination: UnsafeMutableRawPointer
    ) {
        for (outputChannel, inputChannel) in inputChannels.enumerated() {
            guard let location = readOnlyBufferLocation(forStableChannel: inputChannel, in: buffers),
                  let source = location.buffer.mData else {
                continue
            }
            for frame in 0..<frames {
                let sourceOffset = ((frame * location.channelCount) + location.channelIndex) * MemoryLayout<Float>.size
                let destinationOffset = ((frame * inputChannels.count) + outputChannel) * bytesPerSample
                writeSample(source.loadUnaligned(fromByteOffset: sourceOffset, as: Float.self), to: destination, at: destinationOffset)
            }
        }
    }

    private func writeSample(_ sample: Float, to destination: UnsafeMutableRawPointer, at offset: Int) {
        if outputIsFloat32 {
            destination.storeBytes(of: sample, toByteOffset: offset, as: Float.self)
        } else {
            destination.storeBytes(of: recordingInt16Sample(fromFloat: sample), toByteOffset: offset, as: Int16.self)
        }
    }
}

func recordingInputFormatIsFloat32(_ format: AudioStreamBasicDescription) -> Bool {
    format.mFormatID == kAudioFormatLinearPCM
        && (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        && format.mBitsPerChannel == 32
}

/// Clamps to [-1, 1] and scales by 32767; NaN becomes silence.
func recordingInt16Sample(fromFloat sample: Float) -> Int16 {
    guard !sample.isNaN else {
        return 0
    }
    return Int16((min(1, max(-1, sample)) * 32_767).rounded())
}

private final class RecordingRawByteBuffer {
    let pointer: UnsafeMutableRawPointer

    init(byteCount: Int, alignment: Int) {
        self.pointer = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: alignment)
        memset(pointer, 0, byteCount)
    }

    deinit {
        pointer.deallocate()
    }
}

private final class RecordingUInt64Buffer {
    let pointer: UnsafeMutablePointer<UInt64>
    private let capacity: Int

    init(capacity: Int) {
        self.capacity = capacity
        self.pointer = UnsafeMutablePointer<UInt64>.allocate(capacity: capacity)
        pointer.initialize(repeating: 0, count: capacity)
    }

    deinit {
        pointer.deinitialize(count: capacity)
        pointer.deallocate()
    }
}

// swiftlint:disable:next function_parameter_count
func recordingAudioInputIOProc(
    _: AudioObjectID,
    _: UnsafePointer<AudioTimeStamp>,
    _ inInputData: UnsafePointer<AudioBufferList>,
    _: UnsafePointer<AudioTimeStamp>,
    _ outOutputData: UnsafeMutablePointer<AudioBufferList>,
    _: UnsafePointer<AudioTimeStamp>,
    _ inClientData: UnsafeMutableRawPointer?
) -> OSStatus {
    zeroRecordingAudioOutputBuffers(outOutputData)
    if let inClientData {
        let state = Unmanaged<CoreAudioRawInputState>
            .fromOpaque(inClientData)
            .takeUnretainedValue()
        if state.canRecordCallback {
            state.record(input: inInputData)
        }
    }
    return noErr
}

private func zeroRecordingAudioOutputBuffers(_ output: UnsafeMutablePointer<AudioBufferList>) {
    let buffers = UnsafeMutableAudioBufferListPointer(output)
    for buffer in buffers {
        if let data = buffer.mData, buffer.mDataByteSize > 0 {
            memset(data, 0, Int(buffer.mDataByteSize))
        }
    }
}

private func throwRecordingAudioStatus(_ status: OSStatus, _ operation: String) throws {
    guard status == noErr else {
        throw RecordingLiveCaptureError.coreAudioStatus(status, operation)
    }
}
#else
enum CoreAudioRawInputRecorder {
    static func run(
        selection: RecordingAudioCaptureSelection,
        durationSeconds: Int,
        stop: DispatchSemaphore
    ) throws -> RecordingCapturedAudio {
        _ = (selection, durationSeconds, stop)
        throw RecordingLiveCaptureError.coreAudioUnavailable
    }
}
#endif
private func checkedRecordingAudioByteCount(frames: Int, channels: Int, bytesPerSample: Int) -> Int? {
    let frameSamples = frames.multipliedReportingOverflow(by: channels)
    guard !frameSamples.overflow else {
        return nil
    }
    let byteCount = frameSamples.partialValue.multipliedReportingOverflow(by: bytesPerSample)
    guard !byteCount.overflow else {
        return nil
    }
    return byteCount.partialValue
}

/// Byte size and callback count of the in-memory audio take: one buffer per callback for the whole duration, plus two.
func recordingAudioTakeSize(
    framesPerBuffer: Int,
    channelCount: Int,
    bytesPerSample: Int,
    durationSeconds: Int,
    sampleRateHertz: Int
) throws -> (byteCount: Int, callbackCount: Int) {
    guard let bytesPerBuffer = checkedRecordingAudioByteCount(
        frames: framesPerBuffer,
        channels: channelCount,
        bytesPerSample: bytesPerSample
    ) else {
        throw RecordingLiveCaptureError.audioBufferSizingOverflow
    }
    // One second of headroom, as for video: the take counts from the first callback and ends a little late.
    let heldSeconds = durationSeconds.addingReportingOverflow(1)
    let durationProduct = heldSeconds.partialValue.multipliedReportingOverflow(by: sampleRateHertz)
    guard !heldSeconds.overflow, !durationProduct.overflow else {
        throw RecordingLiveCaptureError.audioBufferSizingOverflow
    }
    let callbackCount = max(1, durationProduct.partialValue / framesPerBuffer + 2)
    let capacityProduct = bytesPerBuffer.multipliedReportingOverflow(by: callbackCount)
    guard !capacityProduct.overflow else {
        throw RecordingLiveCaptureError.audioBufferSizingOverflow
    }
    guard capacityProduct.partialValue <= recordingTakeMemoryBudgetBytes else {
        throw RecordingLiveCaptureError.takeExceedsMemoryBudget(media: "audio", byteCount: capacityProduct.partialValue)
    }
    return (capacityProduct.partialValue, callbackCount)
}

/// The take is sized from the requested rate, so a device running at another rate would fill it early or leave it short.
func requireRecordingSampleRate(deviceHertz: Double?, requestedHertz: Int) throws {
    guard let deviceHertz, deviceHertz.rounded() == Double(requestedHertz) else {
        throw RecordingLiveCaptureError.audioSampleRateMismatch(deviceHertz: deviceHertz, requestedHertz: requestedHertz)
    }
}
