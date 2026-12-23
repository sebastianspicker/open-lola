import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// The Core Audio calls a loopback run makes on its device, gathered so that the run can be driven without one.
import CoreAudio
import Dispatch

struct AudioLoopbackHardware: Sendable {
    var mode: CoreAudioDeviceModeAccess
    var streamFormat: @Sendable (
        AudioObjectID, AudioObjectPropertyScope
    ) -> (status: OSStatus, format: AudioStreamBasicDescription)
    /// Channels of each buffer the IOProc is handed, in buffer order.
    var channelsPerBuffer: @Sendable (AudioObjectID, AudioObjectPropertyScope) -> [Int]
    var createIOProc: @Sendable (AudioObjectID, UnsafeMutableRawPointer) -> (OSStatus, AudioDeviceIOProcID?)
    var startIOProc: @Sendable (AudioObjectID, AudioDeviceIOProcID) -> OSStatus
    var stopIOProc: @Sendable (AudioObjectID, AudioDeviceIOProcID) -> OSStatus
    var destroyIOProc: @Sendable (AudioObjectID, AudioDeviceIOProcID) -> OSStatus
    var wait: @Sendable (Int) -> Void

    static var live: AudioLoopbackHardware {
        AudioLoopbackHardware(
            mode: CoreAudioDeviceModeAccess(
                setDouble: { try setDoubleProperty($0, $1, $2, $3) },
                setUInt32: { try setUInt32Property($0, $1, $2, $3) },
                double: { doubleProperty($0, $1, $2) },
                uint32: { uint32Property($0, $1, $2) }
            ),
            streamFormat: { coreAudioStreamFormat($0, $1) },
            channelsPerBuffer: { deviceID, scope in
                CoreAudioInventoryReader().channelLayout(
                    deviceID, scope, scope == kAudioDevicePropertyScopeInput ? .input : .output
                ).streamChannelCounts
            },
            createIOProc: { deviceID, clientData in
                var ioProcID: AudioDeviceIOProcID?
                let status = AudioDeviceCreateIOProcID(deviceID, audioLoopbackIOProc, clientData, &ioProcID)
                return (status, ioProcID)
            },
            startIOProc: { AudioDeviceStart($0, $1) },
            stopIOProc: { AudioDeviceStop($0, $1) },
            destroyIOProc: { AudioDeviceDestroyIOProcID($0, $1) },
            wait: { seconds in
                _ = DispatchSemaphore(value: 0).wait(timeout: .now() + .seconds(seconds))
            }
        )
    }
}
