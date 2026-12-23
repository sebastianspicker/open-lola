import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Validates LatencyBenchmarkReportPassValidation acceptance rules, keeping failure policy close to its contract rather than the runtime path.
import Foundation

extension LatencyBenchmarkReport {
    public func validate() throws {
        // Keep report validation fail-fast so the first structural error is the reported context.
        // Cross-field pass-verdict checks only run after the base report shape is valid.
        try validateIdentity()
        try validateMediaMode()
        try validateTiming()
        try validateLoss()
        try validateFaults()
        try validateResources()
        try validateThresholds()
        try validateComponents()
        try validateRxBufferImpact()
        try validateLatencyProfileEvidence()
        try validateSessionProfileMetrics()
        try validatePassVerdict()
    }

    func validatePassEvidence() throws {
        guard runMode == .measured else {
            throw LatencyBenchmarkValidationError.passWithoutMeasuredRun
        }
        guard evidenceKind == .physicalReferenceRig else {
            throw LatencyBenchmarkValidationError.passWithoutPhysicalReferenceRig
        }
        guard thresholds.budgetDocument.contains("latency-budget.md") else {
            throw LatencyBenchmarkValidationError.passWithoutLatencyBudgetReference(
                thresholds.budgetDocument
            )
        }
    }

    func validatePassCriticalPath() throws {
        let criticalComponents = components.filter { $0.criticality == .criticalPath }
        guard !criticalComponents.isEmpty else {
            throw LatencyBenchmarkValidationError.passWithoutCriticalPathComponent
        }
        for component in criticalComponents where component.measuredMicroseconds == nil {
            throw LatencyBenchmarkValidationError.passWithoutMeasuredCriticalPathComponent(component.id)
        }
    }

    func validatePassTimingThresholds() throws {
        if timing.oneWayEstimateMicroseconds > thresholds.oneWayTargetMicroseconds {
            throw LatencyBenchmarkValidationError.passExceedsOneWayThreshold(
                value: timing.oneWayEstimateMicroseconds,
                threshold: thresholds.oneWayTargetMicroseconds
            )
        }
        if timing.roundTripMicroseconds > thresholds.roundTripTargetMicroseconds {
            throw LatencyBenchmarkValidationError.passExceedsRoundTripThreshold(
                value: timing.roundTripMicroseconds,
                threshold: thresholds.roundTripTargetMicroseconds
            )
        }
        if timing.jitter.p99Microseconds > thresholds.jitterP99MaxMicroseconds {
            throw LatencyBenchmarkValidationError.passExceedsJitterThreshold(
                value: timing.jitter.p99Microseconds,
                threshold: thresholds.jitterP99MaxMicroseconds
            )
        }
        if loss.lossPercent > thresholds.packetLossMaxPercent {
            throw LatencyBenchmarkValidationError.passExceedsLossThreshold(
                value: loss.lossPercent,
                threshold: thresholds.packetLossMaxPercent
            )
        }
    }

    func validatePassResourceThresholds() throws {
        if resources.cpuP99Percent > thresholds.cpuP99MaxPercent {
            throw LatencyBenchmarkValidationError.passExceedsCpuThreshold(
                value: resources.cpuP99Percent,
                threshold: thresholds.cpuP99MaxPercent
            )
        }
        guard let underruns = faults.underruns else {
            throw LatencyBenchmarkValidationError.passRequiresMeasuredField("faults.underruns")
        }
        if underruns > thresholds.underrunMaxCount {
            throw LatencyBenchmarkValidationError.passExceedsUnderrunThreshold(
                value: underruns,
                threshold: thresholds.underrunMaxCount
            )
        }
        if faults.droppedFrames > thresholds.droppedFrameMaxCount {
            throw LatencyBenchmarkValidationError.passExceedsDroppedFrameThreshold(
                value: faults.droppedFrames,
                threshold: thresholds.droppedFrameMaxCount
            )
        }
        if resources.allocationWarnings.count > thresholds.allocationWarningMaxCount {
            throw LatencyBenchmarkValidationError.passExceedsAllocationWarningThreshold(
                value: resources.allocationWarnings.count,
                threshold: thresholds.allocationWarningMaxCount
            )
        }
        if resources.threadWarnings.count > thresholds.threadWarningMaxCount {
            throw LatencyBenchmarkValidationError.passExceedsThreadWarningThreshold(
                value: resources.threadWarnings.count,
                threshold: thresholds.threadWarningMaxCount
            )
        }
    }

    /// No document allows a counted fault, so every count limit of a PASS report is zero.
    func validatePassCountLimits() throws {
        if let looser = PassContradiction.looserLimit([
            ("thresholds.underrunMaxCount", thresholds.underrunMaxCount, 0),
            ("thresholds.droppedFrameMaxCount", thresholds.droppedFrameMaxCount, 0),
            ("thresholds.allocationWarningMaxCount", thresholds.allocationWarningMaxCount, 0),
            ("thresholds.threadWarningMaxCount", thresholds.threadWarningMaxCount, 0),
            ("thresholds.missedDeadlineMaxCount", thresholds.missedDeadlineMaxCount ?? 0, 0),
            ("thresholds.overrunMaxCount", thresholds.overrunMaxCount ?? 0, 0),
            ("thresholds.latePacketMaxCount", thresholds.latePacketMaxCount ?? 0, 0)
        ]) {
            throw LatencyBenchmarkValidationError.passContradiction(looser)
        }
    }

    func validatePassPacketCounters() throws {
        if let exceeded = PassContradiction.looserLimit([
            ("faults.missedDeadlines", faults.missedDeadlines, thresholds.missedDeadlineMaxCount ?? 0),
            ("faults.overruns", faults.overruns, thresholds.overrunMaxCount ?? 0),
            ("loss.latePackets", loss.latePackets, thresholds.latePacketMaxCount ?? 0)
        ]) {
            throw LatencyBenchmarkValidationError.passContradiction(exceeded)
        }
        if loss.lossPercent == 0, loss.lostPackets > 0 {
            throw LatencyBenchmarkValidationError.passContradiction(PassContradiction(
                field: "loss.lostPackets",
                found: "\(loss.lostPackets)",
                needed: "0 when loss.lossPercent is 0"
            ))
        }
    }

    func validatePassSessionProfile() throws {
        if let sessionProfileMetrics,
           sessionProfileMetrics.fastestPassClaimed,
           !SessionLatencyProfilePolicy.policy(
                for: sessionProfileMetrics.sessionProfile
           ).fastestAudioPassEligible {
            throw LatencyBenchmarkValidationError.passWithFastestIneligibleSessionProfile(
                profile: sessionProfileMetrics.sessionProfile,
                rxBufferProfile: sessionProfileMetrics.rxBufferProfile
            )
        }
    }

    func validatePassRxBuffer() throws {
        if let rxBufferImpact {
            guard rxBufferImpact.profile.fastestAudioPassEligible else {
                throw LatencyBenchmarkValidationError.passWithFastestIneligibleRxBuffer(
                    rxBufferImpact.profile.profile
                )
            }
            let hiddenGrowth = rxBufferImpact.targetFramesOverTime.contains {
                $0 > rxBufferImpact.profile.maximumTargetFrames
            }
            if hiddenGrowth {
                throw LatencyBenchmarkValidationError.passWithHiddenRxBufferGrowth
            }
        }
    }
}

extension LatencyBenchmarkReport {
    func validateIdentity() throws {
        try LatencyBenchmarkValidator.requireNonEmpty(id, "id")
        try LatencyBenchmarkValidator.requireNonEmpty(title, "title")
        try LatencyBenchmarkValidator.requireNonEmpty(capturedAt, "capturedAt")
        try LatencyBenchmarkValidator.requireNonEmpty(hardware.referenceMac, "hardware.referenceMac")
        try LatencyBenchmarkValidator.requireNonEmpty(hardware.audioInterface, "hardware.audioInterface")
        try LatencyBenchmarkValidator.requireNonEmpty(hardware.osVersion, "hardware.osVersion")
        try LatencyBenchmarkValidator.requireNonEmpty(hardware.driverVersion, "hardware.driverVersion")
        try LatencyBenchmarkValidator.requireNonEmpty(route.label, "route.label")
        try LatencyBenchmarkValidator.requireNonEmpty(route.topology, "route.topology")
        try LatencyBenchmarkValidator.requireNonEmpty(notes, "notes")
    }

    func validateMediaMode() throws {
        guard mediaMode.audio != nil || mediaMode.video != nil || mediaMode.lighting != nil else {
            throw LatencyBenchmarkValidationError.emptyField("mediaMode")
        }
        if let audio = mediaMode.audio {
            try LatencyBenchmarkValidator.requirePositive(audio.sampleRateHertz, "mediaMode.audio.sampleRateHertz")
            try LatencyBenchmarkValidator.requirePositive(audio.framesPerBuffer, "mediaMode.audio.framesPerBuffer")
            try LatencyBenchmarkValidator.requirePositive(audio.channelCount, "mediaMode.audio.channelCount")
            try LatencyBenchmarkValidator.requireNonEmpty(audio.sampleFormat, "mediaMode.audio.sampleFormat")
        }
        if let video = mediaMode.video {
            try LatencyBenchmarkValidator.requirePositive(video.width, "mediaMode.video.width")
            try LatencyBenchmarkValidator.requirePositive(video.height, "mediaMode.video.height")
            try LatencyBenchmarkValidator.requirePositive(video.nominalFrameRate, "mediaMode.video.nominalFrameRate")
            try LatencyBenchmarkValidator.requireNonEmpty(video.pixelFormat, "mediaMode.video.pixelFormat")
            try LatencyBenchmarkValidator.requireNonEmpty(video.transport, "mediaMode.video.transport")
        }
        if let lighting = mediaMode.lighting {
            try LatencyBenchmarkValidator.requireNonEmpty(lighting.protocolName, "mediaMode.lighting.protocolName")
            try LatencyBenchmarkValidator.requireNonEmpty(
                lighting.fixtureOrBridge,
                "mediaMode.lighting.fixtureOrBridge"
            )
            try LatencyBenchmarkValidator.requirePositive(lighting.cueRateHertz, "mediaMode.lighting.cueRateHertz")
        }
    }

    func validateTiming() throws {
        try LatencyBenchmarkValidator.requireNonNegative(
            timing.oneWayEstimateMicroseconds,
            "timing.oneWayEstimateMicroseconds"
        )
        try LatencyBenchmarkValidator.requireNonNegative(timing.roundTripMicroseconds, "timing.roundTripMicroseconds")
        // Jitter percentiles must be finite so ordering and pass-threshold comparisons are meaningful.
        try LatencyBenchmarkValidator.requireNonNegative(timing.jitter.p50Microseconds, "timing.jitter.p50Microseconds")
        try LatencyBenchmarkValidator.requireNonNegative(timing.jitter.p95Microseconds, "timing.jitter.p95Microseconds")
        try LatencyBenchmarkValidator.requireNonNegative(timing.jitter.p99Microseconds, "timing.jitter.p99Microseconds")
        try LatencyBenchmarkValidator.requireNonNegative(timing.jitter.maxMicroseconds, "timing.jitter.maxMicroseconds")

        guard timing.oneWayEstimateMicroseconds <= timing.roundTripMicroseconds else {
            throw LatencyBenchmarkValidationError.oneWayExceedsRoundTrip(
                oneWayMicroseconds: timing.oneWayEstimateMicroseconds,
                roundTripMicroseconds: timing.roundTripMicroseconds
            )
        }
        guard timingPercentilesAreOrdered(
            p50: timing.jitter.p50Microseconds,
            p95: timing.jitter.p95Microseconds,
            p99: timing.jitter.p99Microseconds,
            max: timing.jitter.maxMicroseconds
        ) else {
            throw LatencyBenchmarkValidationError.unorderedJitter
        }
    }

    func validateLoss() throws {
        try LatencyBenchmarkValidator.requireNonNegative(loss.lostPackets, "loss.lostPackets")
        try LatencyBenchmarkValidator.requireNonNegative(loss.latePackets, "loss.latePackets")
        try LatencyBenchmarkValidator.requirePercent(loss.lossPercent, "loss.lossPercent")
    }

    func validateFaults() throws {
        try LatencyBenchmarkValidator.requireNonNegative(faults.underruns ?? 0, "faults.underruns")
        try LatencyBenchmarkValidator.requireNonNegative(faults.overruns, "faults.overruns")
        try LatencyBenchmarkValidator.requireNonNegative(faults.missedDeadlines, "faults.missedDeadlines")
        try LatencyBenchmarkValidator.requireNonNegative(faults.droppedFrames, "faults.droppedFrames")
    }

    func validateResources() throws {
        try LatencyBenchmarkValidator.requirePercent(resources.cpuP50Percent, "resources.cpuP50Percent")
        try LatencyBenchmarkValidator.requirePercent(resources.cpuP95Percent, "resources.cpuP95Percent")
        try LatencyBenchmarkValidator.requirePercent(resources.cpuP99Percent, "resources.cpuP99Percent")
        try LatencyBenchmarkValidator.requirePercent(resources.cpuMaxPercent, "resources.cpuMaxPercent")
        try LatencyBenchmarkValidator.requireNonNegative(
            resources.residentMemoryMegabytes,
            "resources.residentMemoryMegabytes"
        )
        guard timingPercentilesAreOrdered(
            p50: resources.cpuP50Percent,
            p95: resources.cpuP95Percent,
            p99: resources.cpuP99Percent,
            max: resources.cpuMaxPercent
        ) else {
            throw LatencyBenchmarkValidationError.unorderedCpuMetrics
        }
        try validateWarnings(resources.allocationWarnings, "resources.allocationWarnings")
        try validateWarnings(resources.threadWarnings, "resources.threadWarnings")
    }

    func validateWarnings(_ warnings: [LatencyBenchmarkWarning], _ field: String) throws {
        for (index, warning) in warnings.enumerated() {
            try LatencyBenchmarkValidator.requireNonEmpty(warning.field, "\(field)[\(index)].field")
            try LatencyBenchmarkValidator.requireNonEmpty(warning.message, "\(field)[\(index)].message")
        }
    }

    func validateThresholds() throws {
        try LatencyBenchmarkValidator.requireNonEmpty(thresholds.budgetDocument, "thresholds.budgetDocument")
        try LatencyBenchmarkValidator.requirePositive(
            thresholds.oneWayTargetMicroseconds,
            "thresholds.oneWayTargetMicroseconds"
        )
        try LatencyBenchmarkValidator.requirePositive(
            thresholds.roundTripTargetMicroseconds,
            "thresholds.roundTripTargetMicroseconds"
        )
        try LatencyBenchmarkValidator.requireNonNegative(
            thresholds.jitterP99MaxMicroseconds,
            "thresholds.jitterP99MaxMicroseconds"
        )
        try LatencyBenchmarkValidator.requirePercent(thresholds.packetLossMaxPercent, "thresholds.packetLossMaxPercent")
        try LatencyBenchmarkValidator.requirePercent(thresholds.cpuP99MaxPercent, "thresholds.cpuP99MaxPercent")
        try LatencyBenchmarkValidator.requireNonNegative(thresholds.underrunMaxCount, "thresholds.underrunMaxCount")
        try LatencyBenchmarkValidator.requireNonNegative(
            thresholds.droppedFrameMaxCount,
            "thresholds.droppedFrameMaxCount"
        )
        try LatencyBenchmarkValidator.requireNonNegative(
            thresholds.allocationWarningMaxCount,
            "thresholds.allocationWarningMaxCount"
        )
        try LatencyBenchmarkValidator.requireNonNegative(
            thresholds.threadWarningMaxCount,
            "thresholds.threadWarningMaxCount"
        )
        try LatencyBenchmarkValidator.requireNonNegative(
            thresholds.missedDeadlineMaxCount ?? 0,
            "thresholds.missedDeadlineMaxCount"
        )
        try LatencyBenchmarkValidator.requireNonNegative(thresholds.overrunMaxCount ?? 0, "thresholds.overrunMaxCount")
        try LatencyBenchmarkValidator.requireNonNegative(
            thresholds.latePacketMaxCount ?? 0,
            "thresholds.latePacketMaxCount"
        )
    }

    func validateComponents() throws {
        guard !components.isEmpty else {
            throw LatencyBenchmarkValidationError.emptyList("components")
        }
        for (index, component) in components.enumerated() {
            try LatencyBenchmarkValidator.requireNonEmpty(component.id, "components[\(index)].id")
            try LatencyBenchmarkValidator.requireNonEmpty(component.label, "components[\(index)].label")
            try LatencyBenchmarkValidator.requireNonEmpty(component.source, "components[\(index)].source")
            if let budgetTargetMicroseconds = component.budgetTargetMicroseconds {
                try LatencyBenchmarkValidator.requireNonNegative(
                    budgetTargetMicroseconds,
                    "components[\(index)].budgetTargetMicroseconds"
                )
            }
            if let measuredMicroseconds = component.measuredMicroseconds {
                try LatencyBenchmarkValidator.requireNonNegative(
                    measuredMicroseconds,
                    "components[\(index)].measuredMicroseconds"
                )
            }
        }
    }

    func validateRxBufferImpact() throws {
        try rxBufferImpact?.validate()
    }

    func validateLatencyProfileEvidence() throws {
        guard let audioMode = mediaMode.audio,
              let profile = latencyProfile(for: audioMode),
              profile != .safeLowLatency else {
            return
        }
        guard let latencyProfileEvidence else {
            if verdict == .pass {
                throw LatencyBenchmarkValidationError.passWithoutLowBufferProfileEvidence(profile)
            }
            return
        }
        try latencyProfileEvidence.validate(for: audioMode, verdict: verdict)
    }

    func validateSessionProfileMetrics() throws {
        try sessionProfileMetrics?.validate()
    }

    func validatePassVerdict() throws {
        guard verdict == .pass else {
            return
        }
        try validatePassEvidence()
        try validatePassCountLimits()
        try validatePassCriticalPath()
        try validatePassTimingThresholds()
        try validatePassResourceThresholds()
        try validatePassPacketCounters()
        try validatePassSessionProfile()
        try validatePassRxBuffer()
    }
}
