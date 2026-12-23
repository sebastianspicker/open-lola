import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Executes an audio loopback run with device-state capture, bounded cleanup, and a report that exposes every restoration failure.
import CoreAudio
import Darwin
import Foundation
import os

/// Executes a bounded audio loopback kind run and returns accountable CoreAudio loopback routing evidence.
public enum AudioLoopbackRunnerKind: String, Codable, Equatable, Sendable {
    case audioDeviceIOProc
    case auhal
}

/// Defines `blockedPreflight` and `completed` states used to make audio loopback run state decisions in CoreAudio loopback routing.
public enum AudioLoopbackRunState: String, Codable, Equatable, Sendable {
    case blockedPreflight
    case completed
}

struct AudioLoopbackSavedDeviceSettings {
    let sampleRate: Double?
    let frames: UInt32?
}

/// Reports device, format, channel and allocation failures that stop a loopback run before or while it uses the device.
public enum AudioLoopbackRunError: Error, Equatable, Sendable {
    case coreAudioStatus(OSStatus, String)
    case deviceNotRunnable
    case callbackIntervalBufferAllocationFailed(Int)
    case unsupportedSampleFormat(String)
    case deviceFormatUnsupported(String)
    case channelNotOnDevice(String)
}

/// A HAL that could not destroy the IOProc may still call it, so its state is released only on success and is
/// otherwise kept for the life of the process.
func releaseAudioIOProcState<State: AnyObject>(_ retained: Unmanaged<State>, destroyStatus: OSStatus) {
    guard destroyStatus == noErr else {
        os_log(
            .error,
            "AudioDeviceDestroyIOProcID failed with status %{public}d; its callback storage is kept",
            destroyStatus
        )
        return
    }
    retained.release()
}

/// Executes a bounded Core Audio loopback run and returns accountable routing evidence.
public struct CoreAudioLoopbackRunner: Sendable {
    private let hardware: AudioLoopbackHardware

    public init() {
        self.init(hardware: .live)
    }

    init(hardware: AudioLoopbackHardware) {
        self.hardware = hardware
    }

    public func run(configuration: AudioLoopbackRunConfiguration) throws -> AudioLoopbackRunReport {
        try requireLiveConfiguration(configuration)
        let inventory = try CoreAudioInventoryReader().capture()
        let preflight = AudioLoopbackPreflight.evaluate(
            configuration: configuration,
            inventory: inventory
        )

        guard preflight.canStartIOProc, let deviceID = preflight.inputDevice?.id else {
            return makeRunReport(
                configuration: configuration,
                inventory: inventory,
                draft: AudioLoopbackRunReportDraft(
                    preflight: preflight,
                    state: .blockedPreflight,
                    ioProcResult: nil,
                    notes: "Core Audio IOProc was not started because preflight blocked the run."
                )
            )
        }

        let result = try runIOProc(
            deviceID: AudioObjectID(deviceID),
            configuration: configuration
        )
        var notes = "Single Core Audio IOProc run completed. This is not an M03 PASS report until "
            + "analog loopback full 16/32/64/128 matrix are measured."
        if result.callback.underruns > 0 {
            notes += " \(result.callback.underruns) callbacks could not copy the audio and played silence."
        }
        return makeRunReport(
            configuration: configuration,
            inventory: inventory,
            draft: AudioLoopbackRunReportDraft(
                preflight: preflight,
                state: .completed,
                ioProcResult: result,
                notes: audioLoopbackCompletionNotes(base: notes, cleanup: result.cleanup)
            )
        )
    }

    /// What can be judged without a device, before anything about one is changed.
    private func requireLiveConfiguration(_ configuration: AudioLoopbackRunConfiguration) throws {
        guard configuration.sampleFormat == .float32LittleEndian else {
            throw AudioLoopbackRunError.unsupportedSampleFormat(
                "int16 cannot be used for a live loopback run, because Core Audio delivers float32: "
                    + "use --sample-format float32"
            )
        }
        try configuration.requireUniqueChannelMaps()
    }

    func runIOProc(
        deviceID: AudioObjectID,
        configuration: AudioLoopbackRunConfiguration
    ) throws -> AudioLoopbackIOProcResult {
        let savedSettings = try requireSavedSettings(deviceID: deviceID)
        let state = try AudioLoopbackIOProcState(configuration: configuration)
        var ioProcID: AudioDeviceIOProcID?
        var retainedState: Unmanaged<AudioLoopbackIOProcState>?
        var cleanupPerformed = false
        defer {
            if !cleanupPerformed {
                _ = cleanupIOProc(
                    deviceID: deviceID,
                    ioProcID: ioProcID,
                    savedSettings: savedSettings,
                    retainedState: retainedState
                )
            }
        }

        let deviceMode = try prepareDevice(deviceID: deviceID, configuration: configuration, state: state)
        (ioProcID, retainedState) = try createLoopbackIOProc(deviceID: deviceID, state: state)
        try runLoopbackIOProc(deviceID: deviceID, ioProcID: ioProcID, durationSeconds: configuration.durationSeconds)
        state.markStopped()
        let cleanup = cleanupIOProc(
            deviceID: deviceID,
            ioProcID: ioProcID,
            savedSettings: savedSettings,
            retainedState: retainedState
        )
        cleanupPerformed = true

        return AudioLoopbackIOProcResult(
            callback: state.callbackMetrics(),
            handoff: state.handoffMetrics(),
            cleanup: cleanup,
            deviceMode: deviceMode
        )
    }

    /// Without the original values the device could not be restored, so refuse before any set call.
    private func requireSavedSettings(deviceID: AudioObjectID) throws -> AudioLoopbackSavedDeviceSettings {
        let saved = AudioLoopbackSavedDeviceSettings(
            sampleRate: hardware.mode.double(
                deviceID, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal
            ),
            frames: hardware.mode.uint32(
                deviceID, kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeGlobal
            )
        )
        guard saved.sampleRate != nil, saved.frames != nil else {
            throw AudioLoopbackRunError.coreAudioStatus(
                kAudioHardwareUnspecifiedError, "read original device sample rate and buffer size"
            )
        }
        return saved
    }

    /// Sets rate and buffer size, then reads what the device delivers in that mode and plans the copy for it.
    private func prepareDevice(
        deviceID: AudioObjectID,
        configuration: AudioLoopbackRunConfiguration,
        state: AudioLoopbackIOProcState
    ) throws -> AudioLoopbackDeviceMode {
        let actual = try configureCoreAudioDevice(
            deviceID,
            sampleRateHertz: configuration.sampleRateHertz,
            framesPerBuffer: configuration.framesPerBuffer,
            access: hardware.mode
        )
        try requireFloat32Stream(deviceID: deviceID, scope: kAudioDevicePropertyScopeInput, direction: "input")
        try requireFloat32Stream(deviceID: deviceID, scope: kAudioDevicePropertyScopeOutput, direction: "output")
        let inputChannels = hardware.channelsPerBuffer(deviceID, kAudioDevicePropertyScopeInput)
        let outputChannels = hardware.channelsPerBuffer(deviceID, kAudioDevicePropertyScopeOutput)
        try state.prepare(inputChannelsPerBuffer: inputChannels, outputChannelsPerBuffer: outputChannels)
        return AudioLoopbackDeviceMode(
            sampleRateHertz: actual.sampleRateHertz,
            framesPerBuffer: Int(actual.framesPerBuffer),
            sampleFormat: .float32LittleEndian,
            inputChannelsPerBuffer: inputChannels,
            outputChannelsPerBuffer: outputChannels
        )
    }

    private func requireFloat32Stream(
        deviceID: AudioObjectID,
        scope: AudioObjectPropertyScope,
        direction: String
    ) throws {
        let (status, format) = hardware.streamFormat(deviceID, scope)
        guard status == noErr else {
            throw AudioLoopbackRunError.coreAudioStatus(status, "read \(direction) stream format")
        }
        guard recordingInputFormatIsFloat32(format) else {
            throw AudioLoopbackRunError.deviceFormatUnsupported(
                "\(direction) stream is \(format.mBitsPerChannel)-bit, format flags \(format.mFormatFlags); "
                    + "a loopback run needs 32-bit float linear PCM"
            )
        }
    }

    private func createLoopbackIOProc(
        deviceID: AudioObjectID,
        state: AudioLoopbackIOProcState
    ) throws -> (AudioDeviceIOProcID, Unmanaged<AudioLoopbackIOProcState>) {
        let retainedState = Unmanaged.passRetained(state)
        let (status, ioProcID) = hardware.createIOProc(deviceID, retainedState.toOpaque())
        guard status == noErr, let ioProcID else {
            retainedState.release()
            try throwLoopbackIfNeeded(status, "create AudioDeviceIOProcID")
            throw AudioLoopbackRunError.deviceNotRunnable
        }
        return (ioProcID, retainedState)
    }

    private func runLoopbackIOProc(
        deviceID: AudioObjectID,
        ioProcID: AudioDeviceIOProcID?,
        durationSeconds: Int
    ) throws {
        guard let ioProcID else {
            throw AudioLoopbackRunError.deviceNotRunnable
        }
        try throwLoopbackIfNeeded(hardware.startIOProc(deviceID, ioProcID), "start AudioDeviceIOProc")
        hardware.wait(durationSeconds)
        try throwLoopbackIfNeeded(hardware.stopIOProc(deviceID, ioProcID), "stop AudioDeviceIOProc")
    }

    func cleanupIOProc(
        deviceID: AudioObjectID,
        ioProcID: AudioDeviceIOProcID?,
        savedSettings: AudioLoopbackSavedDeviceSettings,
        retainedState: Unmanaged<AudioLoopbackIOProcState>?
    ) -> AudioLoopbackRunCleanupResult {
        var failures: [AudioLoopbackRunCleanupFailure] = []
        if let ioProcID {
            let destroyStatus = hardware.destroyIOProc(deviceID, ioProcID)
            if destroyStatus != noErr {
                failures.append(.init(
                    operation: "destroy AudioDeviceIOProcID",
                    status: destroyStatus
                ))
            }
            if let retainedState {
                releaseAudioIOProcState(retainedState, destroyStatus: destroyStatus)
            }
        }
        if let originalSampleRate = savedSettings.sampleRate {
            do {
                try hardware.mode.setDouble(
                    deviceID,
                    kAudioDevicePropertyNominalSampleRate,
                    kAudioObjectPropertyScopeGlobal,
                    originalSampleRate
                )
            } catch {
                failures.append(.init(
                    operation: "restore sample rate",
                    status: audioLoopbackStatus(from: error)
                ))
            }
        } else {
            failures.append(.init(operation: "restore sample rate", status: nil))
        }
        if let originalFrames = savedSettings.frames {
            do {
                try hardware.mode.setUInt32(
                    deviceID,
                    kAudioDevicePropertyBufferFrameSize,
                    kAudioObjectPropertyScopeGlobal,
                    originalFrames
                )
            } catch {
                failures.append(.init(
                    operation: "restore buffer frame size",
                    status: audioLoopbackStatus(from: error)
                ))
            }
        } else {
            failures.append(.init(operation: "restore buffer frame size", status: nil))
        }
        return AudioLoopbackRunCleanupResult(failures: failures)
    }
}
