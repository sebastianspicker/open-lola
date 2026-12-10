import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Collects measurement evidence evidence, report values, and verdict context so serialized results retain the fields required for review and validation.
import Foundation

/// Defines the finite structured result values recorded by reference-rig artifacts for deterministic validation and report interpretation.
public enum ReferenceNetworkTopology: String, CaseIterable, Codable, Equatable, Sendable {
    case singleHost
    case directWired
    case dedicatedSwitch
    case campus
}

/// Defines the finite structured result values recorded by reference-rig artifacts for deterministic validation and report interpretation.
public enum ReferenceSampleRateDispositionState: String, Codable, Equatable, Sendable {
    case accepted
    case rejected
    case notTested
}

/// Captures structured result required to validate, interpret, and reproduce a reference-rig result.
public struct ReferenceMacPowerSettings: Codable, Equatable, Sendable {
    public var powerSource: String
    public var automaticSleep: String
    public var displaySleep: String
    public var lowPowerMode: String
    public var appNapPolicy: String
}

/// Captures execution profile required to validate, interpret, and reproduce a reference-rig result.
public struct ReferenceMacProfile: Codable, Equatable, Sendable {
    public var label: String
    public var hostName: String
    public var modelIdentifier: String
    public var siliconGeneration: String
    public var ramGigabytes: Int
    public var macOSProductVersion: String
    public var macOSBuild: String
    public var ethernetAdapterPath: String
    public var wiredInterfaceBSDName: String
    public var wiredInterfaceLinkSpeedMbps: Int
    public var power: ReferenceMacPowerSettings
}

/// Captures structured result required to validate, interpret, and reproduce a reference-rig result.
public struct ReferenceBufferFrameRange: Codable, Equatable, Sendable {
    public var minimum: Int
    public var maximum: Int
}

/// Captures structured result required to validate, interpret, and reproduce a reference-rig result.
public struct ReferenceAudioPath: Codable, Equatable, Sendable {
    public var interfaceModel: String
    public var connectionPath: String
    public var driverPackage: String
    public var driverVersion: String
    public var firmwareVersion: String
    public var driverMode: String
    public var totalMixVersion: String
    public var totalMixRouteSnapshot: String
    public var clockSource: String
    public var sampleRateSource: String
    public var sampleRateConversion: SampleRateConversionState
    public var madiOpticalState: String
    public var madiCoaxState: String
    public var channelCount: Int
    public var inputChannelLabels: [String]
    public var outputChannelLabels: [String]
    public var coreAudioInputUID: String
    public var coreAudioOutputUID: String
    public var cableLoopDescription: String
    public var currentBufferFrameSize: Int
    public var acceptedBufferFrameRange: ReferenceBufferFrameRange
    public var inputLatencyFrames: Int
    public var outputLatencyFrames: Int
    public var inputSafetyOffsetFrames: Int
    public var outputSafetyOffsetFrames: Int
}

/// Captures structured result required to validate, interpret, and reproduce a reference-rig result.
public struct ReferenceSampleRateDisposition: Codable, Equatable, Sendable {
    public var sampleRateHertz: Int
    public var disposition: ReferenceSampleRateDispositionState
    public var requestedBufferFrameSizes: [Int]
    public var acceptedBufferFrameSizes: [Int]
    public var notes: String
}

/// Captures report contents required to validate, interpret, and reproduce a reference-rig result.
public struct ReferenceRigReport: ReportValidatingArtifact, PrettyJSONCodable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var capturedAt: String
    public var referenceMacs: [ReferenceMacProfile]
    public var audioPath: ReferenceAudioPath
    public var sampleRateMatrix: [ReferenceSampleRateDisposition]
    public var networkProfiles: [ReferenceNetworkProfile]
    public var thresholds: ReferenceRigThresholds
    public var verdict: MeasurementVerdict
    public var notes: String
}
