import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Tracks deferred LoLa parity features with category, status, rationale, and validation rules so known gaps remain visible in release reports.
import Foundation

/// Defines the finite classification values recorded by LoLa-parity deferral artifacts for deterministic validation and report interpretation.
public enum LoLaParityFeatureCategory: String, Codable, Equatable, Sendable {
    case topology
    case video
    case appRuntime
    case monitoring
    case session
    case recording
    case testSignal
    case windowsCompatibility = "compatibility"
}

/// Builds deterministic partial LoLa-parity deferral fixtures for validation and tests.
public enum LoLaParityFeatureStatus: String, Codable, Equatable, Sendable {
    case deferred
    case requested
    case measured
}

/// Captures structured result required to validate, interpret, and reproduce a LoLa-parity deferral result.
public struct LoLaParityDeferredFeature: Codable, Equatable, Sendable {
    public var featureId: String
    public var title: String
    public var category: LoLaParityFeatureCategory
    public var status: LoLaParityFeatureStatus
    public var promotionGate: String
    public var requiredEvidenceBeforePromotion: [String]
    public var ownMeasuredReportId: String
    public var preservesDefaultAudioPlayoutLatency: Bool
    public var changesNativeUdpPcmDefaults: Bool
    public var uiOwnsRealtimePaths: Bool
    public var notes: String
}

/// Describes failures that prevent LoLa-parity deferral inputs or evidence from satisfying the required validation invariants.
public enum LoLaParityDeferredValidationError: Error, Equatable, Sendable,
    ValidationEmptyFieldError,
    ValidationEmptyListError {
    case emptyField(String)
    case emptyList(String)
    case duplicateFeatureId(String)
    case measuredFeatureWithoutReport(String)
    case passWithoutMeasuredRun
    case passBlocksFastestPath
    case passWithoutG10PromotionGate
    case passWithoutNativePacketDefaultProtection
    case passWithoutMeasuredFeatureReport(String)
    case passWithDefaultAudioLatencyRisk(String)
    case passChangesNativePacketDefaults(String)
    case passWithUIRealtimeOwnership(String)
}

/// Captures report contents required to validate, interpret, and reproduce a LoLa-parity deferral result.
public struct LoLaParityDeferredLedgerReport: ReportValidatingArtifact, Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var capturedAt: String
    public var runMode: MeasurementMethodology
    public var nativePacketContractId: String
    public var nativePacketContractDefaultsProtected: Bool
    public var g10PassRequiredBeforePromotion: Bool
    public var fastestPathBlockedByParity: Bool
    public var features: [LoLaParityDeferredFeature]
    public var verdict: MeasurementVerdict
    public var notes: String

    public static func decode(from data: Data) throws -> LoLaParityDeferredLedgerReport {
        try JSONDecoder().decode(LoLaParityDeferredLedgerReport.self, from: data)
    }

    public func validate() throws {
        try validateIdentity()
        try validateFeatures()
        try VerdictValidationPolicy.validatePass(verdict) {
            try validatePassVerdict()
        }
    }

    private func validateIdentity() throws {
        try LoLaParityDeferredValidator.requireNonEmpty(id, "id")
        try LoLaParityDeferredValidator.requireNonEmpty(title, "title")
        try LoLaParityDeferredValidator.requireNonEmpty(capturedAt, "capturedAt")
        try LoLaParityDeferredValidator.requireNonEmpty(nativePacketContractId, "nativePacketContractId")
        try LoLaParityDeferredValidator.requireNonEmpty(notes, "notes")
    }

    private func validateFeatures() throws {
        guard !features.isEmpty else {
            throw LoLaParityDeferredValidationError.emptyList("features")
        }

        var seenIds: Set<String> = []
        for feature in features {
            try LoLaParityDeferredValidator.requireNonEmpty(feature.featureId, "features.featureId")
            try LoLaParityDeferredValidator.requireNonEmpty(feature.title, "features.title")
            try LoLaParityDeferredValidator.requireNonEmpty(feature.promotionGate, "features.promotionGate")
            try LoLaParityDeferredValidator.requireNonEmpty(feature.notes, "features.notes")
            guard !feature.requiredEvidenceBeforePromotion.isEmpty else {
                throw LoLaParityDeferredValidationError.emptyList("features.requiredEvidenceBeforePromotion")
            }
            for evidence in feature.requiredEvidenceBeforePromotion {
                try LoLaParityDeferredValidator.requireNonEmpty(evidence, "features.requiredEvidenceBeforePromotion")
            }
            guard seenIds.insert(feature.featureId).inserted else {
                throw LoLaParityDeferredValidationError.duplicateFeatureId(feature.featureId)
            }
            if feature.status == .measured && feature.ownMeasuredReportId.isEmpty {
                throw LoLaParityDeferredValidationError.measuredFeatureWithoutReport(feature.featureId)
            }
        }
    }

    private func validatePassVerdict() throws {
        guard runMode == .measured else {
            throw LoLaParityDeferredValidationError.passWithoutMeasuredRun
        }
        guard !fastestPathBlockedByParity else {
            throw LoLaParityDeferredValidationError.passBlocksFastestPath
        }
        guard g10PassRequiredBeforePromotion else {
            throw LoLaParityDeferredValidationError.passWithoutG10PromotionGate
        }
        guard nativePacketContractDefaultsProtected else {
            throw LoLaParityDeferredValidationError.passWithoutNativePacketDefaultProtection
        }
        for feature in features {
            try validateMeasuredPassFeature(feature)
        }
    }

    private func validateMeasuredPassFeature(_ feature: LoLaParityDeferredFeature) throws {
        guard feature.status == .measured, !feature.ownMeasuredReportId.isEmpty else {
            throw LoLaParityDeferredValidationError.passWithoutMeasuredFeatureReport(feature.featureId)
        }
        guard feature.preservesDefaultAudioPlayoutLatency else {
            throw LoLaParityDeferredValidationError.passWithDefaultAudioLatencyRisk(feature.featureId)
        }
        guard !feature.changesNativeUdpPcmDefaults else {
            throw LoLaParityDeferredValidationError.passChangesNativePacketDefaults(feature.featureId)
        }
        guard !feature.uiOwnsRealtimePaths else {
            throw LoLaParityDeferredValidationError.passWithUIRealtimeOwnership(feature.featureId)
        }
    }
}
