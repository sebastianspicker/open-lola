// Provides typed Core Audio HAL reads and writes for reusable realtime media adapters.
import CoreAudio

package enum CoreAudioPropertyAccessError: Error, Equatable, Sendable {
    case coreAudioStatus(OSStatus, String)
}

package enum CoreAudioScalarPropertyAccess {
    package static func double(
        _ objectID: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        _ scope: AudioObjectPropertyScope
    ) -> Double? {
        var address = propertyAddress(selector, scope)
        var value: Double = 0
        var dataSize = UInt32(MemoryLayout<Double>.size)
        guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &dataSize, &value) == noErr else {
            return nil
        }
        return value
    }

    package static func uint32(
        _ objectID: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        _ scope: AudioObjectPropertyScope
    ) -> UInt32? {
        var address = propertyAddress(selector, scope)
        var value: UInt32 = 0
        var dataSize = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &dataSize, &value) == noErr else {
            return nil
        }
        return value
    }

    private static func propertyAddress(
        _ selector: AudioObjectPropertySelector,
        _ scope: AudioObjectPropertyScope
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
    }
}

package func doubleProperty(
    _ objectID: AudioObjectID,
    _ selector: AudioObjectPropertySelector,
    _ scope: AudioObjectPropertyScope
) -> Double? {
    CoreAudioScalarPropertyAccess.double(objectID, selector, scope)
}

package func uint32Property(
    _ objectID: AudioObjectID,
    _ selector: AudioObjectPropertySelector,
    _ scope: AudioObjectPropertyScope
) -> UInt32? {
    CoreAudioScalarPropertyAccess.uint32(objectID, selector, scope)
}

package func setDoubleProperty(
    _ objectID: AudioObjectID,
    _ selector: AudioObjectPropertySelector,
    _ scope: AudioObjectPropertyScope,
    _ value: Double
) throws {
    var address = AudioObjectPropertyAddress(
        mSelector: selector,
        mScope: scope,
        mElement: kAudioObjectPropertyElementMain
    )
    var mutableValue = value
    let status = AudioObjectSetPropertyData(
        objectID, &address, 0, nil, UInt32(MemoryLayout<Double>.size), &mutableValue
    )
    if status != noErr {
        throw CoreAudioPropertyAccessError.coreAudioStatus(status, "set Core Audio double property")
    }
}

package func setUInt32Property(
    _ objectID: AudioObjectID,
    _ selector: AudioObjectPropertySelector,
    _ scope: AudioObjectPropertyScope,
    _ value: UInt32
) throws {
    var address = AudioObjectPropertyAddress(
        mSelector: selector,
        mScope: scope,
        mElement: kAudioObjectPropertyElementMain
    )
    var mutableValue = value
    let status = AudioObjectSetPropertyData(
        objectID, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &mutableValue
    )
    if status != noErr {
        throw CoreAudioPropertyAccessError.coreAudioStatus(status, "set Core Audio UInt32 property")
    }
}

/// The stream format an IOProc delivers or expects in one direction; `status` says whether it could be read.
package func coreAudioStreamFormat(
    _ objectID: AudioObjectID,
    _ scope: AudioObjectPropertyScope
) -> (status: OSStatus, format: AudioStreamBasicDescription) {
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyStreamFormat,
        mScope: scope,
        mElement: kAudioObjectPropertyElementMain
    )
    var format = AudioStreamBasicDescription()
    var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &format)
    return (status, format)
}
