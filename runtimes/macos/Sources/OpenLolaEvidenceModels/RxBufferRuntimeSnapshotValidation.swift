// Validates RxBufferRuntimeSnapshotValidation acceptance rules, keeping failure policy close to its contract rather than the runtime path.
import OpenLolaContracts
import Foundation

extension RxBufferTargetChangeEvent {
    public func validate() throws {
        try RxBufferPolicyValidator.requireNonNegative(targetFramesBefore, "targetFramesBefore")
        try RxBufferPolicyValidator.requireNonNegative(targetFramesAfter, "targetFramesAfter")
        try RxBufferPolicyValidator.requireNonNegative(latencyCostMicrosecondsBefore, "latencyCostMicrosecondsBefore")
        try RxBufferPolicyValidator.requireNonNegative(latencyCostMicrosecondsAfter, "latencyCostMicrosecondsAfter")
        try RxBufferPolicyValidator.requireNonEmpty(reason, "reason")
        guard !changedInsideAudioCallback else {
            throw RxBufferPolicyValidationError.targetChangeInsideAudioCallback(
                sequenceNumber: sequenceNumber
            )
        }
    }
}

extension RxBufferRuntimeSnapshot {
    public mutating func recordBufferedPacketCount(_ count: Int) {
        maximumObservedBufferedPackets = max(maximumObservedBufferedPackets ?? 0, count)
        hiddenGrowthDetected = hiddenGrowthDetected || count > policy.maximumTargetPackets
    }

    public mutating func recordTargetFrames(_ frames: Int) {
        currentTargetFrames = frames
        maximumObservedTargetFrames = max(maximumObservedTargetFrames, frames)
        hiddenGrowthDetected = hiddenGrowthDetected || frames > policy.maximumTargetFrames
    }

    public func validate() throws {
        try policy.validate()
        try RxBufferPolicyValidator.requireNonNegative(currentTargetFrames, "currentTargetFrames")
        try RxBufferPolicyValidator.requireNonNegative(maximumObservedTargetFrames, "maximumObservedTargetFrames")
        try RxBufferPolicyValidator.requireNonNegative(maximumObservedBufferedPackets ?? 0, "maximumObservedBufferedPackets")
        try RxBufferPolicyValidator.requireNonNegative(latePackets ?? 0, "latePackets")
        try RxBufferPolicyValidator.requireNonNegative(futurePackets ?? 0, "futurePackets")
        try RxBufferPolicyValidator.requireNonNegative(lostPackets ?? 0, "lostPackets")
        try RxBufferPolicyValidator.requireNonNegative(fragmentLostPackets ?? 0, "fragmentLostPackets")
        try RxBufferPolicyValidator.requireNonNegative(duplicatePackets ?? 0, "duplicatePackets")
        try RxBufferPolicyValidator.requireNonNegative(reorderedPackets ?? 0, "reorderedPackets")
        try RxBufferPolicyValidator.requireNonNegative(underruns ?? 0, "underruns")
        try RxBufferPolicyValidator.requireNonNegative(overruns ?? 0, "overruns")
        try RxBufferPolicyValidator.requireNonNegative(plcEvents ?? 0, "plcEvents")
        for event in targetChangeEvents {
            try event.validate()
        }
    }
}
