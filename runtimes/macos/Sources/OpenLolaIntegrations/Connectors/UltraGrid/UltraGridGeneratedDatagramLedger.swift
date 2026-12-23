import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Counts and samples the datagrams a session generates, without one stream waiting for the other.
import Foundation

/// What the datagrams of a session added up to, whole session.
struct UltraGridStreamTotals: Sendable {
    private static let rememberedVideoFrames = 16

    private(set) var audioDatagramCount = 0
    private(set) var videoDatagramCount = 0
    private(set) var audioPayloadByteCount = 0
    private(set) var videoFramePayloadByteCount = 0
    private(set) var rtpPayloadByteCount = 0
    private var recentVideoFrames: [UInt32] = []

    init(_ datagrams: [UltraGridCompatibilityDatagram] = []) {
        for datagram in datagrams { add(datagram) }
    }

    mutating func add(_ datagram: UltraGridCompatibilityDatagram) {
        rtpPayloadByteCount += datagram.rtp.payload.count
        switch datagram.stream {
        case .audio:
            audioDatagramCount += 1
            audioPayloadByteCount += (try? UltraGridAudioPayload.decode(datagram.rtp.payload))?.pcmPayload.count ?? 0
        case .video:
            videoDatagramCount += 1
            addVideoFrame(datagram.rtp.payload)
        }
    }

    func adding(_ other: UltraGridStreamTotals) -> UltraGridStreamTotals {
        var sum = self
        sum.audioDatagramCount += other.audioDatagramCount
        sum.videoDatagramCount += other.videoDatagramCount
        sum.audioPayloadByteCount += other.audioPayloadByteCount
        sum.videoFramePayloadByteCount += other.videoFramePayloadByteCount
        sum.rtpPayloadByteCount += other.rtpPayloadByteCount
        return sum
    }

    /// Each frame's size counts once, however many fragments of it pass.
    private mutating func addVideoFrame(_ payload: Data) {
        let start = [UInt8](payload.prefix(UltraGridVideoPayloadHeader.byteCount))
        guard let header = try? UltraGridVideoPayloadHeader.decode(start),
              !recentVideoFrames.contains(header.bufferNumber) else { return }
        if recentVideoFrames.count == Self.rememberedVideoFrames { recentVideoFrames.removeFirst() }
        recentVideoFrames.append(header.bufferNumber)
        // The size is the sender's claim; a sum of such claims must not overflow.
        let sum = videoFramePayloadByteCount.addingReportingOverflow(Int(header.payloadByteCount))
        videoFramePayloadByteCount = sum.overflow ? Int.max : sum.partialValue
    }
}

final class UltraGridGeneratedDatagramLedger: @unchecked Sendable {
    /// What belongs to one stream; its lock is taken by that stream's sender only.
    private final class Lane {
        let lock = NSLock()
        var totals = UltraGridStreamTotals()
        var attempted = 0
        var evidenceIsFull = false
    }

    private let audio = Lane()
    private let video = Lane()
    private let evidenceLimit = 256
    /// Guards the two values below; both streams take it, and only until the sample is full.
    private let sharedLock = NSLock()
    private var evidence: [UltraGridCompatibilityDatagram] = []
    private var storedVideoFailure: String?

    /// What went wrong with sending the video while the audio went on.
    var videoFailure: String? {
        get { sharedLock.withLock { storedVideoFailure } }
        set { sharedLock.withLock { storedVideoFailure = newValue } }
    }

    func record(_ datagram: UltraGridCompatibilityDatagram) {
        let lane = datagram.stream == .audio ? audio : video
        lane.lock.lock()
        defer { lane.lock.unlock() }
        lane.attempted += 1
        lane.totals.add(datagram)
        guard !lane.evidenceIsFull else { return }
        sharedLock.withLock {
            if evidence.count < evidenceLimit { evidence.append(datagram) }
            lane.evidenceIsFull = evidence.count >= evidenceLimit
        }
    }

    var totals: UltraGridStreamTotals {
        audio.lock.withLock { audio.totals }.adding(video.lock.withLock { video.totals })
    }

    func snapshot() -> (attempted: Int, evidence: [UltraGridCompatibilityDatagram]) {
        let attempted = audio.lock.withLock { audio.attempted } + video.lock.withLock { video.attempted }
        return (attempted, sharedLock.withLock { evidence })
    }
}
