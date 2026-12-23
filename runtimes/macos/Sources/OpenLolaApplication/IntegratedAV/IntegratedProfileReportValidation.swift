import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Validates IntegratedProfileReportValidation acceptance rules, keeping failure policy close to its contract rather than the runtime path.
import Foundation

extension IntegratedProfileReport {
    public func validate() throws {
        try validateIdentity()
        try validateProfileOptions()
        try validateSubordinateEvidence()
        try validateDegradationOrder()
        try validateBenchmarkMatrix()
        try validatePassVerdict()
        try validateAggregateVerdict()
    }

    private func validateIdentity() throws {
        try requireIntegratedProfileNonEmpty(id, "id")
        try requireIntegratedProfileNonEmpty(title, "title")
        try requireIntegratedProfileNonEmpty(capturedAt, "capturedAt")
        try requireIntegratedProfileNonEmpty(notes, "notes")
    }

    private func validateProfileOptions() throws {
        guard defaultProfile == .fastestAudio else {
            throw IntegratedProfileValidationError.defaultProfileMustBeFastestAudio(defaultProfile)
        }
        try requireIntegratedProfileList(profileOptions, "profileOptions")
        let seen = try validateProfileOptionSet()
        try validateProfileDefaultSelection()
        try validateRequiredProfileOptions(seen)
        try validateRequiredIntegratedProfileFeatures()
    }

    private func validateProfileOptionSet() throws -> Set<IntegratedProfileLabel> {
        var seen: Set<IntegratedProfileLabel> = []
        for option in profileOptions {
            guard seen.insert(option.label).inserted else {
                throw IntegratedProfileValidationError.duplicateProfileOption(option.label)
            }
            try validateProfileOption(option)
        }
        return seen
    }

    private func validateProfileOption(_ option: IntegratedProfileOption) throws {
        try requireIntegratedProfileNonEmpty(option.sourceReportId, "profileOptions.sourceReportId")
        try requireIntegratedProfileNonEmpty(option.costReportId, "profileOptions.costReportId")
        try requireIntegratedProfileNonEmpty(option.notes, "profileOptions.notes")
        try requireIntegratedProfileNonNegative(
            option.latencyCostMicroseconds ?? 0,
            "profileOptions.latencyCostMicroseconds"
        )

        if option.label == .fastestAudio {
            try validateDefaultProfileOption(option)
        } else if option.features.isEmpty {
            throw IntegratedProfileValidationError.optionalProfileMissingFeatures(option.label)
        }
    }

    private func validateDefaultProfileOption(_ option: IntegratedProfileOption) throws {
        if !option.features.isEmpty {
            throw IntegratedProfileValidationError.defaultProfileHasFeatures
        }
        guard let latencyCost = option.latencyCostMicroseconds else {
            throw IntegratedProfileValidationError.emptyField("profileOptions.latencyCostMicroseconds")
        }
        if latencyCost != 0 {
            throw IntegratedProfileValidationError.defaultProfileHasLatencyCost(latencyCost)
        }
    }

    private func validateProfileDefaultSelection() throws {
        if let promoted = profileOptions.first(where: { $0.defaultProfile && $0.label != .fastestAudio }) {
            throw IntegratedProfileValidationError.optionalProfilePromotedToDefault(promoted.label)
        }
        guard profileOptions.first(where: { $0.label == .fastestAudio })?.defaultProfile == true else {
            throw IntegratedProfileValidationError.fastestAudioProfileMustBeDefault
        }
    }

    private func validateRequiredProfileOptions(_ seen: Set<IntegratedProfileLabel>) throws {
        for label in requiredIntegratedProfileOptions
            where !seen.contains(label) {
            throw IntegratedProfileValidationError.missingProfileOption(label)
        }
    }

    private func validateRequiredIntegratedProfileFeatures() throws {
        for feature in [IntegratedProfileFeature.video, .lightingControl]
            where !profileOptions.contains(where: { $0.features.contains(feature) }) {
            throw IntegratedProfileValidationError.missingOptionalFeature(feature)
        }
    }

    private func validateSubordinateEvidence() throws {
        try requireIntegratedProfileList(subordinateEvidence, "subordinateEvidence")
        var seen: Set<IntegratedProfileSubordinateLane> = []
        for evidence in subordinateEvidence {
            guard seen.insert(evidence.lane).inserted else {
                throw IntegratedProfileValidationError.duplicateSubordinateLane(evidence.lane)
            }
            try requireIntegratedProfileNonEmpty(evidence.reportId, "subordinateEvidence.reportId")
            try requireIntegratedProfileNonEmpty(evidence.notes, "subordinateEvidence.notes")
        }
    }

    private func validateDegradationOrder() throws {
        try requireIntegratedProfileList(degradationOrder, "degradationOrder")
        var seenSteps = Set<IntegratedProfileDegradationStep>()
        for step in degradationOrder {
            guard seenSteps.insert(step).inserted else {
                throw IntegratedProfileValidationError.duplicateDegradationStep(step)
            }
        }
        guard degradationOrder.last == .increaseAudioLatency else {
            throw IntegratedProfileValidationError.audioLatencyDegradationMustBeLast
        }

        try validateVideoDegradationOrder()
        try validateLightingDegradationOrder()
    }

    private func validateVideoDegradationOrder() throws {
        guard profileOptions.contains(where: { $0.features.contains(.video) }) else {
            return
        }
        guard degradationOrder.count >= 2,
              degradationOrder[0] == .reduceVideoQuality,
              degradationOrder[1] == .reduceVideoFrameRate else {
            throw IntegratedProfileValidationError.videoDegradationMustLead
        }
        guard let disableVideoIndex = degradationOrder.firstIndex(of: .disableVideo),
              let audioIndex = degradationOrder.firstIndex(of: .increaseAudioLatency),
              disableVideoIndex < audioIndex else {
            throw IntegratedProfileValidationError.videoDisableMustPrecedeAudioLatency
        }
    }

    private func validateLightingDegradationOrder() throws {
        guard profileOptions.contains(where: { $0.features.contains(.lightingControl) }) else {
            return
        }
        guard let lightingIndex = degradationOrder.firstIndex(of: .disableLighting),
              let audioIndex = degradationOrder.firstIndex(of: .increaseAudioLatency),
              lightingIndex < audioIndex else {
            throw IntegratedProfileValidationError.lightingDegradationMustPrecedeAudioLatency
        }
    }

    private func validateBenchmarkMatrix() throws {
        try requireIntegratedProfileList(benchmarkMatrix, "benchmarkMatrix")
        var seen: Set<IntegratedProfileBenchmarkScenario> = []
        for row in benchmarkMatrix {
            guard seen.insert(row.scenario).inserted else {
                throw IntegratedProfileValidationError.duplicateBenchmarkScenario(row.scenario)
            }
            try requireIntegratedProfileNonEmpty(row.reportId, "benchmarkMatrix.reportId")
            try requireIntegratedProfileNonEmpty(row.notes, "benchmarkMatrix.notes")
            try validateMetrics(row.metrics)
        }
        for scenario in requiredIntegratedProfileBenchmarkScenarios
            where !seen.contains(scenario) {
            if verdict == .pass {
                throw IntegratedProfileValidationError.passWithoutBenchmarkScenario(scenario)
            }
            throw IntegratedProfileValidationError.missingBenchmarkScenario(scenario)
        }
    }

    private func validateMetrics(
        _ metrics: IntegratedProfileBenchmarkMetrics
    ) throws {
        try requireIntegratedProfileNonNegative(
            metrics.droppedVideoFrames,
            "benchmarkMatrix.metrics.droppedVideoFrames"
        )
        // Unmeasured (nil) metrics are skipped here; the PASS gate rejects them separately.
        let doubles: [(String, Double?)] = [
            ("audioLatencyP99Microseconds", metrics.audioLatencyP99Microseconds),
            ("audioJitterP99Microseconds", metrics.audioJitterP99Microseconds),
            ("cueTimingP99Microseconds", metrics.cueTimingP99Microseconds),
            ("residentMemoryMegabytes", metrics.residentMemoryMegabytes),
            ("measurementDurationSeconds", metrics.measurementDurationSeconds)
        ]
        for case let (name, value?) in doubles {
            try requireIntegratedProfileNonNegative(value, "benchmarkMatrix.metrics.\(name)")
        }
        let counts: [(String, Int?)] = [
            ("lostPackets", metrics.lostPackets),
            ("latePackets", metrics.latePackets),
            ("underruns", metrics.underruns),
            ("callbackDeadlineWarnings", metrics.callbackDeadlineWarnings),
            ("allocationWarnings", metrics.allocationWarnings),
            ("threadSchedulingWarnings", metrics.threadSchedulingWarnings)
        ]
        for case let (name, value?) in counts {
            try requireIntegratedProfileNonNegative(value, "benchmarkMatrix.metrics.\(name)")
        }
        if let cpuP99Percent = metrics.cpuP99Percent {
            try requireIntegratedProfilePercent(cpuP99Percent, "benchmarkMatrix.metrics.cpuP99Percent")
        }
    }

    private func validateAggregateVerdict() throws {
        let aggregate = aggregateSubordinateVerdict
        if verdict == .pass && aggregate != .pass {
            throw IntegratedProfileValidationError.aggregateVerdictMismatch(
                report: verdict,
                aggregate: aggregate
            )
        }
        if aggregate == .fail && verdict != .fail {
            throw IntegratedProfileValidationError.aggregateVerdictMismatch(
                report: verdict,
                aggregate: aggregate
            )
        }
    }

    private func validatePassVerdict() throws {
        guard verdict == .pass else {
            return
        }
        guard runMode == .measured else {
            throw IntegratedProfileValidationError.passWithoutMeasuredRun
        }
        try validatePassProfileOptions()
        try validatePassSubordinateEvidence()
        try validatePassBenchmarkMatrix()
        try validatePassProfileLatencyCosts()
    }

    private func validatePassProfileOptions() throws {
        for option in profileOptions {
            try requireIntegratedProfilePassText(
                option.sourceReportId,
                field: "profileOptions.sourceReportId"
            )
            try requireIntegratedProfilePassText(
                option.costReportId,
                field: "profileOptions.costReportId"
            )
            guard option.verdict == .pass else {
                throw IntegratedProfileValidationError.passWithoutPassProfileOption(
                    option.label,
                    option.verdict
                )
            }
        }
    }

    private func validatePassSubordinateEvidence() throws {
        for lane in requiredIntegratedProfileSubordinateLanes {
            guard let evidence = subordinateEvidence.first(where: { $0.lane == lane }) else {
                throw IntegratedProfileValidationError.passWithoutPassSubordinateEvidence(lane, .partial)
            }
            try requireIntegratedProfilePassText(evidence.reportId, field: "subordinateEvidence.reportId")
            guard evidence.verdict == .pass else {
                throw IntegratedProfileValidationError.passWithoutPassSubordinateEvidence(
                    lane,
                    evidence.verdict
                )
            }
            guard evidence.measured else {
                throw IntegratedProfileValidationError.passWithoutMeasuredSubordinateEvidence(lane)
            }
            guard evidence.physicalPassEvidence else {
                throw IntegratedProfileValidationError.passWithoutPhysicalSubordinateEvidence(lane)
            }
        }
    }

    private func validatePassBenchmarkMatrix() throws {
        for scenario in requiredIntegratedProfileBenchmarkScenarios {
            guard let row = benchmarkMatrix.first(where: { $0.scenario == scenario }) else {
                throw IntegratedProfileValidationError.passWithoutBenchmarkScenario(scenario)
            }
            try requireIntegratedProfilePassText(row.reportId, field: "benchmarkMatrix.reportId")
            guard row.verdict == .pass else {
                throw IntegratedProfileValidationError.passWithoutPassBenchmarkScenario(scenario, row.verdict)
            }
            guard row.measured else {
                throw IntegratedProfileValidationError.passWithoutMeasuredBenchmarkScenario(scenario)
            }
            guard row.physicalEvidence else {
                throw IntegratedProfileValidationError.passWithoutPhysicalBenchmarkScenario(scenario)
            }
            if row.metrics.durationMismatch {
                throw IntegratedProfileValidationError.benchmarkDurationMismatch(scenario)
            }
            if let field = row.metrics.unmeasuredFields.first {
                throw IntegratedProfileValidationError.passRequiresMeasuredField(
                    "benchmarkMatrix[\(scenario.rawValue)].metrics.\(field)"
                )
            }
        }
    }

    private func validatePassProfileLatencyCosts() throws {
        let audioOnly = try benchmarkRow(for: .audioOnly)
        for (profile, scenario) in integratedProfileCostScenarios {
            let option = try profileOption(for: profile)
            let row = try benchmarkRow(for: scenario)
            let observed = try passLatency(of: row) - passLatency(of: audioOnly)
            if observed < 0 {
                throw IntegratedProfileValidationError.passProfileLatencyBelowAudioOnly(
                    profile: profile,
                    observedMicroseconds: observed
                )
            }
            guard let reported = option.latencyCostMicroseconds else {
                throw IntegratedProfileValidationError.passRequiresMeasuredField(
                    "profileOptions[\(profile.rawValue)].latencyCostMicroseconds"
                )
            }
            if reported < observed {
                throw IntegratedProfileValidationError.passUnderreportsProfileLatencyCost(
                    profile: profile,
                    reportedMicroseconds: reported,
                    observedMicroseconds: observed
                )
            }
        }
    }

    private func passLatency(of row: IntegratedProfileBenchmarkRow) throws -> Double {
        guard let latency = row.metrics.audioLatencyP99Microseconds else {
            throw IntegratedProfileValidationError.passRequiresMeasuredField(
                "benchmarkMatrix[\(row.scenario.rawValue)].metrics.audioLatencyP99Microseconds"
            )
        }
        return latency
    }

    private func profileOption(for label: IntegratedProfileLabel) throws -> IntegratedProfileOption {
        guard let option = profileOptions.first(where: { $0.label == label }) else {
            throw IntegratedProfileValidationError.missingProfileOption(label)
        }
        return option
    }

    private func benchmarkRow(
        for scenario: IntegratedProfileBenchmarkScenario
    ) throws -> IntegratedProfileBenchmarkRow {
        guard let row = benchmarkMatrix.first(where: { $0.scenario == scenario }) else {
            throw IntegratedProfileValidationError.missingBenchmarkScenario(scenario)
        }
        return row
    }
}

extension IntegratedProfileBenchmarkMetrics {
    /// Names the metrics no subordinate report measured; a PASS row requires this list to be empty.
    var unmeasuredFields: [String] {
        let measured: [(String, Bool)] = [
            ("audioLatencyP99Microseconds", audioLatencyP99Microseconds != nil),
            ("audioJitterP99Microseconds", audioJitterP99Microseconds != nil),
            ("lostPackets", lostPackets != nil),
            ("latePackets", latePackets != nil),
            ("underruns", underruns != nil),
            ("cueTimingP99Microseconds", cueTimingP99Microseconds != nil),
            ("cpuP99Percent", cpuP99Percent != nil),
            ("residentMemoryMegabytes", residentMemoryMegabytes != nil),
            ("callbackDeadlineWarnings", callbackDeadlineWarnings != nil),
            ("allocationWarnings", allocationWarnings != nil),
            ("threadSchedulingWarnings", threadSchedulingWarnings != nil)
        ]
        return measured.filter { !$0.1 }.map(\.0)
    }
}
