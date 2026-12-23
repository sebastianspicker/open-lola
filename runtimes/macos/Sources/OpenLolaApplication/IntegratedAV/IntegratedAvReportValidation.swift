import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Validates IntegratedAvReportValidation acceptance rules, keeping failure policy close to its contract rather than the runtime path.
import Foundation

extension IntegratedAvReport {
    public func validate() throws {
        try validateIdentity()
        try validateFields()
        try validatePassVerdict()
    }

    private func validateIdentity() throws {
        try validateIntegratedFieldSet(
            nonEmpty: identityNonEmptyFields(),
            positiveDoubles: [IntegratedValidationField(name: "durationSeconds", value: durationSeconds)]
        )
    }

    private func validateFields() throws {
        try validateRunWindow()
        try validateSync()
        try validateHeadless()
        try validateAudio()
        try validateVideo()
        try validateSystemLoad()
        try validateProof()
    }

    private func identityNonEmptyFields() -> [IntegratedValidationField<String>] {
        [
            IntegratedValidationField(name: "id", value: id),
            IntegratedValidationField(name: "title", value: title),
            IntegratedValidationField(name: "capturedAt", value: capturedAt),
            IntegratedValidationField(name: "notes", value: notes)
        ]
    }

    private func validateRunWindow() throws {
        guard let runWindow else {
            return
        }

        try validateIntegratedFieldSet(
            nonEmpty: runWindowNonEmptyFields(runWindow),
            positiveDoubles: [
                IntegratedValidationField(
                    name: "runWindow.audioVideoOverlapSeconds",
                    value: runWindow.audioVideoOverlapSeconds
                )
            ]
        )
    }

    private func runWindowNonEmptyFields(
        _ runWindow: IntegratedAvRunWindowEvidence
    ) -> [IntegratedValidationField<String>] {
        [
            IntegratedValidationField(name: "runWindow.startedAt", value: runWindow.startedAt),
            IntegratedValidationField(name: "runWindow.endedAt", value: runWindow.endedAt)
        ]
    }

    private func validateSync() throws {
        // This is a structural integrated-AV policy check. Semantic audio clock stability
        // is proven by the subordinate audio benchmark/report referenced by this artifact.
        guard sync.masterClock == .audio else {
            throw IntegratedAvValidationError.audioMasterClockViolation(sync.masterClock)
        }
        if sync.audioMayBlockForVideo {
            throw IntegratedAvValidationError.audioMayBlockForVideo
        }
        if sync.videoMayChangeAudioPlayoutTarget {
            throw IntegratedAvValidationError.videoMayChangeAudioPlayoutTarget
        }
        guard sync.videoDegradesBeforeAudioImpact else {
            throw IntegratedAvValidationError.videoWithoutPreAudioImpactDegradation
        }
    }

    private func validateHeadless() throws {
        try validateIntegratedFieldSet(nonEmpty: headlessNonEmptyFields())
    }

    private func headlessNonEmptyFields() -> [IntegratedValidationField<String>] {
        [
            IntegratedValidationField(name: "headless.audioLaneOwner", value: headless.audioLaneOwner),
            IntegratedValidationField(name: "headless.videoLaneOwner", value: headless.videoLaneOwner)
        ]
    }

    private func validateAudio() throws {
        try validateIntegratedFieldSet(
            nonEmpty: [
                IntegratedValidationField(
                    name: "audio.baselineRouteReportId",
                    value: audio.baselineRouteReportId
                )
            ],
            positiveInts: audioPositiveIntFields(),
            nonNegativeDoubles: integratedMeasuredFields(audioNonNegativeDoubleFields())
        )
        if let packetAge = audio.packetAge {
            try requireIntegratedPacketAge(packetAge, "audio.packetAge")
        }
        try validateIntegratedFieldSet(nonNegativeInts: integratedMeasuredFields(audioNonNegativeIntFields()))

        if let p99 = audio.baselineCallbackP99Microseconds,
           let max = audio.baselineCallbackMaxMicroseconds, p99 > max {
            throw IntegratedAvValidationError.unorderedAudioCallbackMetrics("audio.baseline")
        }
        if let p99 = audio.integratedCallbackP99Microseconds,
           let max = audio.integratedCallbackMaxMicroseconds, p99 > max {
            throw IntegratedAvValidationError.unorderedAudioCallbackMetrics("audio.integrated")
        }
    }

    private func audioNonNegativeDoubleFields() -> [IntegratedValidationField<Double?>] {
        [
            IntegratedValidationField(
                name: "audio.baselineCallbackP99Microseconds",
                value: audio.baselineCallbackP99Microseconds
            ),
            IntegratedValidationField(
                name: "audio.integratedCallbackP99Microseconds",
                value: audio.integratedCallbackP99Microseconds
            ),
            IntegratedValidationField(
                name: "audio.baselineCallbackMaxMicroseconds",
                value: audio.baselineCallbackMaxMicroseconds
            ),
            IntegratedValidationField(
                name: "audio.integratedCallbackMaxMicroseconds",
                value: audio.integratedCallbackMaxMicroseconds
            )
        ]
    }

    private func audioPositiveIntFields() -> [IntegratedValidationField<Int>] {
        [
            IntegratedValidationField(
                name: "audio.baselinePlayoutTargetFrames",
                value: audio.baselinePlayoutTargetFrames
            ),
            IntegratedValidationField(
                name: "audio.integratedPlayoutTargetFrames",
                value: audio.integratedPlayoutTargetFrames
            )
        ]
    }

    private func audioNonNegativeIntFields() -> [IntegratedValidationField<Int?>] {
        [
            IntegratedValidationField(name: "audio.lostPackets", value: audio.lostPackets),
            IntegratedValidationField(name: "audio.latePackets", value: audio.latePackets),
            IntegratedValidationField(name: "audio.underruns", value: audio.underruns)
        ]
    }

    private func validateVideo() throws {
        try validateIntegratedFieldSet(
            nonEmpty: videoNonEmptyFields(),
            positiveInts: videoPositiveIntFields(),
            positiveDoubles: [
                IntegratedValidationField(
                    name: "video.format.nominalFrameRate",
                    value: video.format.nominalFrameRate
                )
            ]
        )
        if let deviceUniqueId = video.source.deviceUniqueId {
            try requireIntegratedNonEmpty(deviceUniqueId, "video.source.deviceUniqueId")
        }
        if let captureFrameAge = video.captureFrameAge {
            try requireIntegratedPacketAge(captureFrameAge, "video.captureFrameAge")
        }
        if let transportFrameAge = video.transportFrameAge {
            try requireIntegratedPacketAge(transportFrameAge, "video.transportFrameAge")
        }
        try validateIntegratedFieldSet(nonNegativeInts: videoReceiverNonNegativeIntFields())
        try validateVideoFrameTiming()
        try validateVideoRenderSync()
        guard !video.degradation.actions.isEmpty else {
            throw IntegratedAvValidationError.emptyList("video.degradation.actions")
        }
    }

    private func videoNonEmptyFields() -> [IntegratedValidationField<String>] {
        [
            IntegratedValidationField(name: "video.source.label", value: video.source.label),
            IntegratedValidationField(name: "video.source.permissionStatus", value: video.source.permissionStatus),
            IntegratedValidationField(name: "video.format.pixelFormat", value: video.format.pixelFormat)
        ]
    }

    private func videoPositiveIntFields() -> [IntegratedValidationField<Int>] {
        [
            IntegratedValidationField(name: "video.format.width", value: video.format.width),
            IntegratedValidationField(name: "video.format.height", value: video.format.height)
        ]
    }

    private func videoReceiverNonNegativeIntFields() -> [IntegratedValidationField<Int>] {
        [
            IntegratedValidationField(name: "video.captureDroppedFrames", value: video.captureDroppedFrames),
            IntegratedValidationField(name: "video.receiverDroppedFrames", value: video.receiverDroppedFrames),
            IntegratedValidationField(name: "video.receiverLateFrames", value: video.receiverLateFrames)
        ]
    }

    private func validateVideoFrameTiming() throws {
        try requireIntegratedNonNegative(video.frameTiming.firstFrameId, "video.frameTiming.firstFrameId")
        try requireIntegratedNonNegative(video.frameTiming.lastFrameId, "video.frameTiming.lastFrameId")
        try requireIntegratedNonNegative(
            video.frameTiming.firstFrameMonotonicNanoseconds,
            "video.frameTiming.firstFrameMonotonicNanoseconds"
        )
        try requireIntegratedNonNegative(
            video.frameTiming.lastFrameMonotonicNanoseconds,
            "video.frameTiming.lastFrameMonotonicNanoseconds"
        )
        try requireIntegratedNonNegative(
            video.frameTiming.nonMonotonicTimestampCount ?? 0,
            "video.frameTiming.nonMonotonicTimestampCount"
        )
        try requireIntegratedNonNegative(
            video.frameTiming.duplicateFrameIdentityCount ?? 0,
            "video.frameTiming.duplicateFrameIdentityCount"
        )
        guard video.frameTiming.firstFrameId <= video.frameTiming.lastFrameId else {
            throw IntegratedAvValidationError.invalidVideoFrameIdentityRange(
                firstFrameId: video.frameTiming.firstFrameId,
                lastFrameId: video.frameTiming.lastFrameId
            )
        }
        guard video.frameTiming.firstFrameMonotonicNanoseconds
            <= video.frameTiming.lastFrameMonotonicNanoseconds else {
            throw IntegratedAvValidationError.invalidVideoFrameTimestampRange(
                firstFrameMonotonicNanoseconds: video.frameTiming.firstFrameMonotonicNanoseconds,
                lastFrameMonotonicNanoseconds: video.frameTiming.lastFrameMonotonicNanoseconds
            )
        }
    }

    private func validateVideoRenderSync() throws {
        try requireIntegratedPositive(
            video.renderSync.staleFrameLimitMicroseconds,
            "video.renderSync.staleFrameLimitMicroseconds"
        )
        if let renderedFrameAge = video.renderSync.renderedFrameAge {
            try requireIntegratedPacketAge(renderedFrameAge, "video.renderSync.renderedFrameAge")
        }
        try requireIntegratedNonNegative(video.renderSync.staleFramesDropped, "video.renderSync.staleFramesDropped")
        try requireIntegratedNonNegative(
            video.renderSync.staleFramesRendered ?? 0,
            "video.renderSync.staleFramesRendered"
        )
        try requireIntegratedNonNegative(video.renderSync.audioHoldEvents, "video.renderSync.audioHoldEvents")
    }

    private func validateSystemLoad() throws {
        try validateIntegratedFieldSet(
            nonNegativeDoubles: integratedMeasuredFields([
                IntegratedValidationField(
                    name: "systemLoad.networkMegabitsPerSecond",
                    value: systemLoad.networkMegabitsPerSecond
                )
            ]),
            percents: integratedMeasuredFields([
                IntegratedValidationField(name: "systemLoad.cpuP99Percent", value: systemLoad.cpuP99Percent),
                IntegratedValidationField(name: "systemLoad.gpuP99Percent", value: systemLoad.gpuP99Percent)
            ])
        )
    }

    private func validateProof() throws {
        guard let proof else {
            return
        }

        try validateIntegratedFieldSet(
            nonEmpty: proofNonEmptyFields(proof),
            optionalNonEmpty: proofOptionalNonEmptyFields(proof)
        )
        if proof.rmeAudioDeviceVisible {
            try requireIntegratedNonEmpty(proof.rmeAudioDeviceUid, "proof.rmeAudioDeviceUid")
        }
        if proof.oscPollingEnabled {
            try requireIntegratedNonEmpty(proof.oscControlReportId, "proof.oscControlReportId")
        }
        if proof.atemReadOnlyPollingEnabled {
            try requireIntegratedNonEmpty(proof.atemControlReportId, "proof.atemControlReportId")
        }
    }

    private func proofNonEmptyFields(
        _ proof: IntegratedProofEvidence
    ) -> [IntegratedValidationField<String>] {
        [
            IntegratedValidationField(
                name: "proof.audioOnlyBaselineReportId",
                value: proof.audioOnlyBaselineReportId
            ),
            IntegratedValidationField(name: "proof.integratedRunReportId", value: proof.integratedRunReportId)
        ]
    }

    private func proofOptionalNonEmptyFields(
        _ proof: IntegratedProofEvidence
    ) -> [IntegratedValidationField<String?>] {
        [
            IntegratedValidationField(
                name: "proof.audioRoutePacketCapturePoint",
                value: proof.audioRoutePacketCapturePoint
            ),
            IntegratedValidationField(name: "proof.videoCaptureReportId", value: proof.videoCaptureReportId),
            IntegratedValidationField(name: "proof.videoTransportReportId", value: proof.videoTransportReportId),
            IntegratedValidationField(
                name: "proof.videoTransportPacketCapturePoint",
                value: proof.videoTransportPacketCapturePoint
            ),
            IntegratedValidationField(name: "proof.videoPreviewReportId", value: proof.videoPreviewReportId)
        ]
    }

}
