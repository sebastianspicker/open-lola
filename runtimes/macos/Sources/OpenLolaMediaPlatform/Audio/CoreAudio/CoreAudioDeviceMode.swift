// Checks and sets the sample rate and buffer size of a Core Audio device, and waits until the device reports them.
import CoreAudio
import Darwin

package func supportsSampleRate(_ device: CoreAudioDeviceInventory, _ sampleRateHertz: Int) -> Bool {
    device.availableSampleRateRanges.contains {
        Double(sampleRateHertz) >= $0.minimum && Double(sampleRateHertz) <= $0.maximum
    }
}

package func supportsFrameSize(_ device: CoreAudioDeviceInventory, _ framesPerBuffer: Int) -> Bool {
    guard let range = device.bufferFrameSizeRange else { return false }
    return Double(framesPerBuffer) >= range.minimum && Double(framesPerBuffer) <= range.maximum
}

/// The device kept another value than the one asked for.
package enum CoreAudioDeviceModeError: Error, Equatable, Sendable {
    case frameSizeRefused(requested: Int, actual: UInt32?)
    case sampleRateRefused(requested: Int, actual: Double?)
}

/// The property calls a mode change uses, so that a caller can stand in for the HAL.
package struct CoreAudioDeviceModeAccess: Sendable {
    package var setDouble: @Sendable (
        AudioObjectID, AudioObjectPropertySelector, AudioObjectPropertyScope, Double
    ) throws -> Void
    package var setUInt32: @Sendable (
        AudioObjectID, AudioObjectPropertySelector, AudioObjectPropertyScope, UInt32
    ) throws -> Void
    package var double: @Sendable (
        AudioObjectID, AudioObjectPropertySelector, AudioObjectPropertyScope
    ) -> Double?
    package var uint32: @Sendable (
        AudioObjectID, AudioObjectPropertySelector, AudioObjectPropertyScope
    ) -> UInt32?

    package init(
        setDouble: @escaping @Sendable (
            AudioObjectID, AudioObjectPropertySelector, AudioObjectPropertyScope, Double
        ) throws -> Void,
        setUInt32: @escaping @Sendable (
            AudioObjectID, AudioObjectPropertySelector, AudioObjectPropertyScope, UInt32
        ) throws -> Void,
        double: @escaping @Sendable (
            AudioObjectID, AudioObjectPropertySelector, AudioObjectPropertyScope
        ) -> Double?,
        uint32: @escaping @Sendable (
            AudioObjectID, AudioObjectPropertySelector, AudioObjectPropertyScope
        ) -> UInt32?
    ) {
        self.setDouble = setDouble
        self.setUInt32 = setUInt32
        self.double = double
        self.uint32 = uint32
    }
}

/// Sets rate and buffer size and returns what the device then reports. Restoring the old values is the caller's job.
@discardableResult
package func configureCoreAudioDevice(
    _ deviceID: AudioObjectID,
    sampleRateHertz: Int,
    framesPerBuffer: Int,
    access: CoreAudioDeviceModeAccess
) throws -> (sampleRateHertz: Double, framesPerBuffer: UInt32) {
    try access.setDouble(
        deviceID,
        kAudioDevicePropertyNominalSampleRate,
        kAudioObjectPropertyScopeGlobal,
        Double(sampleRateHertz)
    )
    try access.setUInt32(
        deviceID,
        kAudioDevicePropertyBufferFrameSize,
        kAudioObjectPropertyScopeGlobal,
        UInt32(framesPerBuffer)
    )
    // The HAL may clamp or ignore a request; a larger buffer would silently truncate to the first block.
    let actualFrames = pollReadBack(accept: { $0 == UInt32(framesPerBuffer) }) {
        access.uint32(deviceID, kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeGlobal)
    }
    guard let actualFrames, actualFrames == UInt32(framesPerBuffer) else {
        throw CoreAudioDeviceModeError.frameSizeRefused(requested: framesPerBuffer, actual: actualFrames)
    }
    let actualRate = pollReadBack(accept: { $0.map { abs($0 - Double(sampleRateHertz)) <= 0.5 } ?? false }) {
        access.double(deviceID, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal)
    }
    guard let actualRate, abs(actualRate - Double(sampleRateHertz)) <= 0.5 else {
        throw CoreAudioDeviceModeError.sampleRateRefused(requested: sampleRateHertz, actual: actualRate)
    }
    return (actualRate, actualFrames)
}

/// Core Audio applies rate and buffer changes asynchronously, so re-read for up to a second before judging. Not for RT threads.
private func pollReadBack<Value>(accept: (Value?) -> Bool, read: () -> Value?) -> Value? {
    var value = read()
    for _ in 0..<100 where !accept(value) {
        usleep(10_000)
        value = read()
    }
    return value
}
