import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Implements RmeFastestAudioPath audio-path behavior, isolating device and sample handling from higher-level routing.
import Foundation
import OpenLolaEvidenceModels

/// Defines `driverKit`, `kernelExtension`, `classCompliant`, and `unknown` states used to make rme madi driver mode decisions in MADI full-duplex transport.
public enum RmeMadiDriverMode: String, Codable, Equatable, Sendable {
    case driverKit
    case kernelExtension
    case classCompliant
    case unknown
}

/// Preserves `driverPackage`, `driverVersion`, `firmwareVersion`, and `driverMode` needed to distinguish measured MADI full-duplex transport behavior from configuration claims.
public struct RmeMadiDriverEvidence: Codable, Equatable, Sendable {
    public var driverPackage: String
    public var driverVersion: String
    public var firmwareVersion: String
    public var driverMode: RmeMadiDriverMode
    public var totalMixVersion: String
    public var totalMixSnapshot: String
    public var clockSource: String
    public var sampleRateSource: String
    public var sampleRateConversion: SampleRateConversionState
    public var routingNotes: String
}

/// Reports `emptyField`, `nonPositiveField`, `missingRequiredSampleRate`, and `missingRequiredFrameSize` failures that stop invalid MADI full-duplex transport work before it reaches a live path.
public enum RmeFastestAudioPathValidationError: Error, Equatable, Sendable,
    ValidationEmptyFieldError,
    ValidationNonPositiveFieldError {
    case emptyField(String)
    case nonPositiveField(String)
    case missingRequiredSampleRate(Int)
    case missingRequiredFrameSize(sampleRateHertz: Int, framesPerBuffer: Int)
    case passWithPlaceholderField(String)
    case passWithoutRmeMadiDevice
    case passWithoutFullDuplexRmeDevice
    case passWithoutConcreteDriverMode
    case passWithoutDedicatedRmeDriver
    case passWithAggregateDevice
    case passWithAggregateRouting(String)
    case passWithSampleRateConversion(SampleRateConversionState)
    case passWithoutClockDomain
    case passSampleRateOutsideRanges(Int)
    case passBufferFramesOutsideCandidates(Int)
    case passChannelCountExceedsDeviceChannels(
        channelCount: Int,
        inputChannels: Int,
        outputChannels: Int
    )
    case passWithoutThunderboltRmePath
    case passWithoutLoopbackPass
    case passWithoutMatchingLoopbackDeviceUID
    case passWithoutSupportedSampleRate(Int)
    case passWithoutAcceptedStableMode(sampleRateHertz: Int)
    case passSelectedModeIsNotFastestStable(selected: AudioMode, fastest: AudioMode)
}

/// Records `id`, `title`, `capturedAt`, and `inventoryCapturedAt` so MADI full-duplex transport measurements and verdicts can be checked after a run.
public struct RmeFastestAudioPathReport: ReportValidatingArtifact, Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var capturedAt: String
    public var inventoryCapturedAt: String
    public var inventoryHostName: String
    public var rmeDevice: CoreAudioDeviceInventory
    public var driverEvidence: RmeMadiDriverEvidence
    public var loopbackReport: EndpointLoopbackReport
    public var verdict: MeasurementVerdict
    public var notes: String
}
