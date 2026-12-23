// Decides which received datagrams count, and keeps the totals and the evidence sample of those.
import Foundation
import OpenLolaTransport

struct UltraGridSocketReceiveEvidenceLedger {
    let evidenceLimit: Int
    private let observer: UltraGridIncrementalReceiveObserver?
    private let nowNanoseconds: @Sendable () -> UInt64
    private var sources: ExternalConnectorSourceLock
    private(set) var receivedDatagramCount = 0
    private(set) var refusals = ExternalConnectorRefusals()
    private(set) var totals = UltraGridStreamTotals()
    private(set) var evidence: [UltraGridCompatibilityDatagram] = []

    var senderTakeoverCount: Int { sources.takeoverCount }

    init(
        evidenceLimit: Int,
        observer: UltraGridIncrementalReceiveObserver? = nil,
        peer: String = "0.0.0.0",
        nowNanoseconds: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }
    ) {
        self.evidenceLimit = max(0, evidenceLimit)
        self.observer = observer
        self.nowNanoseconds = nowNanoseconds
        sources = ExternalConnectorSourceLock(peer: peer)
    }

    /// One datagram from the network. Another sender's is refused before it is decoded; only media that
    /// decodes, on the port of its kind, is recorded and can make its sender the one of the session.
    mutating func take(
        _ data: Data,
        host: String,
        port: UInt16,
        request: UltraGridSocketReceiveAvailableRequest
    ) {
        let now = nowNanoseconds()
        guard sources.admits(host: host, port: nil, now: now) else {
            refusals.refuseForeign()
            return
        }
        let rtp: RTPPacket
        let decoded: UltraGridDecodedMedia?
        do {
            rtp = try RTPPacket.decode(data)
            let packet = try UltraGridRTPPacketCodec.decodePacket(
                rtp,
                registry: request.payloadRegistry,
                cipher: request.cipher
            )
            guard packet.datagram.stream == request.stream else {
                refusals.refuse("media of the other stream on this port")
                return
            }
            decoded = try Self.decodedMedia(packet)
        } catch {
            refusals.refuse(error)
            return
        }
        if sources.accept(host: host, port: nil, now: now) { observer?.senderChanged() }
        record(UltraGridCompatibilityDatagram(
            stream: request.stream,
            sourceHost: host,
            sourcePort: port,
            destinationPort: request.port,
            rtp: rtp
        ), decoded: decoded)
    }

    /// Audio must also be PCM that can be played.
    private static func decodedMedia(_ packet: UltraGridDecodedPacket) throws -> UltraGridDecodedMedia? {
        if let audio = packet.audio {
            let block = try UltraGridCompatibilityMediaSinkDecoder.decodedPCM(audio)
            return .audio(packet.datagram.rtp.header, audio, block)
        }
        return packet.video.map(UltraGridDecodedMedia.video)
    }

    /// `datagram` is counted and sampled as it arrived; `decoded` only spares the observer the work.
    mutating func record(_ datagram: UltraGridCompatibilityDatagram, decoded: UltraGridDecodedMedia? = nil) {
        receivedDatagramCount += 1
        totals.add(datagram)
        observer?.record(datagram, decoded: decoded)
        if evidence.count < evidenceLimit {
            evidence.append(datagram)
        }
    }

    func observationSummary(stopped: Bool = false) -> UltraGridIncrementalReceiveSummary? {
        observer?.finish(stopped: stopped)
    }
}
