import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Converts host time and frame indices into media-clock anchors, packets, and drift estimates.
import Foundation

/// Reports `invalidSampleRate`, `invalidStreamID`, `invalidTimestamp`, and `insufficientDriftSamples` failures that stop invalid timing and drift control work before it reaches a live path.
/// Provides monotonic timestamp construction, comparison, and validation for audio/video alignment.
public enum MediaClock {
    public static func nanoseconds(forFrameCount frameCount: UInt64, sampleRateHertz: Int) -> UInt64 {
        guard sampleRateHertz > 0 else {
            return 0
        }
        let divisor = UInt64(sampleRateHertz)
        let product = frameCount.multipliedFullWidth(by: 1_000_000_000)
        guard product.high < divisor else {
            return UInt64.max
        }
        let division = divisor.dividingFullWidth(product)
        let roundingThreshold = (divisor + 1) / 2
        guard division.remainder >= roundingThreshold else {
            return division.quotient
        }
        let (rounded, overflow) = division.quotient.addingReportingOverflow(1)
        return overflow ? UInt64.max : rounded
    }
}

/// Summarizes `sampleCount`, `remoteDurationNanoseconds`, `localDurationNanoseconds`, and `offsetMicroseconds` calculated from timing observations in timing control.
public struct MediaClockDriftEstimate: Codable, Equatable, Sendable {
    public var sampleCount: Int
    public var remoteDurationNanoseconds: UInt64
    public var localDurationNanoseconds: UInt64
    public var offsetMicroseconds: Double
    public var driftSlopePartsPerMillion: Double
    public var correctionBoundary: DriftCorrectionLocation

    public init(
        sampleCount: Int,
        remoteDurationNanoseconds: UInt64,
        localDurationNanoseconds: UInt64,
        offsetMicroseconds: Double,
        driftSlopePartsPerMillion: Double,
        correctionBoundary: DriftCorrectionLocation = .outsideCallback
    ) {
        self.sampleCount = sampleCount
        self.remoteDurationNanoseconds = remoteDurationNanoseconds
        self.localDurationNanoseconds = localDurationNanoseconds
        self.offsetMicroseconds = offsetMicroseconds
        self.driftSlopePartsPerMillion = driftSlopePartsPerMillion
        self.correctionBoundary = correctionBoundary
    }
}
