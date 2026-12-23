import OpenLolaSessionDomain
// Words the reason a responder gives when it refuses a session, and the error a refused proposer ends with.
import Foundation

private let directPeerRejectionMaximumCharacters = 512

/// The peer refused the session; `reason` is its text, made safe to show on one line.
struct DirectPeerSessionRejectedError: Error, Equatable, CustomStringConvertible {
    let reason: String

    init(peerReason: String) {
        reason = directPeerOneLine(peerReason)
    }

    var description: String { Self.prefix + reason }

    private static let prefix = "the peer rejected the session: "

    /// The reason in the last refusal that the end of a peer's error log names, or nil.
    static func reason(inErrorLogAt path: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let tail: UInt64 = 65_536
        guard let size = try? handle.seekToEnd(),
              (try? handle.seek(toOffset: size > tail ? size - tail : 0)) != nil,
              let data = try? handle.readToEnd() else { return nil }
        // swiftlint:disable:next optional_data_string_conversion
        let line = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).last { $0.contains(prefix) }
        guard let line, let start = line.range(of: prefix)?.upperBound else { return nil }
        return directPeerOneLine(String(line[start...]))
    }
}

/// The peer accepted the session and failed before its media started.
struct DirectPeerSessionPeerFailedError: Error, Equatable, CustomStringConvertible {
    let reason: String

    init(peerReason: String) {
        reason = directPeerOneLine(peerReason)
    }

    var description: String { "the peer ended the session with an error: \(reason)" }
}

/// Text from the peer as one bounded line without control characters.
func directPeerOneLine(_ text: String) -> String {
    text.unicodeScalars.prefix(directPeerRejectionMaximumCharacters)
        .map { CharacterSet.controlCharacters.union(.newlines).contains($0) ? " " : String($0) }
        .joined()
}

/// The text sent to a refused proposer. Only fixed words, numbers and format names: no identifiers or paths.
func directPeerRejectionReason(_ error: any Error) -> String {
    let reason = (error as? SessionValidationError).flatMap(directPeerRejectionReason)
        ?? (error as? DirectPeerSessionAVRuntimeError).flatMap(directPeerRejectionReason)
        ?? "the responder could not accept the proposal"
    return String(reason.prefix(directPeerRejectionMaximumCharacters))
}

private func directPeerRejectionReason(_ error: SessionValidationError) -> String? {
    directPeerAudioRejectionReason(error)
        ?? directPeerVideoRejectionReason(error)
        ?? directPeerSessionShapeRejectionReason(error)
}

private func directPeerAudioRejectionReason(_ error: SessionValidationError) -> String? {
    switch error {
    case .unsupportedSampleRate(let rate): "sample rate \(rate) Hz is not supported"
    case .unsupportedFramesPerPacket(let frames): "\(frames) frames per packet are not supported"
    case .unsupportedSampleFormat(let format): "sample format \(format) is not supported"
    case .unsupportedChannelCount(let requested, let available):
        "\(requested) audio channels requested, \(available) available"
    case .unsupportedPayloadType(let type): "audio payload type \(type) is not supported"
    default: nil
    }
}

private func directPeerVideoRejectionReason(_ error: SessionValidationError) -> String? {
    switch error {
    case .unsupportedVideoRole(let role): "video role \(role) is not supported"
    case .unsupportedVideoPixelFormat(let format): "video pixel format \(format.rawValue) is not supported"
    case .unsupportedVideoTransportFormat(let format): "video transport format \(format.rawValue) is not supported"
    case .unsupportedVideoResolution(let width, let height): "video resolution \(width)x\(height) is not supported"
    case .unsupportedVideoFrameRate(let numerator, let denominator):
        "video frame rate \(numerator)/\(denominator) is not supported"
    case .tooManyEnabledVideoStreams(let requested, let maximum):
        "\(requested) video streams requested, at most \(maximum) allowed"
    default: nil
    }
}

private func directPeerSessionShapeRejectionReason(_ error: SessionValidationError) -> String? {
    switch error {
    case .peerMismatch: "the peer IDs do not match"
    case .unsupportedLatencyProfile(let profile): "latency profile \(profile.rawValue) is not supported"
    case .unsupportedRxBufferProfile(let profile): "receive buffer profile \(profile.rawValue) is not supported"
    case .profileDisallowsEnabledVideo(let profile): "latency profile \(profile.rawValue) does not allow video"
    case .profileRequiresEnabledVideo(let profile): "latency profile \(profile.rawValue) requires video"
    case .mtuOutOfRange(let requested, let minimum, let maximum):
        "MTU \(requested) is outside \(minimum) to \(maximum) bytes"
    case .invalidMTURange: "the MTU ranges of the two peers do not overlap"
    case .invalidStreamID, .duplicateStreamID: "the proposal numbers its streams wrongly"
    default: "the proposal has an invalid field"
    }
}

private func directPeerRejectionReason(_ error: DirectPeerSessionAVRuntimeError) -> String? {
    // The details are fixed words of this program, not text of either peer.
    switch error {
    case .acceptedVideoStreamMismatch(let detail):
        "the proposed video stream does not match the responder's settings: \(detail)"
    case .unsupportedAudioCompressionShape(let detail):
        "the proposed audio stream does not match the responder's settings: \(detail)"
    default: nil
    }
}
