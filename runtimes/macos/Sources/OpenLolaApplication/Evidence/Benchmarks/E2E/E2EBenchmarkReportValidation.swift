import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Validates E2EBenchmarkReportValidation acceptance rules, keeping failure policy close to its contract rather than the runtime path.
import Foundation

public extension E2EBenchmarkReport {
    func validate() throws {
        try validateE2EIdentity()
        try validateE2EHardware()
        try validateE2EComponents()
        try validateE2EProfiles()
        try validateE2EImpairments()
        try validateE2ERecovery()
        try validateE2EThresholds()
        try validateE2EPassVerdict()
    }
}

private extension E2EBenchmarkReport {
    func validateE2EIdentity() throws {
        try E2EBenchmarkValidator.requireNonEmpty(id, "id")
        try E2EBenchmarkValidator.requireNonEmpty(title, "title")
        try E2EBenchmarkValidator.requireNonEmpty(capturedAt, "capturedAt")
        try E2EBenchmarkValidator.requirePositive(durationSeconds, "durationSeconds")
        try E2EBenchmarkValidator.requireNonEmpty(notes, "notes")
    }

    func validateE2EHardware() throws {
        for field in e2eHardwareFields() {
            try E2EBenchmarkValidator.requireNonEmpty(field.value, field.name)
        }
    }

    func validateE2EComponents() throws {
        try E2EBenchmarkValidator.requireNonEmpty(
            componentReports.audioBenchmarkReportId,
            "componentReports.audioBenchmarkReportId"
        )
        try E2EBenchmarkValidator.requireNonEmpty(
            componentReports.integratedAvReportId,
            "componentReports.integratedAvReportId"
        )
        try E2EBenchmarkValidator.requireNonEmpty(
            componentReports.videoTransportReportId,
            "componentReports.videoTransportReportId"
        )
        try E2EBenchmarkValidator.requireNonEmpty(
            componentReports.performanceAuditReportId,
            "componentReports.performanceAuditReportId"
        )
    }

    func validateE2EProfiles() throws {
        try E2EBenchmarkValidator.requireNonEmpty(profiles, "profiles")
        var seen: Set<E2EBenchmarkProfile> = []
        for profile in profiles {
            guard seen.insert(profile.profile).inserted else {
                throw E2EBenchmarkValidationError.duplicateProfile(profile.profile)
            }
            try E2EBenchmarkValidator.requireNonEmpty(
                profile.reportId,
                "profiles[\(profile.profile.rawValue)].reportId"
            )
            try E2EBenchmarkValidator.requireNonEmpty(profile.notes, "profiles[\(profile.profile.rawValue)].notes")
            try validateE2EAudio(profile.audio, field: "profiles[\(profile.profile.rawValue)].audio")
            if let video = profile.video {
                try validateE2EVideo(video, field: "profiles[\(profile.profile.rawValue)].video")
            }
            try validateE2ENetwork(profile.network, field: "profiles[\(profile.profile.rawValue)].network")
            try validateE2EResources(profile.resources, field: "profiles[\(profile.profile.rawValue)].resources")
        }
        for profile in E2EBenchmarkProfile.allCases where !seen.contains(profile) {
            throw E2EBenchmarkValidationError.missingProfile(profile)
        }
    }

    func validateE2EImpairments() throws {
        try E2EBenchmarkValidator.requireNonEmpty(impairments, "impairments")
        var seen: Set<E2EBenchmarkImpairmentProfile> = []
        for impairment in impairments {
            guard seen.insert(impairment.profile).inserted else {
                throw E2EBenchmarkValidationError.duplicateImpairment(impairment.profile)
            }
            try E2EBenchmarkValidator.requireNonEmpty(
                impairment.reportId,
                "impairments[\(impairment.profile.rawValue)].reportId"
            )
            try E2EBenchmarkValidator.requireNonEmpty(
                impairment.notes,
                "impairments[\(impairment.profile.rawValue)].notes"
            )
            try E2EBenchmarkValidator.requireNonNegative(impairment.injectedPackets, "impairments.injectedPackets")
            try E2EBenchmarkValidator.requireNonNegative(impairment.observedPackets, "impairments.observedPackets")
            try E2EBenchmarkValidator.requireNonNegative(impairment.recoveredPackets, "impairments.recoveredPackets")
            try E2EBenchmarkValidator.requireNonNegative(impairment.audioUnderruns, "impairments.audioUnderruns")
            try E2EBenchmarkValidator.requireNonNegative(
                impairment.videoDroppedFrames,
                "impairments.videoDroppedFrames"
            )
        }
        for profile in E2EBenchmarkImpairmentProfile.allCases where !seen.contains(profile) {
            throw E2EBenchmarkValidationError.missingImpairment(profile)
        }
    }

    func validateE2ERecovery() throws {
        try E2EBenchmarkValidator.requireNonNegative(recovery.reconnectEvents, "recovery.reconnectEvents")
        if let reconnectP99Microseconds = recovery.reconnectP99Microseconds {
            try E2EBenchmarkValidator.requireNonNegative(reconnectP99Microseconds, "recovery.reconnectP99Microseconds")
        }
        try E2EBenchmarkValidator.requireNonNegative(
            recovery.leakedRealtimeCallbacksAfterShutdown,
            "recovery.leakedRealtimeCallbacksAfterShutdown"
        )
        try E2EBenchmarkValidator.requireNonEmpty(recovery.recoveryReportId, "recovery.recoveryReportId")
        try E2EBenchmarkValidator.requireNonEmpty(recovery.shutdownReportId, "recovery.shutdownReportId")
    }

    func validateE2EThresholds() throws {
        try E2EBenchmarkValidator.requireNonEmpty(thresholds.methodologyDocument, "thresholds.methodologyDocument")
        try E2EBenchmarkValidator.requirePercent(thresholds.packetLossMaxPercent, "thresholds.packetLossMaxPercent")
        try E2EBenchmarkValidator.requirePercent(thresholds.cpuP99MaxPercent, "thresholds.cpuP99MaxPercent")
        try E2EBenchmarkValidator.requireNonNegative(
            thresholds.audioP99DeltaFromBaselineToleranceMicroseconds,
            "thresholds.audioP99DeltaFromBaselineToleranceMicroseconds"
        )
        try E2EBenchmarkValidator.requireNonNegative(
            thresholds.audioUnderrunMaxCount,
            "thresholds.audioUnderrunMaxCount"
        )
        try E2EBenchmarkValidator.requireNonNegative(thresholds.droppedFrameMaxCount, "thresholds.droppedFrameMaxCount")
    }

    func validateE2EPassVerdict() throws {
        guard verdict == .pass else {
            return
        }
        guard runMode == .measured else {
            throw E2EBenchmarkValidationError.passWithoutMeasuredRun
        }
        guard evidenceKind == .physicalTwoPeerRig else {
            throw E2EBenchmarkValidationError.passWithoutPhysicalTwoPeerEvidence
        }
        // benchmark-methodology.md is current; benchmark-e2e-av.md is its retired name cited by earlier reports.
        let methodologyDocuments = ["benchmark-methodology.md", "benchmark-e2e-av.md"]
        guard methodologyDocuments.contains(where: thresholds.methodologyDocument.contains) else {
            throw E2EBenchmarkValidationError.passWithoutMethodologyReference(
                thresholds.methodologyDocument
            )
        }
        try validateE2EPassDurationAndLimits()
        if let field = unmeasuredPassFields.first {
            throw E2EBenchmarkValidationError.passRequiresMeasuredField(field)
        }
        try validateE2EPassHardware()
        try validateE2EPassProfiles()
        try validateE2EPassImpairments()
        try validateE2EPassRecovery()
    }

    func validateE2EPassDurationAndLimits() throws {
        guard durationSeconds >= Self.minimumPassDurationSeconds else {
            throw E2EBenchmarkValidationError.passContradiction(PassContradiction(
                field: "durationSeconds",
                found: "\(durationSeconds)",
                needed: "at least \(Self.minimumPassDurationSeconds)"
            ))
        }
        let budget = E2EBenchmarkThresholds.budget
        if let looser = PassContradiction.looserLimit([
            ("thresholds.packetLossMaxPercent", thresholds.packetLossMaxPercent, budget.packetLossMaxPercent),
            ("thresholds.cpuP99MaxPercent", thresholds.cpuP99MaxPercent, budget.cpuP99MaxPercent),
            (
                "thresholds.audioP99DeltaFromBaselineToleranceMicroseconds",
                thresholds.audioP99DeltaFromBaselineToleranceMicroseconds,
                budget.audioP99DeltaFromBaselineToleranceMicroseconds
            )
        ]) ?? PassContradiction.looserLimit([
            ("thresholds.audioUnderrunMaxCount", thresholds.audioUnderrunMaxCount, budget.audioUnderrunMaxCount),
            ("thresholds.droppedFrameMaxCount", thresholds.droppedFrameMaxCount, budget.droppedFrameMaxCount)
        ]) {
            throw E2EBenchmarkValidationError.passContradiction(looser)
        }
    }

    func validateE2EPassHardware() throws {
        for field in e2eHardwareFields() where isE2EPlaceholder(field.value) {
            throw E2EBenchmarkValidationError.passWithPlaceholderField(field.name)
        }
    }

    func validateE2EPassProfiles() throws {
        for profile in profiles {
            try validateE2EPassProfileEvidence(profile)
            try validatePassThresholds(of: profile)
        }
    }

    func validateE2EPassProfileEvidence(_ profile: E2EBenchmarkProfileRun) throws {
        guard profile.verdict == .pass else {
            throw E2EBenchmarkValidationError.passWithNonPassProfile(profile.profile, profile.verdict)
        }
        guard profile.measured else {
            throw E2EBenchmarkValidationError.passWithoutMeasuredProfile(profile.profile)
        }
        guard profile.physicalEvidence else {
            throw E2EBenchmarkValidationError.passWithoutPhysicalProfile(profile.profile)
        }
    }

    func validateE2EPassProfileVideo(_ profile: E2EBenchmarkProfileRun) throws {
        guard profile.profile != .audioOnlyDirect else {
            return
        }
        guard let video = profile.video else {
            throw E2EBenchmarkValidationError.passWithoutVideoMetrics(profile.profile)
        }
        if profile.profile == .audioMultiVideoDirect, video.streamCount < 2 {
            throw E2EBenchmarkValidationError.passWithoutMultiVideoStreamCount(video.streamCount)
        }
        guard let audioDelta = profile.audio.audioP99DeltaFromBaselineMicroseconds else {
            throw E2EBenchmarkValidationError.passRequiresMeasuredField(
                "profiles[\(profile.profile.rawValue)].audio.audioP99DeltaFromBaselineMicroseconds"
            )
        }
        if audioDelta > thresholds.audioP99DeltaFromBaselineToleranceMicroseconds {
            throw E2EBenchmarkValidationError.passWithVideoAudioImpact(profile.profile)
        }
        if video.droppedFrames > thresholds.droppedFrameMaxCount {
            throw E2EBenchmarkValidationError.passExceedsDroppedFrames(
                profile: profile.profile,
                value: video.droppedFrames,
                threshold: thresholds.droppedFrameMaxCount
            )
        }
    }

    func validateE2EPassProfileAudio(_ profile: E2EBenchmarkProfileRun) throws {
        guard let underruns = profile.audio.underruns else {
            throw E2EBenchmarkValidationError.passRequiresMeasuredField(
                "profiles[\(profile.profile.rawValue)].audio.underruns"
            )
        }
        if underruns > thresholds.audioUnderrunMaxCount {
            throw E2EBenchmarkValidationError.passWithAudioUnderruns(profile.profile, underruns)
        }
        if let fault = PassContradiction.nonZero([
            ("profiles[\(profile.profile.rawValue)].audio.overruns", profile.audio.overruns)
        ]) {
            throw E2EBenchmarkValidationError.passContradiction(fault)
        }
        if profile.audio.hiddenBufferGrowthDetected == true {
            throw E2EBenchmarkValidationError.passWithHiddenAudioBufferGrowth(profile.profile)
        }
    }

    func validateE2EPassProfileNetwork(_ profile: E2EBenchmarkProfileRun) throws {
        guard profile.network.packetLossPercent <= thresholds.packetLossMaxPercent else {
            throw E2EBenchmarkValidationError.passExceedsPacketLoss(
                profile: profile.profile,
                value: profile.network.packetLossPercent,
                threshold: thresholds.packetLossMaxPercent
            )
        }
        // The loss limit is 0 %, so a counted lost packet contradicts the percentage beside it.
        let prefix = "profiles[\(profile.profile.rawValue)].network"
        if let fault = PassContradiction.nonZero([
            ("\(prefix).lostPackets", profile.network.lostPackets),
            ("\(prefix).latePackets", profile.network.latePackets)
        ]) {
            throw E2EBenchmarkValidationError.passContradiction(fault)
        }
    }

    func validateE2EPassProfileResources(_ profile: E2EBenchmarkProfileRun) throws {
        guard profile.resources.cpuP99Percent <= thresholds.cpuP99MaxPercent else {
            throw E2EBenchmarkValidationError.passExceedsCpu(
                profile: profile.profile,
                value: profile.resources.cpuP99Percent,
                threshold: thresholds.cpuP99MaxPercent
            )
        }
        // Nothing counts these allocations yet, so an empty count is allowed; a counted one is a fault.
        if let fault = PassContradiction.nonZero([(
            "profiles[\(profile.profile.rawValue)].resources.hotPathAllocationWarnings",
            profile.resources.hotPathAllocationWarnings ?? 0
        )]) {
            throw E2EBenchmarkValidationError.passContradiction(fault)
        }
    }

    func validateE2EPassImpairments() throws {
        for impairment in impairments {
            guard impairment.verdict == .pass else {
                throw E2EBenchmarkValidationError.passWithNonPassImpairment(
                    impairment.profile,
                    impairment.verdict
                )
            }
            guard impairment.measured else {
                throw E2EBenchmarkValidationError.passWithoutMeasuredImpairment(impairment.profile)
            }
        }
    }

    func validateE2EPassRecovery() throws {
        guard recovery.reconnectEvents > 0 else {
            throw E2EBenchmarkValidationError.passWithoutRecoveryEvent
        }
        guard recovery.cleanShutdownObserved else {
            throw E2EBenchmarkValidationError.passWithoutCleanShutdown
        }
        guard recovery.leakedRealtimeCallbacksAfterShutdown == 0 else {
            throw E2EBenchmarkValidationError.passWithLeakedCallbacks(
                recovery.leakedRealtimeCallbacksAfterShutdown
            )
        }
    }

    func e2eHardwareFields() -> [(name: String, value: String)] {
        [
            ("hardware.sourcePeer.peerId", hardware.sourcePeer.peerId),
            ("hardware.sourcePeer.machineModel", hardware.sourcePeer.machineModel),
            ("hardware.sourcePeer.chipName", hardware.sourcePeer.chipName),
            ("hardware.sourcePeer.osVersion", hardware.sourcePeer.osVersion),
            ("hardware.sourcePeer.audioInterface", hardware.sourcePeer.audioInterface),
            ("hardware.sourcePeer.audioDeviceUID", hardware.sourcePeer.audioDeviceUID),
            ("hardware.sourcePeer.videoDevice", hardware.sourcePeer.videoDevice),
            ("hardware.sourcePeer.networkInterface", hardware.sourcePeer.networkInterface),
            ("hardware.receiverPeer.peerId", hardware.receiverPeer.peerId),
            ("hardware.receiverPeer.machineModel", hardware.receiverPeer.machineModel),
            ("hardware.receiverPeer.chipName", hardware.receiverPeer.chipName),
            ("hardware.receiverPeer.osVersion", hardware.receiverPeer.osVersion),
            ("hardware.receiverPeer.audioInterface", hardware.receiverPeer.audioInterface),
            ("hardware.receiverPeer.audioDeviceUID", hardware.receiverPeer.audioDeviceUID),
            ("hardware.receiverPeer.videoDevice", hardware.receiverPeer.videoDevice),
            ("hardware.receiverPeer.networkInterface", hardware.receiverPeer.networkInterface),
            ("hardware.rmeMadiIdentity", hardware.rmeMadiIdentity),
            ("hardware.blackmagicIdentity", hardware.blackmagicIdentity),
            ("hardware.routeLabel", hardware.routeLabel),
            ("hardware.networkTopology", hardware.networkTopology),
            ("hardware.packetCapturePoint", hardware.packetCapturePoint),
            ("hardware.clockAlignmentMethod", hardware.clockAlignmentMethod)
        ]
    }
}

extension E2EBenchmarkReport {
    /// The PASS thresholds of one profile row, applied to the report and to each row it labels `pass`.
    func validatePassThresholds(of profile: E2EBenchmarkProfileRun) throws {
        try validateE2EPassProfileVideo(profile)
        try validateE2EPassProfileAudio(profile)
        try validateE2EPassProfileNetwork(profile)
        try validateE2EPassProfileResources(profile)
    }
}

private func validateE2EAudio(_ metrics: E2EBenchmarkAudioMetrics, field: String) throws {
    try E2EBenchmarkValidator.requirePositive(metrics.sampleRateHertz, "\(field).sampleRateHertz")
    try E2EBenchmarkValidator.requirePositive(metrics.channelCount, "\(field).channelCount")
    try E2EBenchmarkValidator.requirePositive(metrics.framesPerBuffer, "\(field).framesPerBuffer")
    try validateE2ECounter(metrics.callbackDuration, "\(field).callbackDuration")
    try E2EBenchmarkValidator.requireNonNegative(
        metrics.oneWayLatencyMicroseconds,
        "\(field).oneWayLatencyMicroseconds"
    )
    try E2EBenchmarkValidator.requireNonNegative(
        metrics.roundTripLatencyMicroseconds,
        "\(field).roundTripLatencyMicroseconds"
    )
    try validateE2EPacketAge(metrics.jitter, "\(field).jitter")
    try E2EBenchmarkValidator.requireNonNegative(metrics.underruns ?? 0, "\(field).underruns")
    try E2EBenchmarkValidator.requireNonNegative(metrics.overruns, "\(field).overruns")
    try E2EBenchmarkValidator.requirePositive(metrics.configuredChannelCount, "\(field).configuredChannelCount")
    try E2EBenchmarkValidator.requireFinite(
        metrics.audioP99DeltaFromBaselineMicroseconds ?? 0,
        "\(field).audioP99DeltaFromBaselineMicroseconds"
    )
}

private func validateE2EVideo(_ metrics: E2EBenchmarkVideoMetrics, field: String) throws {
    try E2EBenchmarkValidator.requirePositive(metrics.streamCount, "\(field).streamCount")
    try E2EBenchmarkValidator.requirePositive(metrics.width, "\(field).width")
    try E2EBenchmarkValidator.requirePositive(metrics.height, "\(field).height")
    try E2EBenchmarkValidator.requirePositive(metrics.frameRate, "\(field).frameRate")
    if let captureLatency = metrics.captureLatency {
        try validateE2EPacketAge(captureLatency, "\(field).captureLatency")
    }
    try validateE2ECounter(metrics.encodePacketizationLatency, "\(field).encodePacketizationLatency")
    if let receiveRenderLatency = metrics.receiveRenderLatency {
        try validateE2EPacketAge(receiveRenderLatency, "\(field).receiveRenderLatency")
    }
    try E2EBenchmarkValidator.requireNonNegative(metrics.droppedFrames, "\(field).droppedFrames")
    try E2EBenchmarkValidator.requireNonEmpty(metrics.blackmagicCaptureReportId, "\(field).blackmagicCaptureReportId")
    try E2EBenchmarkValidator.requireNonEmpty(metrics.renderOutputReportId, "\(field).renderOutputReportId")
}

private func validateE2ENetwork(_ metrics: E2EBenchmarkNetworkMetrics, field: String) throws {
    if let throughput = metrics.throughputMegabitsPerSecond {
        try E2EBenchmarkValidator.requireNonNegative(throughput, "\(field).throughputMegabitsPerSecond")
    }
    try E2EBenchmarkValidator.requireNonNegative(metrics.lostPackets, "\(field).lostPackets")
    try E2EBenchmarkValidator.requireNonNegative(metrics.latePackets, "\(field).latePackets")
    if let reorderedPackets = metrics.reorderedPackets {
        try E2EBenchmarkValidator.requireNonNegative(reorderedPackets, "\(field).reorderedPackets")
    }
    if let duplicatePackets = metrics.duplicatePackets {
        try E2EBenchmarkValidator.requireNonNegative(duplicatePackets, "\(field).duplicatePackets")
    }
    try E2EBenchmarkValidator.requirePercent(metrics.packetLossPercent, "\(field).packetLossPercent")
    try validateE2EPacketAge(metrics.jitter, "\(field).jitter")
}

private func validateE2EResources(_ metrics: E2EBenchmarkResourceMetrics, field: String) throws {
    try E2EBenchmarkValidator.requirePercent(metrics.cpuP99Percent, "\(field).cpuP99Percent")
    if let gpuP99Percent = metrics.gpuP99Percent {
        try E2EBenchmarkValidator.requirePercent(gpuP99Percent, "\(field).gpuP99Percent")
    }
    try E2EBenchmarkValidator.requireNonNegative(metrics.residentMemoryMegabytes, "\(field).residentMemoryMegabytes")
    try E2EBenchmarkValidator.requireNonNegative(
        metrics.hotPathAllocationWarnings ?? 0,
        "\(field).hotPathAllocationWarnings"
    )
}

private func validateE2ECounter(_ counter: PerformanceCounterSummary, _ field: String) throws {
    try E2EBenchmarkValidator.requireNonNegative(counter.sampleCount, "\(field).sampleCount")
    try E2EBenchmarkValidator.requireNonNegative(counter.p50Microseconds, "\(field).p50Microseconds")
    try E2EBenchmarkValidator.requireNonNegative(counter.p95Microseconds, "\(field).p95Microseconds")
    try E2EBenchmarkValidator.requireNonNegative(counter.p99Microseconds, "\(field).p99Microseconds")
    try E2EBenchmarkValidator.requireNonNegative(counter.maxMicroseconds, "\(field).maxMicroseconds")
    guard timingPercentilesAreOrdered(
        p50: counter.p50Microseconds,
        p95: counter.p95Microseconds,
        p99: counter.p99Microseconds,
        max: counter.maxMicroseconds
    ) else {
        throw E2EBenchmarkValidationError.unorderedCounter(field)
    }
}

private func validateE2EPacketAge(_ metrics: UdpPcmPacketAgeMetrics, _ field: String) throws {
    try E2EBenchmarkValidator.requireNonNegative(metrics.p50Microseconds, "\(field).p50Microseconds")
    try E2EBenchmarkValidator.requireNonNegative(metrics.p95Microseconds, "\(field).p95Microseconds")
    try E2EBenchmarkValidator.requireNonNegative(metrics.p99Microseconds, "\(field).p99Microseconds")
    try E2EBenchmarkValidator.requireNonNegative(metrics.maxMicroseconds, "\(field).maxMicroseconds")
    guard timingPercentilesAreOrdered(
        p50: metrics.p50Microseconds,
        p95: metrics.p95Microseconds,
        p99: metrics.p99Microseconds,
        max: metrics.maxMicroseconds
    ) else {
        throw E2EBenchmarkValidationError.unorderedCounter(field)
    }
}

extension E2EBenchmarkProfileRun {
    /// Names the PASS-gating metrics of this row that no input report measured.
    var unmeasuredFields: [String] {
        let measured: [(String, Bool)] = [
            ("audio.underruns", audio.underruns != nil),
            ("audio.audioP99DeltaFromBaselineMicroseconds", audio.audioP99DeltaFromBaselineMicroseconds != nil),
            ("audio.hiddenBufferGrowthDetected", audio.hiddenBufferGrowthDetected != nil),
            ("video.captureLatency", video.map { $0.captureLatency != nil } ?? true),
            ("video.receiveRenderLatency", video.map { $0.receiveRenderLatency != nil } ?? true),
            ("network.throughputMegabitsPerSecond", network.throughputMegabitsPerSecond != nil),
            ("network.reorderedPackets", network.reorderedPackets != nil),
            ("network.duplicatePackets", network.duplicatePackets != nil),
            ("resources.gpuP99Percent", video == nil || resources.gpuP99Percent != nil)
        ]
        return measured.filter { !$0.1 }.map(\.0)
    }
}

extension E2EBenchmarkReport {
    /// Names every PASS-gating field that was not measured; PASS requires this list to be empty.
    var unmeasuredPassFields: [String] {
        let profileFields = profiles.flatMap { profile in
            profile.unmeasuredFields.map { "profiles[\(profile.profile.rawValue)].\($0)" }
        }
        let recoveryFields = [
            recovery.measured ? nil : "recovery.measured",
            recovery.reconnectP99Microseconds == nil ? "recovery.reconnectP99Microseconds" : nil
        ].compactMap { $0 }
        return profileFields + recoveryFields
    }
}

private func isE2EPlaceholder(_ value: String) -> Bool {
    PlaceholderDetection.matches(
        value,
        containing: [
            PlaceholderDetection.manualEvidenceToken,
            "placeholder",
            "synthetic",
            "not-captured",
            "not captured",
            "required"
        ],
        exactly: ["unknown", "tbd"]
    )
}
