// Owns the Core Audio meter callback storage so it outlives every HAL IOProc registration that can still call into it.
import COpenLolaAtomics
import CoreAudio
import Foundation

/// What the meter shows: true peak levels of the first channels, and how many channels the input has.
struct AppInputMeterSnapshot: Equatable, Sendable {
    var levels: [Double] = []
    var channelCount = 0
}

final class AppCoreAudioInputMeterCallbackState: @unchecked Sendable {
    static let levelChannelCount = 8
    private static let atomicLevelScale = 1_000_000.0
    /// The highest peak since the last reading, plus one; zero when no block has arrived since then.
    private let rawLevels: UnsafeMutableBufferPointer<OpenLolaAtomicUInt64>
    /// What the last reading showed. Used by the reading thread only.
    private var shownLevels = [Double](repeating: 0, count: AppCoreAudioInputMeterCallbackState.levelChannelCount)
    private var rawChannelCount = OpenLolaAtomicUInt64()
    private var callbacksActive = OpenLolaAtomicUInt64()
    private var callbacksCanReadFloat32 = OpenLolaAtomicUInt64()

    init() {
        rawLevels = UnsafeMutableBufferPointer<OpenLolaAtomicUInt64>.allocate(capacity: Self.levelChannelCount)
        rawLevels.initialize(repeating: OpenLolaAtomicUInt64())
        for index in 0..<Self.levelChannelCount {
            open_lola_atomic_u64_init(rawLevels.baseAddress!.advanced(by: index), 0)
        }
        open_lola_atomic_u64_init(&rawChannelCount, 0)
        open_lola_atomic_u64_init(&callbacksActive, 0)
        open_lola_atomic_u64_init(&callbacksCanReadFloat32, 0)
    }

    deinit {
        rawLevels.deinitialize()
        rawLevels.deallocate()
    }

    /// Returns the client-data pointer for one IOProc registration, owning a retain that `releaseRegistration()` balances.
    func retainedRegistration() -> UnsafeMutableRawPointer {
        Unmanaged.passRetained(self).toOpaque()
    }

    /// Balances one `retainedRegistration()` after the HAL has destroyed (or never created) the IOProc.
    func releaseRegistration() {
        Unmanaged.passUnretained(self).release()
    }

    func setActive(_ active: Bool, canReadFloat32: Bool) {
        open_lola_atomic_u64_store(&callbacksCanReadFloat32, active && canReadFloat32 ? 1 : 0)
        open_lola_atomic_u64_store(&callbacksActive, active ? 1 : 0)
    }

    /// Takes the highest peak of each channel since the last call, so a short peak between two readings is shown.
    /// Without a new block the levels stay as they were. Only one thread may read.
    func snapshot() -> AppInputMeterSnapshot {
        let channelCount = Int(open_lola_atomic_u64_load(&rawChannelCount))
        for index in shownLevels.indices {
            guard index < channelCount else {
                shownLevels[index] = 0
                continue
            }
            let level = rawLevels.baseAddress!.advanced(by: index)
            var stored = open_lola_atomic_u64_load(level)
            if stored > 0 {
                shownLevels[index] = Double(stored - 1) / Self.atomicLevelScale
                // Fails when the callback has just raised the peak, which the next call then shows.
                _ = open_lola_atomic_u64_compare_exchange(level, &stored, 0)
            }
        }
        let shown = min(channelCount, Self.levelChannelCount)
        return AppInputMeterSnapshot(levels: Array(shownLevels[..<shown]), channelCount: channelCount)
    }

    func clearLevels() {
        storeZeroLevels(from: 0)
        open_lola_atomic_u64_store(&rawChannelCount, 0)
    }

    /// Realtime thread: no allocation and no lock; the work is bounded by the buffers and frames that arrive.
    func update(from input: UnsafePointer<AudioBufferList>) {
        guard open_lola_atomic_u64_load(&callbacksActive) == 1 else {
            return
        }
        guard open_lola_atomic_u64_load(&callbacksCanReadFloat32) == 1 else {
            clearLevels()
            return
        }
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        var channelCount = 0
        for index in 0..<buffers.count {
            channelCount += Int(buffers[index].mNumberChannels)
        }
        if open_lola_atomic_u64_load(&rawChannelCount) != UInt64(channelCount) {
            // Peaks waiting to be read belong to other channels.
            storeZeroLevels(from: 0)
        }
        var firstChannel = 0
        for index in 0..<buffers.count {
            storeLevels(of: buffers[index], from: firstChannel)
            firstChannel += Int(buffers[index].mNumberChannels)
        }
        open_lola_atomic_u64_store(&rawChannelCount, UInt64(channelCount))
    }

    /// Stores the peaks of one interleaved buffer, whose first channel is `firstChannel` of the input.
    private func storeLevels(of buffer: AudioBuffer, from firstChannel: Int) {
        let stride = Int(buffer.mNumberChannels)
        let shown = min(stride, Self.levelChannelCount - firstChannel)
        guard shown > 0 else {
            return
        }
        let samples = buffer.mData?.assumingMemoryBound(to: Float32.self)
        // Only whole frames are read, so a size that does not fit the channel count stays inside the buffer.
        let frames = samples == nil ? 0 : Int(buffer.mDataByteSize) / MemoryLayout<Float32>.stride / stride
        for channel in 0..<shown {
            var peak = 0.0
            var sampleIndex = channel
            for _ in 0..<frames {
                let sample = Double(samples![sampleIndex])
                // A sample that is not a number is a broken signal: it counts as clipping, not as silence.
                peak = max(peak, sample.isFinite ? min(1.0, abs(sample)) : 1.0)
                sampleIndex += stride
            }
            storeLevel(peak, at: firstChannel + channel)
        }
    }

    private func storeLevel(_ level: Double, at index: Int) {
        let scaled = UInt64((level * Self.atomicLevelScale).rounded()) + 1
        let stored = rawLevels.baseAddress!.advanced(by: index)
        open_lola_atomic_u64_store(stored, max(scaled, open_lola_atomic_u64_load(stored)))
    }

    private func storeZeroLevels(from first: Int) {
        for index in min(first, Self.levelChannelCount)..<Self.levelChannelCount {
            open_lola_atomic_u64_store(rawLevels.baseAddress!.advanced(by: index), 0)
        }
    }
}

let appCoreAudioInputMeterIOProc: AudioDeviceIOProc = { _, _, inInputData, _, _, _, inClientData in
    guard let inClientData else {
        return noErr
    }
    let state = Unmanaged<AppCoreAudioInputMeterCallbackState>.fromOpaque(inClientData).takeUnretainedValue()
    state.update(from: inInputData)
    return noErr
}
