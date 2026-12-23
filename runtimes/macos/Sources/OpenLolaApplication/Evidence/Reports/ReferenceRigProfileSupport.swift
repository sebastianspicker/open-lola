import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Declares measurement evidence configuration and value types with input checks so parsers, runners, and tests apply the same invariants.
import Foundation

/// Captures acceptance policy required to validate, interpret, and reproduce a reference-rig result.
public struct ReferenceDscpPolicy: Codable, Equatable, Sendable {
    public var requestedValue: Int?
    public var observedValue: Int?
    public var classification: UdpPcmDscpClassification
    public var policy: String
    public var notTestedReason: String?
}

/// Captures execution profile required to validate, interpret, and reproduce a reference-rig result.
public struct ReferenceNetworkProfile: Codable, Equatable, Sendable {
    public var label: String
    public var topology: ReferenceNetworkTopology
    public var senderMacLabel: String
    public var receiverMacLabel: String
    public var routeDescription: String
    public var vlanState: String
    public var senderInterfaceName: String
    public var receiverInterfaceName: String
    public var linkSpeedMbps: Int
    public var mtu: Int
    public var senderIPAddress: String
    public var receiverIPAddress: String
    public var packetCaptureHost: String
    public var packetCaptureInterface: String
    public var packetCapturePoint: String
    public var captureFilter: String
    public var dscp: ReferenceDscpPolicy
}

/// Captures acceptance thresholds required to validate, interpret, and reproduce a reference-rig result.
public struct ReferenceRigThresholds: Codable, Equatable, Sendable {
    public var primaryStableBufferFrames: Int
    public var stretchStableBufferFrames: Int
    public var fallbackStableBufferFrames: Int
    public var builtInDevicesAllowedForPass: Bool
    public var callbackP99MaxMicroseconds: Double
    public var callbackMaxMicroseconds: Double
    public var allowedUnderruns: Int
    public var packetAgeP99MaxMicroseconds: Double
    public var packetAgeMaxMicroseconds: Double
    public var packetLossMaxPackets: Int
    public var allowedVerdicts: [MeasurementVerdict]
}

/// Describes failures that prevent reference-rig inputs or evidence from satisfying the required validation invariants.
public enum ReferenceRigValidationError: Error, Equatable, Sendable,
    ValidationEmptyFieldError,
    ValidationMalformedFieldError,
    ValidationNonPositiveFieldError,
    ValidationNegativeFieldError {
    case emptyField(String)
    case malformedField(String)
    case nonPositiveField(String)
    case negativeField(String)
    case emptyCollection(String)
    case invalidBufferFrameRange
    case acceptedSampleRateWithoutAcceptedBuffers(Int)
    case missingRequiredSampleRate(Int)
    case missingRequiredNetworkTopology(ReferenceNetworkTopology)
    case invalidDscpValue(Int)
    case missingDscpObservedValue(String)
    case missingDscpNotTestedReason(String)
    case unorderedThreshold(String)
    case invalidThresholdTarget(String)
    case missingReferenceMacs(minimum: Int, actual: Int)
    case passWithPlaceholderField(String)
    case passWithoutRmeMadiPath
    case passContradiction(PassContradiction)
    case passWithoutThunderboltRmePath
    case passWithoutDedicatedRmeDriver
    case passWithSampleRateConversion(SampleRateConversionState)
    case passWithoutDscpClassification(String)
    case passAllowsBuiltInDevices
}

extension ReferenceRigValidationError: ValidationEmptyListError {
    public static func emptyList(_ field: String) -> ReferenceRigValidationError {
        .emptyCollection(field)
    }
}
