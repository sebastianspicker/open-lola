import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Collects direct-peer session evidence, report values, and verdict context so serialized results retain the fields required for review and validation.
import Foundation

/// Represents EndpointLoopbackDevice values used by direct peer sessions.
public struct EndpointLoopbackDevice: Codable, Equatable, Sendable {
    public var name: String
    public var uid: String
    public var transportType: String
    public var clockDomain: UInt32?
}

/// Represents the EndpointLoopbackMetrics produced by direct peer sessions without exposing its execution state.
public struct EndpointLoopbackMetrics: Codable, Equatable, Sendable {
    public var reportedInputLatencyFrames: Int
    public var reportedOutputLatencyFrames: Int
    public var inputSafetyOffsetFrames: Int
    public var outputSafetyOffsetFrames: Int
    public var measuredAnalogRoundTripMilliseconds: Double
    public var correctedOneWayMilliseconds: Double
    public var hiddenBufferGrowthDetected: Bool
}

/// Represents the EndpointModeResult produced by direct peer sessions without exposing its execution state.
public struct EndpointModeResult: Codable, Equatable, Sendable {
    public var mode: AudioMode
    public var accepted: Bool
    public var stable: Bool
    public var rejectionReason: String?
    public var callback: EndpointCallbackMetrics?
    public var loopback: EndpointLoopbackMetrics?
    public var notes: String
}

/// Represents the SampleRateLoopbackResult produced by direct peer sessions without exposing its execution state.
public struct SampleRateLoopbackResult: Codable, Equatable, Sendable {
    public var sampleRateHertz: Int
    public var supported: Bool
    public var unsupportedReason: String?
    public var modeResults: [EndpointModeResult]
}

/// Runs EndpointStabilityRun while keeping its stateful execution separate from report validation.
public struct EndpointStabilityRun: Codable, Equatable, Sendable {
    public var mode: AudioMode
    public var durationSeconds: Int
    public var callback: EndpointCallbackMetrics
    public var dropoutEvents: Int
    public var hiddenBufferGrowthDetected: Bool
    public var notes: String
}

/// Enumerates failures that callers must handle when working with direct peer sessions.
public enum EndpointLoopbackValidationError: Error, Equatable, Sendable {
    case emptyField(String)
    case nonPositiveField(String)
    case negativeField(String)
    case unorderedCallbackMetrics
    case missingRequiredSampleRate(Int)
    case duplicateSampleRate(Int)
    case unsupportedSampleRateMissingReason(Int)
    case supportedSampleRateMissingModes(Int)
    case modeSampleRateMismatch(expected: Int, actual: Int)
    case duplicateFrameSize(sampleRateHertz: Int, framesPerBuffer: Int)
    case missingRequiredFrameSize(sampleRateHertz: Int, framesPerBuffer: Int)
    case acceptedModeMissingCallbackMetrics(sampleRateHertz: Int, framesPerBuffer: Int)
    case acceptedModeMissingLoopbackMetrics(sampleRateHertz: Int, framesPerBuffer: Int)
    case rejectedModeMissingReason(sampleRateHertz: Int, framesPerBuffer: Int)
    case rejectedModeMarkedStable(sampleRateHertz: Int, framesPerBuffer: Int)
    case selectedModeNotAccepted
    case selectedModeNotStable
    case stabilityModeMismatch
    case stabilityRunTooShort(seconds: Int)
    case eightFrameStabilityRunTooShort(seconds: Int, minimumSeconds: Int)
    case dropoutEventsDetected(Int)
    case hiddenBufferGrowthDetected
    case passContradiction(PassContradiction)
}

/// Captures EndpointLoopbackReport evidence in a stable form for validation and serialized reporting.
public struct EndpointLoopbackReport: ReportValidatingArtifact, Codable, Equatable, Sendable {
    public static let requiredSampleRates = [48_000, 96_000, 192_000]
    public static let requiredFrameSizes = [8, 16, 32, 64, 128]
    public static let minimumStabilityDurationSeconds = 1_800
    public static let minimumExtremeLowLatencyDurationSeconds = 7_200

    public var id: String
    public var title: String
    public var capturedAt: String
    public var hardware: HardwareIdentity
    public var route: RouteIdentity
    public var device: EndpointLoopbackDevice
    public var selectedMode: AudioMode
    public var sampleRates: [SampleRateLoopbackResult]
    public var stabilityRun: EndpointStabilityRun
    public var verdict: MeasurementVerdict
    public var notes: String

}
