// Implements VideoTransportReassembly media transport boundary, separating packet I/O from session policy.
import Dispatch
import Foundation

/// Owns incomplete-frame state and emits a video frame only after fragment consistency checks pass.
public final class VideoFrameReassembler: Equatable, @unchecked Sendable {
    public var metrics: VideoReassemblyMetrics {
        withLockedState { metricsStorage }
    }
    private let lock = NSLock()
    private var maxActiveFramesStorage: Int
    private var maxFrameAgeNanosecondsStorage: UInt64
    private var maxFragmentsPerFrameStorage: Int
    private var maxCompletedStreamStatesStorage: Int
    private var metricsStorage: VideoReassemblyMetrics
    private var activeFrames: [VideoFrameReassemblyKey: VideoFrameReassemblyBucket]
    private var activeFrameOrder: [VideoFrameReassemblyKey]
    private var completedStreamStates: [UInt32: VideoCompletedStreamState]
    private var completedStreamOrder: [UInt32]

    public init(
        maxActiveFrames: Int = 4,
        maxFrameAgeNanoseconds: UInt64 = 250_000_000,
        maxFragmentsPerFrame: Int = 8_192,
        maxCompletedStreamStates: Int = 256
    ) {
        maxActiveFramesStorage = max(1, maxActiveFrames)
        maxFrameAgeNanosecondsStorage = maxFrameAgeNanoseconds
        maxFragmentsPerFrameStorage = max(1, maxFragmentsPerFrame)
        maxCompletedStreamStatesStorage = max(1, maxCompletedStreamStates)
        metricsStorage = VideoReassemblyMetrics(
            framesReassembled: 0,
            framesDroppedIncomplete: 0,
            missingFragments: 0,
            lateFragments: 0,
            duplicateFragments: 0,
            activeFramesPeak: 0
        )
        activeFrames = [:]
        activeFrameOrder = []
        completedStreamStates = [:]
        completedStreamOrder = []
    }

    public static func == (lhs: VideoFrameReassembler, rhs: VideoFrameReassembler) -> Bool {
        lhs === rhs
    }

    public func receive(_ fragment: VideoTransportFragment) throws -> VideoTransportPacket? {
        try withLockedState {
            try receiveLocked(fragment, receivedAt: DispatchTime.now().uptimeNanoseconds)
        }
    }

    public func receiveRaw(_ fragment: VideoTransportFragment) throws -> RawCapturedVideoFrame? {
        try withLockedState {
            try receiveRawLocked(fragment, receivedAt: DispatchTime.now().uptimeNanoseconds)
        }
    }

    public func flushIncomplete() {
        withLockedState {
            for frame in activeFrames.values {
                dropActiveFrame(frame)
            }
            activeFrames.removeAll()
            activeFrameOrder.removeAll(keepingCapacity: true)
        }
    }
}

private extension VideoFrameReassembler {
    private func receiveLocked(
        _ fragment: VideoTransportFragment,
        receivedAt: UInt64
    ) throws -> VideoTransportPacket? {
        guard let key = try receiveBucketLocked(fragment, receivedAt: receivedAt) else {
            return nil
        }
        return try completedPacket(for: key)
    }

    private func receiveRawLocked(
        _ fragment: VideoTransportFragment,
        receivedAt: UInt64
    ) throws -> RawCapturedVideoFrame? {
        guard let key = try receiveBucketLocked(fragment, receivedAt: receivedAt) else {
            return nil
        }
        return try completedRawFrame(for: key)
    }

    private func receiveBucketLocked(
        _ fragment: VideoTransportFragment,
        receivedAt: UInt64
    ) throws -> VideoFrameReassemblyKey? {
        try fragment.validate()
        try validateFragmentBudget(fragment)
        dropExpiredActiveFrames(receivedAt: receivedAt)

        if rejectLateFragmentLocked(fragment) {
            return nil
        }

        let key = VideoFrameReassemblyKey(
            streamID: fragment.streamID,
            frameSequenceNumber: fragment.frameSequenceNumber
        )
        if try insertExistingBucketLocked(fragment, key: key) {
            return key
        }

        startBucketLocked(fragment, key: key, receivedAt: receivedAt)
        return key
    }

    private func rejectLateFragmentLocked(_ fragment: VideoTransportFragment) -> Bool {
        if let completed = completedStreamStates[fragment.streamID],
           videoFrameSequenceIsLate(fragment.frameSequenceNumber, after: completed.sequenceNumber) {
            if restartStreamAfterLateFrameLocked(fragment, completed: completed) {
                return false
            }
            metricsStorage.lateFragments = saturatingOpenLolaCounterSum(metricsStorage.lateFragments, 1)
            return true
        }
        if hasNewerActiveFrameLocked(fragment) {
            metricsStorage.lateFragments = saturatingOpenLolaCounterSum(metricsStorage.lateFragments, 1)
            return true
        }
        return false
    }

    /// A sender that restarted counts from the beginning again. After enough late frames with none completed
    /// in between, the stream forgets its history and accepts the fragment.
    private func restartStreamAfterLateFrameLocked(
        _ fragment: VideoTransportFragment,
        completed: VideoCompletedStreamState
    ) -> Bool {
        var completed = completed
        guard completed.latestLateSequenceNumber != fragment.frameSequenceNumber else {
            return false
        }
        guard completed.lateFrames >= videoLateFramesBeforeStreamRestart else {
            completed.lateFrames += 1
            completed.latestLateSequenceNumber = fragment.frameSequenceNumber
            completedStreamStates[fragment.streamID] = completed
            return false
        }
        completedStreamStates.removeValue(forKey: fragment.streamID)
        completedStreamOrder.removeAll { $0 == fragment.streamID }
        dropActiveFrames { $0.streamID == fragment.streamID }
        return true
    }

    private func hasNewerActiveFrameLocked(_ fragment: VideoTransportFragment) -> Bool {
        activeFrames.keys.contains { key in
            key.streamID == fragment.streamID
                && videoFrameSequenceIsNewer(key.frameSequenceNumber, than: fragment.frameSequenceNumber)
        }
    }

    private func insertExistingBucketLocked(
        _ fragment: VideoTransportFragment,
        key: VideoFrameReassemblyKey
    ) throws -> Bool {
        guard let index = activeFrames.index(forKey: key) else {
            return false
        }
        // Mutate the stored bucket in place so its fragment table is not copied per fragment.
        let inserted = try activeFrames.values[index].insert(fragment)
        if !inserted {
            metricsStorage.duplicateFragments = saturatingOpenLolaCounterSum(
                metricsStorage.duplicateFragments,
                1
            )
        }
        return true
    }

    private func startBucketLocked(
        _ fragment: VideoTransportFragment,
        key: VideoFrameReassemblyKey,
        receivedAt: UInt64
    ) {
        dropOlderIncompleteFrames(
            streamID: fragment.streamID,
            before: fragment.frameSequenceNumber
        )
        while activeFrames.count >= maxActiveFramesStorage, dropOldestActiveFrame() {}

        let bucket = VideoFrameReassemblyBucket(firstFragment: fragment, firstFragmentReceivedAt: receivedAt)
        activeFrames[key] = bucket
        activeFrameOrder.append(key)
        metricsStorage.activeFramesPeak = max(metricsStorage.activeFramesPeak, activeFrames.count)
    }

    private func completedPacket(
        for key: VideoFrameReassemblyKey
    ) throws -> VideoTransportPacket? {
        guard let bucket = activeFrames[key],
              let completed = try bucket.completedPacket() else {
            return nil
        }
        metricsStorage.framesReassembled = saturatingOpenLolaCounterSum(metricsStorage.framesReassembled, 1)
        recordCompletedFrameSequenceNumber(completed.sequenceNumber, streamID: completed.streamID)
        activeFrames.removeValue(forKey: key)
        removeActiveFrameOrderKey(key)
        return completed
    }

    private func completedRawFrame(
        for key: VideoFrameReassemblyKey
    ) throws -> RawCapturedVideoFrame? {
        guard let bucket = activeFrames[key],
              let completed = try bucket.completedRawFrame() else {
            return nil
        }
        metricsStorage.framesReassembled = saturatingOpenLolaCounterSum(metricsStorage.framesReassembled, 1)
        recordCompletedFrameSequenceNumber(
            completed.metadata.sequenceNumber,
            streamID: completed.metadata.streamID
        )
        activeFrames.removeValue(forKey: key)
        removeActiveFrameOrderKey(key)
        return completed
    }

    private func recordCompletedFrameSequenceNumber(_ sequenceNumber: UInt64, streamID: UInt32) {
        if let latestCompleted = completedStreamStates[streamID]?.sequenceNumber,
           !videoFrameSequenceIsNewer(sequenceNumber, than: latestCompleted) {
            return
        }
        if completedStreamStates[streamID] == nil {
            while completedStreamStates.count >= maxCompletedStreamStatesStorage,
                  let evictedStreamID = completedStreamOrder.first {
                completedStreamOrder.removeFirst()
                completedStreamStates.removeValue(forKey: evictedStreamID)
            }
            completedStreamOrder.append(streamID)
        }
        completedStreamStates[streamID] = VideoCompletedStreamState(sequenceNumber: sequenceNumber)
    }

    private func dropActiveFrame(_ frame: VideoFrameReassemblyBucket) {
        metricsStorage.framesDroppedIncomplete = saturatingOpenLolaCounterSum(
            metricsStorage.framesDroppedIncomplete,
            1
        )
        metricsStorage.missingFragments = saturatingOpenLolaCounterSum(
            metricsStorage.missingFragments,
            frame.missingFragmentCount
        )
    }

    private func validateFragmentBudget(_ fragment: VideoTransportFragment) throws {
        guard fragment.fragmentCount <= maxFragmentsPerFrameStorage else {
            throw VideoTransportFragmentError.invalidFragmentCount(fragment.fragmentCount)
        }
    }

    private func dropExpiredActiveFrames(receivedAt: UInt64) {
        guard maxFrameAgeNanosecondsStorage > 0 else {
            dropActiveFrames { _ in true }
            return
        }
        let maximumAge = maxFrameAgeNanosecondsStorage
        dropActiveFrames { frame in
            receivedAt >= frame.firstFragmentReceivedAt
                && receivedAt - frame.firstFragmentReceivedAt > maximumAge
        }
    }

    private func dropOlderIncompleteFrames(
        streamID: UInt32,
        before frameSequenceNumber: UInt64
    ) {
        dropActiveFrames { frame in
            frame.streamID == streamID
                && videoFrameSequenceIsLate(frame.frameSequenceNumber, after: frameSequenceNumber)
        }
    }

    private func dropActiveFrames(where isDropped: (VideoFrameReassemblyBucket) -> Bool) {
        let droppedKeys = activeFrames.compactMap { isDropped($0.value) ? $0.key : nil }
        guard !droppedKeys.isEmpty else { return }
        for key in droppedKeys {
            if let frame = activeFrames.removeValue(forKey: key) {
                dropActiveFrame(frame)
            }
        }
        activeFrameOrder.removeAll { activeFrames[$0] == nil }
    }

    /// The order list holds exactly the active frames, oldest first. False when there is none to drop.
    private func dropOldestActiveFrame() -> Bool {
        while !activeFrameOrder.isEmpty {
            if let frame = activeFrames.removeValue(forKey: activeFrameOrder.removeFirst()) {
                dropActiveFrame(frame)
                return true
            }
        }
        return false
    }

    private func removeActiveFrameOrderKey(_ key: VideoFrameReassemblyKey) {
        activeFrameOrder.removeAll { $0 == key }
    }

    private func withLockedState<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}
