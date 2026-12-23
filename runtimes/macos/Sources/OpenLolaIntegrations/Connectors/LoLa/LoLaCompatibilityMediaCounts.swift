// Holds what a live LoLa session really captured and received, as optional parts of its media report.
import Foundation
import OpenLolaMediaPlatform

/// Counts of the video send path of a live session.
public struct LoLaVideoCaptureReport: Codable, Equatable, Sendable {
    /// Frames the source delivered in the negotiated shape and handed to the sockets.
    public var capturedFrameCount = 0
    /// Waits for a frame that passed without one.
    public var captureTimeoutCount = 0
    /// Frames that could not be captured, encoded, checked or sent.
    public var failedFrameCount = 0
    /// Times the camera was started again because no frame came.
    public var sourceRestartCount = 0
    /// The last failure since the last good frame.
    public var lastError: String?
}

/// What the block numbers of the received audio showed. Audio is played in that order.
public struct LoLaAudioSequenceReport: Codable, Equatable, Sendable {
    public var missingBlockCount: Int
    public var silencedBlockCount: Int
    public var lateBlockCount: Int
    public var repeatedBlockCount: Int
    public var senderRestartCount: Int

    init(_ counts: DecodedAudioSequenceCounts) {
        missingBlockCount = counts.missingBlocks
        silencedBlockCount = counts.silencedBlocks
        lateBlockCount = counts.lateBlocks
        repeatedBlockCount = counts.repeatedBlocks
        senderRestartCount = counts.restarts
    }

    var note: String {
        "Audio blocks missing \(missingBlockCount) (\(silencedBlockCount) left silent), late \(lateBlockCount), "
            + "repeated \(repeatedBlockCount), sender restarts \(senderRestartCount). "
    }
}
