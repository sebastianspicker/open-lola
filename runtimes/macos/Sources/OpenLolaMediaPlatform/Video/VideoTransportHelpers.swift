// Validates video stream fields and converts transport timing values without hidden defaults.
import Foundation
import OpenLolaEvidenceModels

public func isRawOrIntraFrameTransportMode(_ mode: VideoTransportMode) -> Bool {
    mode == .raw || mode == .intraFrame
}

public func normalizedVideoPixelFormat(_ pixelFormat: String) -> String {
    switch pixelFormat.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "bgra", "bgra8", "32bgra", "kcvpixelformattype_32bgra":
        return "bgra8"
    case "rgba", "rgba8", "32rgba":
        return "rgba8"
    case "rgb", "rgb24", "synthetic-rgb":
        return "rgb24"
    case "2vuy", "yuvs", "yuv422":
        return "yuv422"
    default:
        return pixelFormat.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

public func videoBytesPerPixel(for pixelFormat: String) -> Int {
    switch normalizedVideoPixelFormat(pixelFormat) {
    case "rgb24":
        return 3
    case "bgra8", "rgba8":
        return 4
    case "yuv422":
        return 2
    default:
        return 1
    }
}

func requiredVideoTransportRunString(
    _ argument: String,
    _ values: [String: String]
) throws -> String {
    guard let value = values[argument], !value.isEmpty else {
        throw VideoTransportRunConfigurationError.missingRequiredArgument(argument)
    }
    return value
}

func requiredVideoTransportRunPositiveInteger(
    _ argument: String,
    _ values: [String: String]
) throws -> Int {
    let value = try requiredVideoTransportRunString(argument, values)
    guard let integer = Int(value) else {
        throw VideoTransportRunConfigurationError.invalidInteger(argument: argument, value: value)
    }
    guard integer > 0 else {
        throw VideoTransportRunConfigurationError.nonPositiveArgument(argument)
    }
    return integer
}

func optionalVideoTransportRunPositiveInteger(
    _ argument: String,
    _ values: [String: String],
    defaultValue: Int
) throws -> Int {
    guard values[argument] != nil else {
        return defaultValue
    }
    return try requiredVideoTransportRunPositiveInteger(argument, values)
}

func optionalVideoTransportRunPositiveUInt32(
    _ argument: String,
    _ values: [String: String],
    defaultValue: UInt32
) throws -> UInt32 {
    guard let value = values[argument] else {
        return defaultValue
    }
    guard let integer = UInt32(value) else {
        throw VideoTransportRunConfigurationError.invalidInteger(argument: argument, value: value)
    }
    guard integer > 0 else {
        throw VideoTransportRunConfigurationError.nonPositiveArgument(argument)
    }
    return integer
}

func optionalVideoTransportRunPositiveDouble(
    _ argument: String,
    _ values: [String: String],
    defaultValue: Double
) throws -> Double {
    guard let value = values[argument] else {
        return defaultValue
    }
    guard let double = Double(value) else {
        throw VideoTransportRunConfigurationError.invalidDouble(argument: argument, value: value)
    }
    guard double > 0 else {
        throw VideoTransportRunConfigurationError.nonPositiveArgument(argument)
    }
    return double
}

func requiredVideoTransportRunPort(_ values: [String: String]) throws -> UInt16 {
    let rawPort = try requiredVideoTransportRunPositiveInteger("--port", values)
    guard rawPort <= Int(UInt16.max) else {
        throw VideoTransportRunConfigurationError.invalidPort(rawPort)
    }
    return UInt16(rawPort)
}

func optionalVideoTransportRunSourceRole(
    _ argument: String,
    _ values: [String: String],
    defaultValue: VideoStreamRole
) throws -> VideoStreamRole {
    guard let value = values[argument] else {
        return defaultValue
    }
    guard let role = VideoStreamRole(rawValue: value), role != .disabled else {
        throw VideoTransportRunConfigurationError.invalidSourceRole(value)
    }
    return role
}

public func videoTransportPacketAgeMetrics(for values: [Double]) -> UdpPcmPacketAgeMetrics {
    let sorted = values.sorted()
    return UdpPcmPacketAgeMetrics(
        p50Microseconds: percentile(sorted, 0.50, rank: .interpolatedIndex),
        p95Microseconds: percentile(sorted, 0.95, rank: .interpolatedIndex),
        p99Microseconds: percentile(sorted, 0.99, rank: .interpolatedIndex),
        maxMicroseconds: values.max() ?? 0
    )
}
