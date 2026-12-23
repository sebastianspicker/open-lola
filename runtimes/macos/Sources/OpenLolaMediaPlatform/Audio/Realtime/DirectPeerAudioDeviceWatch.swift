// Watches the devices of a running session from outside the callback, so a lost or changed device ends it.
import CoreAudio
import Foundation

/// What is wrong with a device that should be delivering callbacks.
public enum AudioDeviceHealth: Equatable, Sendable {
    case healthy
    case notAlive
    case rateChanged(Double)
    case callbacksStopped
}

/// Time without any callback after which a device counts as stopped.
package let audioDeviceCallbackStallSeconds = 3.0

/// `elapsed` is the time since the callback counter was last seen to move. A rate that could not be read is not judged.
package func audioDeviceHealth(
    previousCallbacks: UInt64,
    currentCallbacks: UInt64,
    elapsed: TimeInterval,
    rate: Double?,
    expectedRate: Double,
    alive: Bool
) -> AudioDeviceHealth {
    guard alive else { return .notAlive }
    if let rate, abs(rate - expectedRate) > 0.5 { return .rateChanged(rate) }
    if currentCallbacks == previousCallbacks, elapsed >= audioDeviceCallbackStallSeconds {
        return .callbacksStopped
    }
    return .healthy
}

/// Names the device and the reason a session had to end.
public struct DirectPeerAudioDeviceFault: Error, Equatable, Sendable, CustomStringConvertible {
    public var role: String
    public var deviceUID: String
    public var health: AudioDeviceHealth
    public var expectedRateHertz: Double

    public var description: String { "audio \(role) device \(deviceUID): \(reason)" }

    /// For the other peer: device UIDs often contain a serial number, so they stay on this computer.
    public var peerDescription: String { "audio \(role) device: \(reason)" }

    private var reason: String {
        switch health {
        case .healthy: "no fault"
        case .notAlive: "the device is no longer available"
        case let .rateChanged(rate):
            "its sample rate changed to \(Int(rate.rounded())) Hz, the session runs at \(Int(expectedRateHertz)) Hz"
        case .callbacksStopped: "no audio callback for \(Int(audioDeviceCallbackStallSeconds)) s"
        }
    }
}

/// Checks every half second. Core Audio property reads can block while a device goes away, so they run on
/// their own queue and `fault` only looks at the last answer.
package final class DirectPeerAudioDeviceWatch: @unchecked Sendable {
    package struct Device {
        var role: String
        var uid: String
        var id: AudioObjectID
        /// Count that moves with every callback of this direction.
        var callbacks: () -> UInt64

        package init(role: String, uid: String, id: AudioObjectID, callbacks: @escaping () -> UInt64) {
            self.role = role
            self.uid = uid
            self.id = id
            self.callbacks = callbacks
        }
    }

    package struct Reading: Sendable {
        var alive: Bool
        var rateHertz: Double?
    }

    static let checkIntervalNanoseconds: UInt64 = 500_000_000

    private let devices: [Device]
    private let expectedRateHertz: Double
    private let read: @Sendable (AudioObjectID) -> Reading
    private let queue = DispatchQueue(label: "open-lola.audio-device-watch", qos: .utility)
    private let lock = NSLock()
    private var readings: [AudioObjectID: Reading] = [:]
    private var readInFlight = false
    private var seenCallbacks: [UInt64]
    private var progressNanoseconds: [UInt64]
    private var nextCheckNanoseconds: UInt64

    package init(
        devices: [Device],
        expectedRateHertz: Double,
        nowNanoseconds: UInt64,
        read: @escaping @Sendable (AudioObjectID) -> Reading = coreAudioDeviceReading
    ) {
        self.devices = devices
        self.expectedRateHertz = expectedRateHertz
        self.read = read
        seenCallbacks = devices.map { $0.callbacks() }
        progressNanoseconds = devices.map { _ in nowNanoseconds }
        nextCheckNanoseconds = nowNanoseconds &+ Self.checkIntervalNanoseconds
    }

    /// Call from one thread. Returns the fault of the first device that is not healthy.
    package func fault(nowNanoseconds: UInt64) -> DirectPeerAudioDeviceFault? {
        guard nowNanoseconds >= nextCheckNanoseconds else { return nil }
        nextCheckNanoseconds = nowNanoseconds &+ Self.checkIntervalNanoseconds
        let latest = lastReadingsAndRefresh()
        for (index, device) in devices.enumerated() {
            let callbacks = device.callbacks()
            let health = audioDeviceHealth(
                previousCallbacks: seenCallbacks[index],
                currentCallbacks: callbacks,
                elapsed: Double(nowNanoseconds &- progressNanoseconds[index]) / 1_000_000_000,
                rate: latest[device.id]?.rateHertz,
                expectedRate: expectedRateHertz,
                alive: latest[device.id]?.alive ?? true
            )
            if callbacks != seenCallbacks[index] {
                seenCallbacks[index] = callbacks
                progressNanoseconds[index] = nowNanoseconds
            }
            guard health == .healthy else {
                return DirectPeerAudioDeviceFault(
                    role: device.role, deviceUID: device.uid, health: health,
                    expectedRateHertz: expectedRateHertz
                )
            }
        }
        return nil
    }

    #if DEBUG
    /// Waits until a read that is under way has stored its answer.
    func waitForReadingForTesting() {
        queue.sync {}
    }
    #endif

    private func lastReadingsAndRefresh() -> [AudioObjectID: Reading] {
        lock.lock()
        defer { lock.unlock() }
        if !readInFlight {
            readInFlight = true
            let ids = Set(devices.map(\.id))
            queue.async { [self] in
                let fresh = Dictionary(uniqueKeysWithValues: ids.map { ($0, read($0)) })
                lock.lock()
                readings = fresh
                readInFlight = false
                lock.unlock()
            }
        }
        return readings
    }
}

/// A device that no longer answers for being alive is gone.
package func coreAudioDeviceReading(_ deviceID: AudioObjectID) -> DirectPeerAudioDeviceWatch.Reading {
    DirectPeerAudioDeviceWatch.Reading(
        alive: (uint32Property(deviceID, kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal) ?? 0) != 0,
        rateHertz: doubleProperty(
            deviceID, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal
        )
    )
}
