import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Validates FasterThanLoLaClosureValidation acceptance rules, keeping failure policy close to its contract rather than the runtime path.
import Foundation

extension FasterThanLoLaClosureReport {
    public func validate() throws {
        try validateIdentity()
        try validateEvidence()
        try validateComparison()
        try VerdictValidationPolicy.validatePass(verdict) {
            try validatePassVerdict()
        }
    }

    private func validateIdentity() throws {
        try FasterThanLoLaClosureValidator.requireNonEmpty(id, "id")
        try FasterThanLoLaClosureValidator.requireNonEmpty(title, "title")
        try FasterThanLoLaClosureValidator.requireNonEmpty(capturedAt, "capturedAt")
        try FasterThanLoLaClosureValidator.requireNonEmpty(parityLedgerId, "parityLedgerId")
        try FasterThanLoLaClosureValidator.requireNonEmpty(notes, "notes")
    }

    private func validateEvidence() throws {
        guard !evidence.isEmpty else {
            throw FasterThanLoLaClosureValidationError.emptyList("evidence")
        }

        var seenLanes: Set<FasterThanLoLaEvidenceLane> = []
        for item in evidence {
            guard seenLanes.insert(item.lane).inserted else {
                throw FasterThanLoLaClosureValidationError.duplicateEvidenceLane(item.lane)
            }
            try FasterThanLoLaClosureValidator.requireNonEmpty(item.reportId, "evidence.reportId")
            try FasterThanLoLaClosureValidator.requireNonEmpty(item.notes, "evidence.notes")
        }
    }

    private func validateComparison() throws {
        try FasterThanLoLaClosureValidator.requireNonEmpty(
            comparison.lolaBaselineReportId,
            "comparison.lolaBaselineReportId"
        )
        try FasterThanLoLaClosureValidator.requireNonEmpty(comparison.openLolaReportId, "comparison.openLolaReportId")
        try FasterThanLoLaClosureValidator.requireNonEmpty(comparison.lolaVersion, "comparison.lolaVersion")
        try FasterThanLoLaClosureValidator.requireNonEmpty(comparison.lolaSettings, "comparison.lolaSettings")
        try FasterThanLoLaClosureValidator.requireNonEmpty(comparison.routeLabel, "comparison.routeLabel")
        try FasterThanLoLaClosureValidator.requirePositive(
            comparison.packetMode.sampleRateHertz,
            "comparison.packetMode.sampleRateHertz"
        )
        try FasterThanLoLaClosureValidator.requirePositive(
            comparison.packetMode.framesPerPacket,
            "comparison.packetMode.framesPerPacket"
        )
        try FasterThanLoLaClosureValidator.requirePositive(
            comparison.packetMode.channelCount,
            "comparison.packetMode.channelCount"
        )
        try FasterThanLoLaClosureValidator.requireNonNegative(
            comparison.fixedPlayoutTargetFrames,
            "comparison.fixedPlayoutTargetFrames"
        )
        try FasterThanLoLaClosureValidator.requireNonNegative(comparison.durationSeconds, "comparison.durationSeconds")
        try validateComparedValues()
    }

    /// Only a comparison that did not happen may leave its figures out.
    private func validateComparedValues() throws {
        let required = comparison.result != .unavailable
        for (latency, label) in [
            (comparison.openLolaLatency, "comparison.openLolaLatency"),
            (comparison.lolaLatency, "comparison.lolaLatency")
        ] {
            if let latency = try comparedValue(latency, label, required: required) {
                try validateLatency(latency, label: label)
            }
        }
        for (count, label) in [
            (comparison.lostPackets, "comparison.lostPackets"),
            (comparison.latePackets, "comparison.latePackets"),
            (comparison.underruns, "comparison.underruns")
        ] {
            if let count = try comparedValue(count, label, required: required) {
                try FasterThanLoLaClosureValidator.requireNonNegative(count, label)
            }
        }
        if let drift = try comparedValue(
            comparison.maxAbsoluteDriftPpm, "comparison.maxAbsoluteDriftPpm", required: required
        ) {
            try FasterThanLoLaClosureValidator.requireNonNegative(drift, "comparison.maxAbsoluteDriftPpm")
        }
        _ = try comparedValue(comparison.artifactsDetected, "comparison.artifactsDetected", required: required)
    }

    private func comparedValue<Value>(_ value: Value?, _ field: String, required: Bool) throws -> Value? {
        if value == nil, required {
            throw FasterThanLoLaClosureValidationError.missingComparisonValue(field)
        }
        return value
    }

    private func validateLatency(_ latency: LolaBaselineLatencyMetrics, label: String) throws {
        try FasterThanLoLaClosureValidator.requirePositive(latency.p50Milliseconds, "\(label).p50Milliseconds")
        try FasterThanLoLaClosureValidator.requirePositive(latency.p95Milliseconds, "\(label).p95Milliseconds")
        try FasterThanLoLaClosureValidator.requirePositive(latency.p99Milliseconds, "\(label).p99Milliseconds")
        try FasterThanLoLaClosureValidator.requirePositive(latency.maxMilliseconds, "\(label).maxMilliseconds")
        guard latency.p50Milliseconds <= latency.p95Milliseconds,
              latency.p95Milliseconds <= latency.p99Milliseconds,
              latency.p99Milliseconds <= latency.maxMilliseconds else {
            throw FasterThanLoLaClosureValidationError.unorderedLatencyMetrics(label)
        }
    }

    private func validatePassVerdict() throws {
        guard runMode == .measured else {
            throw FasterThanLoLaClosureValidationError.passWithoutMeasuredRun
        }
        try validatePassEvidence()
        try validatePassComparison()
        try validatePassDurationAndTransportHealth()
        try validatePassParityDeferral()
    }

    private func validatePassEvidence() throws {
        for lane in claimScope.requiredEvidenceLanes {
            guard let item = evidence.first(where: { $0.lane == lane }) else {
                throw FasterThanLoLaClosureValidationError.passWithoutRequiredEvidence(lane)
            }
            try validatePassEvidenceItem(item)
        }
    }

    private func validatePassEvidenceItem(_ item: FasterThanLoLaEvidenceReference) throws {
        guard item.measured else {
            throw FasterThanLoLaClosureValidationError.passWithoutMeasuredEvidence(item.lane)
        }
        guard item.verdict == .pass else {
            throw FasterThanLoLaClosureValidationError.passWithoutPassEvidence(item.lane, item.verdict)
        }
        guard item.physicalOrCleanMacEvidence else {
            throw FasterThanLoLaClosureValidationError.passWithoutPhysicalOrCleanMacEvidence(item.lane)
        }
        guard item.packetCaptureOrArtifactEvidence else {
            throw FasterThanLoLaClosureValidationError.passWithoutPacketCaptureOrArtifactEvidence(item.lane)
        }
        try requirePassValue(item.reportId, "evidence[\(item.lane.rawValue)].reportId")
    }

    private func requirePassValue(_ value: String, _ field: String) throws {
        // "not-measured" is what the closure runner writes where it has no value.
        if PlaceholderDetection.matchesPhysicalEvidencePlaceholder(value)
            || PlaceholderDetection.matches(value, containing: ["not-measured", "not measured"]) {
            throw FasterThanLoLaClosureValidationError.passContradiction(PassContradiction(
                field: field,
                found: value,
                needed: "a real value, not a placeholder"
            ))
        }
    }

    private func validatePassComparison() throws {
        for (value, field) in [
            (comparison.lolaBaselineReportId, "comparison.lolaBaselineReportId"),
            (comparison.openLolaReportId, "comparison.openLolaReportId"),
            (comparison.lolaVersion, "comparison.lolaVersion"),
            (comparison.lolaSettings, "comparison.lolaSettings"),
            (comparison.routeLabel, "comparison.routeLabel")
        ] {
            try requirePassValue(value, field)
        }
        guard comparison.lolaBaselineMeasured else {
            throw FasterThanLoLaClosureValidationError.passWithoutMeasuredLolaBaseline
        }
        guard comparison.measuredOnSameHardwareAndRoute else {
            throw FasterThanLoLaClosureValidationError.passWithoutSameHardwareAndRoute
        }
        guard comparison.result == .openLolaFaster else {
            throw FasterThanLoLaClosureValidationError.passWithoutOpenLolaFaster(comparison.result)
        }
        try validateLatencyWin()
    }

    private func validatePassDurationAndTransportHealth() throws {
        try VerdictValidationPolicy.passRequires(
            comparison.durationSeconds >= VerdictValidationPolicy.fasterThanLoLaMinimumPassDurationSeconds,
            FasterThanLoLaClosureValidationError.passWithRunShorterThanSixtyMinutes
        )
        guard comparison.fixedPlayoutTargetFrames > 0 else {
            throw FasterThanLoLaClosureValidationError.passWithoutFixedPlayoutTarget
        }
        guard comparison.lostPackets == 0,
              comparison.latePackets == 0,
              comparison.underruns == 0,
              comparison.artifactsDetected == false else {
            throw FasterThanLoLaClosureValidationError.passWithLossLateUnderrunOrArtifacts
        }
        if let excess = PassContradiction.looserLimit([(
            "comparison.maxAbsoluteDriftPpm",
            comparison.maxAbsoluteDriftPpm ?? 0,
            VerdictValidationPolicy.fasterThanLoLaMaximumPassDriftPpm
        )]) {
            throw FasterThanLoLaClosureValidationError.passContradiction(excess)
        }
    }

    private func validatePassParityDeferral() throws {
        guard !parityLedgerId.isEmpty else {
            throw FasterThanLoLaClosureValidationError.passWithoutParityLedger
        }
        guard parityFeaturesDeferred, windowsWireCompatibilityDeferred else {
            throw FasterThanLoLaClosureValidationError.passWithoutParityDeferral
        }
        guard !fastestPathBlockedByParity else {
            throw FasterThanLoLaClosureValidationError.passBlocksFastestPathByParity
        }
    }

    private func validateLatencyWin() throws {
        guard let openLolaLatency = comparison.openLolaLatency, let lolaLatency = comparison.lolaLatency else {
            throw FasterThanLoLaClosureValidationError.missingComparisonValue("comparison latency")
        }
        let pairs: [LatencyComparisonPair] = [
            LatencyComparisonPair(
                field: "p50Milliseconds",
                openLolaValue: openLolaLatency.p50Milliseconds,
                lolaValue: lolaLatency.p50Milliseconds
            ),
            LatencyComparisonPair(
                field: "p95Milliseconds",
                openLolaValue: openLolaLatency.p95Milliseconds,
                lolaValue: lolaLatency.p95Milliseconds
            ),
            LatencyComparisonPair(
                field: "p99Milliseconds",
                openLolaValue: openLolaLatency.p99Milliseconds,
                lolaValue: lolaLatency.p99Milliseconds
            ),
            LatencyComparisonPair(
                field: "maxMilliseconds",
                openLolaValue: openLolaLatency.maxMilliseconds,
                lolaValue: lolaLatency.maxMilliseconds
            )
        ]

        for pair in pairs where pair.openLolaValue >= pair.lolaValue {
            throw FasterThanLoLaClosureValidationError.passWithoutLatencyWin(pair.field)
        }
    }
}

private struct LatencyComparisonPair {
    var field: String
    var openLolaValue: Double
    var lolaValue: Double
}
