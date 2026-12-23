// Reports when a running preview capture fails or its device goes away, so the preview never shows a dead source.
@preconcurrency import AVFoundation
import CoreAudio
import Foundation
import os

/// Why the running capture can no longer be shown as live.
enum AppCaptureFault: Equatable, Sendable {
    case runtimeError(String)
    case interrupted
    case interruptionEnded
    case disconnected
    case streamChanged
}

/// The observers of one capture; `cancel` removes all of them.
struct AppCaptureObservation {
    let cancel: @MainActor () -> Void
}

/// Watches one camera session and its device; tests replace it or post to their own notification center.
struct AppVideoFaultMonitor {
    var observe: @MainActor (
        AVCaptureSession, String, @escaping @Sendable (AppCaptureFault) -> Void
    ) -> AppCaptureObservation

    static func notifications(
        center: NotificationCenter = .default,
        deviceID: @escaping @Sendable (Any?) -> String? = { ($0 as? AVCaptureDevice)?.uniqueID }
    ) -> AppVideoFaultMonitor {
        AppVideoFaultMonitor { session, watchedDeviceID, onFault in
            let tokens = [
                center.addObserver(
                    forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil
                ) { note in
                    let error = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
                    onFault(.runtimeError(error?.localizedDescription ?? "unknown error"))
                },
                center.addObserver(
                    forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: nil
                ) { _ in onFault(.interrupted) },
                center.addObserver(
                    forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: nil
                ) { _ in onFault(.interruptionEnded) },
                center.addObserver(
                    forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: nil
                ) { note in
                    if deviceID(note.object) == watchedDeviceID {
                        onFault(.disconnected)
                    }
                }
            ]
            return AppCaptureObservation { tokens.forEach(center.removeObserver) }
        }
    }
}

/// The Core Audio calls the input device monitor needs; tests replace them so that no device is touched.
struct AppCoreAudioDeviceHAL: Sendable {
    var deviceID: @Sendable (String) throws -> AudioObjectID
    var addListener: @Sendable (AudioObjectID, AudioObjectPropertyAddress, UInt) -> OSStatus
    var removeListener: @Sendable (AudioObjectID, AudioObjectPropertyAddress, UInt) -> Void
    var isAlive: @Sendable (AudioObjectID) -> Bool
    /// The input streams and the channels in each; a change means the meter reads a different signal.
    var inputLayout: @Sendable (AudioObjectID) -> [UInt32]
}

/// Listeners get a number instead of a pointer, so a late HAL callback finds nothing instead of freed memory.
enum AppCoreAudioDeviceListeners {
    private struct Registry {
        var lastToken: UInt = 0
        var handlers: [UInt: @Sendable () -> Void] = [:]
    }

    private static let registry = OSAllocatedUnfairLock(initialState: Registry())

    static func register(_ handler: @escaping @Sendable () -> Void) -> UInt {
        registry.withLock { registry in
            registry.lastToken += 1
            registry.handlers[registry.lastToken] = handler
            return registry.lastToken
        }
    }

    static func unregister(_ token: UInt) {
        registry.withLock { $0.handlers[token] = nil }
    }

    static func fire(_ token: UInt) {
        let handler = registry.withLock { $0.handlers[token] }
        handler?()
    }
}

/// Watches whether the metered input device is still there and still has the same input streams.
struct AppInputDeviceMonitor {
    var observe: @MainActor (String, @escaping @Sendable (AppCaptureFault) -> Void) throws -> AppCaptureObservation

    static func coreAudio(_ hal: AppCoreAudioDeviceHAL = .system) -> AppInputDeviceMonitor {
        AppInputDeviceMonitor { inputUID, onFault in
            let device = try hal.deviceID(inputUID)
            let layout = hal.inputLayout(device)
            let check: @Sendable () -> Void = {
                if !hal.isAlive(device) {
                    onFault(.disconnected)
                } else if hal.inputLayout(device) != layout {
                    onFault(.streamChanged)
                }
            }
            let token = AppCoreAudioDeviceListeners.register(check)
            var added: [AudioObjectPropertyAddress] = []
            let remove: @MainActor ([AudioObjectPropertyAddress]) -> Void = { addresses in
                addresses.forEach { hal.removeListener(device, $0, token) }
                AppCoreAudioDeviceListeners.unregister(token)
            }
            for address in watchedDeviceProperties {
                let status = hal.addListener(device, address, token)
                guard status == noErr else {
                    remove(added)
                    throw AppCoreAudioInputMeterError.coreAudioStatus(status, "watch input device")
                }
                added.append(address)
            }
            // The device may have changed before the listeners were in place.
            check()
            let registered = added
            return AppCaptureObservation { remove(registered) }
        }
    }
}

private var watchedDeviceProperties: [AudioObjectPropertyAddress] {
    [
        deviceAddress(kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal),
        deviceAddress(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput),
        deviceAddress(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput)
    ]
}

private func deviceAddress(
    _ selector: AudioObjectPropertySelector,
    _ scope: AudioObjectPropertyScope
) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

private let appCoreAudioDeviceListener: AudioObjectPropertyListenerProc = { _, _, _, clientData in
    AppCoreAudioDeviceListeners.fire(UInt(bitPattern: clientData))
    return noErr
}

extension AppCoreAudioDeviceHAL {
    static let system = AppCoreAudioDeviceHAL(
        deviceID: systemDeviceID,
        addListener: { device, address, token in
            var address = address
            return AudioObjectAddPropertyListener(
                device, &address, appCoreAudioDeviceListener, UnsafeMutableRawPointer(bitPattern: token)
            )
        },
        removeListener: { device, address, token in
            var address = address
            // A device that is gone has dropped its listeners already, so the status says nothing to act on.
            _ = AudioObjectRemovePropertyListener(
                device, &address, appCoreAudioDeviceListener, UnsafeMutableRawPointer(bitPattern: token)
            )
        },
        isAlive: { device in
            var address = deviceAddress(kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal)
            var alive: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &alive) == noErr && alive != 0
        },
        inputLayout: systemInputLayout
    )
}

private func systemDeviceID(_ uid: String) throws -> AudioObjectID {
    var address = deviceAddress(kAudioHardwarePropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal)
    var qualifier = uid as CFString
    var device = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    let status = withUnsafeMutablePointer(to: &qualifier) { qualifier in
        AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address,
            UInt32(MemoryLayout<CFString>.size), qualifier, &size, &device
        )
    }
    guard status == noErr, device != kAudioObjectUnknown else {
        throw AppCoreAudioInputMeterError.inputDeviceUnavailable(uid)
    }
    return device
}

private func systemInputLayout(_ device: AudioObjectID) -> [UInt32] {
    let streams = systemPropertyData(device, deviceAddress(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput))
    let configuration = systemPropertyData(
        device, deviceAddress(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput)
    )
    var layout = streams.withUnsafeBytes { Array($0.bindMemory(to: AudioObjectID.self)) }
    guard configuration.count * MemoryLayout<UInt64>.stride >= MemoryLayout<AudioBufferList>.size else {
        return layout
    }
    configuration.withUnsafeBytes { bytes in
        let list = UnsafeMutablePointer(mutating: bytes.baseAddress!.assumingMemoryBound(to: AudioBufferList.self))
        layout += UnsafeMutableAudioBufferListPointer(list).map(\.mNumberChannels)
    }
    return layout
}

private func systemPropertyData(_ device: AudioObjectID, _ address: AudioObjectPropertyAddress) -> [UInt64] {
    var address = address
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else {
        return []
    }
    // Words, so the buffer is aligned for an AudioBufferList; the tail past `size` stays zero.
    var words = [UInt64](repeating: 0, count: (Int(size) + 7) / 8)
    let status = words.withUnsafeMutableBytes { bytes in
        AudioObjectGetPropertyData(device, &address, 0, nil, &size, bytes.baseAddress!)
    }
    return status == noErr ? words : []
}
