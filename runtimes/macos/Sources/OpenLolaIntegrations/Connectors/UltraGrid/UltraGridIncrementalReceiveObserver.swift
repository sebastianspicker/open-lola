import OpenLolaMediaPlatform
// Plays each received audio block once and in order, assembles the video frames and counts both.
import Foundation

/// How much of each stream should have arrived and how much of it could be used.
struct UltraGridReceiveTallies: Sendable {
    var audioBlocksExpected = 0
    var audioBlocksUsable = 0
    var videoFramesExpected = 0
    var videoFramesUsable = 0
    /// Frames cut in two by the start or the end of a run bounded by its duration.
    var videoPartialBoundaryFrames = 0
    /// Frames of which not one packet arrived.
    var videoFramesNotReceived = 0
    var plaintextRefused = 0
}

/// Media that a receiver has already decrypted and parsed.
enum UltraGridDecodedMedia {
    case audio(RTPPacketHeader, UltraGridAudioPayload, DecodedInterleavedPCM)
    case video(UltraGridVideoPacket)
}

struct UltraGridIncrementalReceiveSummary: Sendable {
    var analysis: UltraGridCompatibilityRunner.RuntimeMediaAnalysis
    var sink: ExternalConnectorMediaSinkReport
    var tallies = UltraGridReceiveTallies()
}

/// Streaming receive analysis used by the socket path. Report evidence may be
/// capped, but every accepted datagram passes through this observer. It retains
/// only sequence-number windows and the currently assembling raw-video frame.
final class UltraGridIncrementalReceiveObserver: @unchecked Sendable {
    private static let maximumCurrentVideoBytes = UltraGridCompatibility.maximumRawVideoFrameBytes
    private static let maximumCurrentVideoPackets = Int(UInt16.max) + 1

    private let cipher: UltraGridMediaCipher?
    private let previewAdapter: UltraGridRawVideoPreviewAdapter?
    private let audioPlayout: (any UltraGridReceiveAudioPlayout)?
    private let countsBoundaryFramesSeparately: Bool
    private let nowNanoseconds: @Sendable () -> UInt64
    private var audioSequence = ExternalConnectorSequenceState()
    private var videoSequence = ExternalConnectorSequenceState()
    private var tallies = UltraGridReceiveTallies()
    private var audioBlocksDecoded = 0
    private var playoutQueuedCount = 0
    private var playoutDroppedCount = 0
    private var audioPacketCount = 0
    private var audioPayloadByteCount = 0
    private var rejectedMediaCount = 0
    private var videoFrameCount = 0
    private var videoPayloadByteCount = 0
    private var videoFrameReassemblyFailures = 0
    private var videoFrameRecoveryFailed = false
    private var currentVideoFrameID: UInt32?
    private var currentVideoPackets: [UltraGridVideoPacket] = []
    private var currentVideoBytes = 0
    private var isFirstVideoFrame = true
    private var lastVideoPacket: (frameID: UInt32, sequence: UInt16)?

    init(
        cipher: UltraGridMediaCipher?,
        previewAdapter: UltraGridRawVideoPreviewAdapter? = nil,
        audioPlayout: (any UltraGridReceiveAudioPlayout)? = nil,
        countsBoundaryFramesSeparately: Bool = false,
        nowNanoseconds: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }
    ) {
        self.cipher = cipher
        self.previewAdapter = previewAdapter
        self.audioPlayout = audioPlayout
        self.countsBoundaryFramesSeparately = countsBoundaryFramesSeparately
        self.nowNanoseconds = nowNanoseconds
    }

    /// A datagram as it arrived, with `decoded` when the receiver has decrypted and parsed it already.
    func record(_ datagram: UltraGridCompatibilityDatagram, decoded: UltraGridDecodedMedia? = nil) {
        switch decoded {
        case let .audio(header, audio, block):
            playAudio(header, audio, block)
        case let .video(packet):
            addVideo(packet)
        case nil where datagram.stream == .audio:
            consumeAudio(datagram.rtp)
        case nil:
            consumeVideo(datagram.rtp)
        }
    }

    /// Another sender has taken over: its numbers and frames have nothing to do with the ones before.
    func senderChanged() {
        finishCurrentVideoFrame(atEnd: true)
        audioSequence.startNumbering()
        videoSequence.startNumbering()
        isFirstVideoFrame = true
        lastVideoPacket = nil
    }

    /// A stop may cut the last frame in two; after one, an incomplete last frame is not a failure.
    func finish(stopped: Bool = false) -> UltraGridIncrementalReceiveSummary {
        finishCurrentVideoFrame(atEnd: true, stopped: stopped)
        let analysis = UltraGridCompatibilityRunner.RuntimeMediaAnalysis(
            lost: audioSequence.lostCount + videoSequence.lostCount,
            duplicates: audioSequence.duplicateCount + videoSequence.duplicateCount,
            outOfOrder: audioSequence.outOfOrderCount + videoSequence.outOfOrderCount,
            ssrcChanges: audioSequence.ssrcChangeCount + videoSequence.ssrcChangeCount,
            timestampRegressions: audioSequence.timestampRegressionCount + videoSequence.timestampRegressionCount,
            jitterLikeArrivalDeltaChanges: audioSequence.jitterLikeDeltaChangeCount
                + videoSequence.jitterLikeDeltaChangeCount,
            videoFrameReassemblyFailures: videoFrameReassemblyFailures,
            videoFrameRecoveryFailed: videoFrameRecoveryFailed
        )
        let sink = ExternalConnectorMediaSinkReport(
            audioPacketCount: audioPacketCount,
            audioPayloadByteCount: audioPayloadByteCount,
            videoFrameCount: videoFrameCount,
            videoPayloadByteCount: videoPayloadByteCount,
            rejectedMediaCount: rejectedMediaCount,
            notes: "Incrementally decoded every accepted UltraGrid PT21 PCM datagram, played each block once "
                + "and in order, and retained only the current bounded PT20/FEC frame while report packet "
                + "evidence remained capped."
        )
        var tallies = self.tallies
        tallies.audioBlocksExpected = audioSequence.expectedCount
        tallies.audioBlocksUsable = ExternalConnectorReceiveJudgement.usableBlocks(
            decoded: audioBlocksDecoded, queued: playoutQueuedCount, dropped: playoutDroppedCount
        )
        tallies.videoFramesUsable = videoFrameCount
        tallies.videoFramesExpected = videoFrameCount + videoFrameReassemblyFailures + tallies.videoFramesNotReceived
        return UltraGridIncrementalReceiveSummary(analysis: analysis, sink: sink, tallies: tallies)
    }

    private func consumeAudio(_ packet: RTPPacket) {
        do {
            let decoded = try UltraGridCompatibilityMediaSinkDecoder.decodedRTP(
                packet,
                encryptedPayloadType: UltraGridCompatibility.encryptedAudioPayloadType,
                cipher: cipher
            )
            let audio = try UltraGridAudioPayload.decode(decoded.payload)
            playAudio(decoded.header, audio, try UltraGridCompatibilityMediaSinkDecoder.decodedPCM(audio))
        } catch {
            refuse(error)
        }
    }

    private func playAudio(_ header: RTPPacketHeader, _ audio: UltraGridAudioPayload, _ block: DecodedInterleavedPCM) {
        do {
            let timing = ExternalConnectorSequenceState.Timing(
                nowNanoseconds: nowNanoseconds(),
                frames: block.payload.count / (block.channels * MemoryLayout<Int16>.size),
                sampleRateHertz: block.sampleRateHertz
            )
            guard audioSequence.record(
                header.sequenceNumber,
                timestamp: header.timestamp,
                ssrc: header.ssrc,
                timing: timing
            ) else { return }
            if let audioPlayout {
                let outcome = try audioPlayout.enqueue(block, hostTimeNanoseconds: timing.nowNanoseconds)
                audioBlocksDecoded += 1
                playoutQueuedCount += outcome.queuedBlocks
                playoutDroppedCount += outcome.droppedBlocks
                rejectedMediaCount += outcome.droppedBlocks
                guard !outcome.wasEntirelyDropped else {
                    return
                }
            } else {
                audioBlocksDecoded += 1
            }
            audioPacketCount += 1
            audioPayloadByteCount += audio.pcmPayload.count
        } catch {
            refuse(error)
        }
    }

    private func refuse(_ error: any Error) {
        rejectedMediaCount += 1
        if error as? UltraGridCompatibilityError == .unsupportedMode(UltraGridRTPPacketCodec.plaintextMode) {
            tallies.plaintextRefused += 1
        }
    }

    private func consumeVideo(_ packet: RTPPacket) {
        do {
            let decoded = try UltraGridCompatibilityMediaSinkDecoder.decodedRTP(
                packet,
                encryptedPayloadType: UltraGridCompatibility.encryptedVideoPayloadType,
                cipher: cipher
            )
            addVideo(try UltraGridVideoPacket(decoded))
        } catch {
            refuse(error)
            if cipher == nil { videoFrameReassemblyFailures += 1 }
        }
    }

    private func addVideo(_ packet: UltraGridVideoPacket) {
        let header = packet.rtp.header
        let frameID: UInt32
        switch packet.content {
        case let .parity(parity): frameID = parity.header.bufferNumber
        case let .fragment(fragment): frameID = fragment.frameID
        }
        videoSequence.record(header.sequenceNumber, timestamp: header.timestamp, ssrc: header.ssrc)
        if let currentVideoFrameID, currentVideoFrameID != frameID {
            finishCurrentVideoFrame()
        }
        countFramesNotReceived(before: frameID, sequence: header.sequenceNumber)
        currentVideoFrameID = frameID
        currentVideoPackets.append(packet)
        currentVideoBytes += packet.rtp.payload.count
        if currentVideoPackets.count > Self.maximumCurrentVideoPackets
            || currentVideoBytes > Self.maximumCurrentVideoBytes {
            rejectedMediaCount += 1
            videoFrameReassemblyFailures += 1
            currentVideoPackets.removeAll(keepingCapacity: true)
            currentVideoBytes = 0
            currentVideoFrameID = nil
        }
    }

    /// A sender leaves frame numbers out for frames it never sent, so a jump in the frame numbers counts
    /// only as far as packets are missing too.
    private func countFramesNotReceived(before frameID: UInt32, sequence: UInt16) {
        defer { lastVideoPacket = (frameID, sequence) }
        guard let lastVideoPacket else { return }
        let mask = UltraGridPayloadHeaderPacking.bufferNumberMask
        let step = (frameID &- lastVideoPacket.frameID) & mask
        guard step > 1, step <= mask / 2 else { return }
        let missingPackets = Int(sequence &- lastVideoPacket.sequence) - 1
        tallies.videoFramesNotReceived += max(0, min(Int(step) - 1, missingPackets))
    }

    private func finishCurrentVideoFrame(atEnd: Bool = false, stopped: Bool = false) {
        guard !currentVideoPackets.isEmpty else {
            currentVideoFrameID = nil
            currentVideoBytes = 0
            return
        }
        let isFirst = isFirstVideoFrame
        isFirstVideoFrame = false
        defer {
            currentVideoPackets.removeAll(keepingCapacity: true)
            currentVideoFrameID = nil
            currentVideoBytes = 0
        }
        do {
            let fragments = try UltraGridFECRecovery.recoverVideoFragments(from: currentVideoPackets)
            let frame = try UltraGridCompatibility.reassembleVideoFrame(fragments)
            if let previewAdapter,
               !previewAdapter.submit(try UltraGridCompatibility.receivedVideoFrame(frame, from: currentVideoPackets)) {
                throw UltraGridCompatibilityError.unsupportedMode("raw-video-preview-rejected")
            }
            videoFrameCount += 1
            videoPayloadByteCount += frame.count
        } catch {
            if countsBoundaryFramesSeparately, isCut(atStart: isFirst, atEnd: atEnd) {
                tallies.videoPartialBoundaryFrames += 1
                return
            }
            guard !(atEnd && stopped) else { return }
            rejectedMediaCount += 1
            videoFrameReassemblyFailures += 1
            videoFrameRecoveryFailed = true
        }
    }

    /// The first frame of a session lacks its beginning, or the last one its end.
    private func isCut(atStart: Bool, atEnd: Bool) -> Bool {
        let fragments = currentVideoPackets.compactMap(\.fragment)
        let lacksStart = !fragments.contains { $0.payloadOffset == 0 }
        let lacksEnd = !fragments.contains {
            Int($0.payloadOffset) + $0.fragmentPayload.count >= Int($0.framePayloadByteCount)
        }
        return (atStart && lacksStart) || (atEnd && lacksEnd)
    }
}
