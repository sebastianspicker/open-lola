// Compares what another side's SDP says about its audio stream with the session this side is about to run.
import Foundation

extension AES67ST2110L24SDP {
    /// The stream values both sides have to share. The port is not one of them: each side has its own, and the
    /// session setup exchanges them.
    public struct SessionShape: Equatable, Sendable {
        public var encoding: String
        public var sampleRateHertz: Int
        public var channelCount: Int
        public var framesPerPacket: Int

        public init(encoding: String, sampleRateHertz: Int, channelCount: Int, framesPerPacket: Int) {
            self.encoding = encoding
            self.sampleRateHertz = sampleRateHertz
            self.channelCount = channelCount
            self.framesPerPacket = framesPerPacket
        }
    }

    /// Throws with both values when `text` states something else than `session`. What the SDP leaves out
    /// is not checked.
    public static func requireMatch(_ text: String, session: SessionShape) throws {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        func value(of prefix: String) -> String? {
            lines.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        }
        // "a=rtpmap:<payload type> <encoding>/<clock rate>[/<channels>]"
        let format = value(of: "a=rtpmap:")?.split(separator: " ").dropFirst().first?
            .split(separator: "/").map(String.init) ?? []
        if let encoding = format.first, encoding.caseInsensitiveCompare(session.encoding) != .orderedSame {
            throw mismatch("encoding", encoding, session.encoding)
        }
        if format.count > 1, Int(format[1]) != session.sampleRateHertz {
            throw mismatch("sample rate", format[1], "\(session.sampleRateHertz)")
        }
        if format.count > 2, Int(format[2]) != session.channelCount {
            throw mismatch("channel count", format[2], "\(session.channelCount)")
        }
        if let packetTime = value(of: "a=ptime:") {
            // Compared in frames, because SDP writers round 0.125 ms differently.
            let frames = Double(packetTime).map { ($0 * Double(session.sampleRateHertz) / 1_000).rounded() }
            if frames != Double(session.framesPerPacket) {
                let milliseconds = Double(session.framesPerPacket) * 1_000 / Double(session.sampleRateHertz)
                throw mismatch("packet time (ms)", packetTime, "\(milliseconds)")
            }
        }
    }

    private static func mismatch(_ name: String, _ stated: String, _ session: String) -> AES67ST2110L24SDPError {
        .sessionMismatch("\(name): the SDP says \(stated), this session uses \(session)")
    }
}
