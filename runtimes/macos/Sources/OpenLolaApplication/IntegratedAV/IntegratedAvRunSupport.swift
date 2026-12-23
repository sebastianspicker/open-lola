import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Loads subordinate reports and derives the synchronized metrics used by an integrated AV run.
import Foundation
import OpenLolaContracts

func makeIntegratedProofEvidence(
    configuration: IntegratedAvRunConfiguration,
    videoTransportReport: VideoTransportReport?
) -> IntegratedProofEvidence {
    IntegratedProofEvidence(
        identity: IntegratedProofEvidence.Identity(
            closureGate: .p04IntegratedAvProof,
            audioOnlyBaselineFirst: true,
            audioOnlyBaselineReportId: configuration.audioBaselineReportId,
            integratedRunReportId: "m10-integrated-av-run"
        ),
        audioRoute: IntegratedProofEvidence.AudioRoute(
            packetCapturePoint: nil,
            rmeAudioDeviceVisible: false,
            rmeAudioDeviceUid: "not-detected",
            baselineRouteVerdict: .partial,
            integratedRouteVerdict: .partial
        ),
        video: makeIntegratedProofVideoEvidence(
            configuration: configuration,
            videoTransportReport: videoTransportReport
        ),
        control: IntegratedProofEvidence.ControlEvidence(
            oscPollingEnabled: configuration.oscControlEnabled,
            oscControlReportId: configuration.oscControlEnabled ? "osc-enabled-no-live-report" : "osc-disabled",
            atemReadOnlyPollingEnabled: configuration.atemReadOnlyHost != nil,
            atemControlReportId: configuration.atemReadOnlyHost.map { "atem-readonly-\($0)" }
                ?? "atem-readonly-disabled",
            atemArmedCommandsAllowed: false
        )
    )
}

func makeIntegratedProofVideoEvidence(
    configuration: IntegratedAvRunConfiguration,
    videoTransportReport: VideoTransportReport?
) -> IntegratedProofEvidence.VideoEvidence {
    IntegratedProofEvidence.VideoEvidence(
        captureEnabled: configuration.videoCaptureEnabled,
        captureReportId: configuration.videoCaptureEnabled ? "m08-video-capture-synthetic-smoke" : nil,
        transportEnabled: configuration.videoTransportEnabled,
        transportReportId: videoTransportReport.map(\.id)
            ?? (configuration.videoTransportEnabled ? "m09-video-transport-run" : nil),
        transportPacketCapturePoint: videoTransportReport?.routeEvidence?.packetCapturePoint
            ?? (configuration.videoTransportEnabled ? "integrated-av-run-loopback" : nil),
        previewEnabled: configuration.videoPreviewEnabled,
        previewReportId: configuration.videoPreviewEnabled ? "m10-video-preview-local" : nil
    )
}

func makeSyntheticIntegratedProofEvidence() -> IntegratedProofEvidence {
    IntegratedProofEvidence(
        identity: IntegratedProofEvidence.Identity(
            closureGate: .p04IntegratedAvProof,
            audioOnlyBaselineFirst: true,
            audioOnlyBaselineReportId: "m05-route-baseline-required",
            integratedRunReportId: "m10-integrated-av-synthetic-smoke"
        ),
        audioRoute: IntegratedProofEvidence.AudioRoute(
            packetCapturePoint: nil,
            rmeAudioDeviceVisible: false,
            rmeAudioDeviceUid: "not-detected",
            baselineRouteVerdict: .partial,
            integratedRouteVerdict: .partial
        ),
        video: IntegratedProofEvidence.VideoEvidence(
            captureEnabled: true,
            captureReportId: "m08-video-capture-synthetic-smoke",
            transportEnabled: true,
            transportReportId: "m09-video-transport-run",
            transportPacketCapturePoint: "synthetic-loopback",
            previewEnabled: false,
            previewReportId: nil
        ),
        control: IntegratedProofEvidence.ControlEvidence(
            oscPollingEnabled: true,
            oscControlReportId: "osc-enabled-no-live-report",
            atemReadOnlyPollingEnabled: false,
            atemControlReportId: "atem-readonly-disabled",
            atemArmedCommandsAllowed: false
        )
    )
}

struct IntegratedAvReportDraft {
    var id: String
    var title: String
    var capturedAt: String
    var runMode: ReportRunMode
    var durationSeconds: Double
    /// Only the synthetic smoke fills callback times and frame counters with source-validation constants.
    var usesModelledConstants: Bool
    var proof: IntegratedProofEvidence?
    var baselineReportId: String
    var videoTransportReport: VideoTransportReport?
}

func makeIntegratedAvReport(_ draft: IntegratedAvReportDraft) -> IntegratedAvReport {
    IntegratedAvReport(
        metadata: IntegratedAvReport.Metadata(
            id: draft.id,
            title: draft.title,
            capturedAt: draft.capturedAt,
            runMode: draft.runMode,
            durationSeconds: draft.durationSeconds
        ),
        sync: .audioMaster,
        evidence: IntegratedAvReport.Evidence(
            headless: HeadlessOwnershipReport(
                audioLaneOwner: "core-audio-udp-pcm",
                videoLaneOwner: "camera-transport",
                uiOwnsRealtimePaths: false,
                recordingEnabled: false
            ),
            audio: makeIntegratedAudioMetrics(
                baselineReportId: draft.baselineReportId,
                measured: draft.runMode == .measured,
                usesModelledConstants: draft.usesModelledConstants
            ),
            video: makeIntegratedVideoMetrics(
                durationSeconds: draft.durationSeconds,
                videoTransportReport: draft.videoTransportReport,
                usesModelledConstants: draft.usesModelledConstants
            ),
            systemLoad: makeIntegratedSystemLoadMetrics(
                videoTransportReport: draft.videoTransportReport,
                measured: draft.runMode == .measured
            ),
            proof: draft.proof
        ),
        verdict: .partial,
        notes: makeIntegratedAvNotes(
            videoTransportReport: draft.videoTransportReport,
            usesModelledConstants: draft.usesModelledConstants
        )
    )
}

// A measured run has no audio-lane sampler yet, so its packet health is reported as not measured;
// only the synthetic smoke keeps the deterministic source-validation values.
func makeIntegratedAudioMetrics(
    baselineReportId: String,
    measured: Bool,
    usesModelledConstants: Bool
) -> IntegratedAudioMetrics {
    IntegratedAudioMetrics(
        verdicts: IntegratedAudioMetrics.Verdicts(
            baselineRouteReportId: baselineReportId,
            baselineVerdict: .partial,
            integratedVerdict: .partial
        ),
        callbackTiming: usesModelledConstants ? IntegratedAudioMetrics.CallbackTiming(
            baselineP99Microseconds: SourceValidationMetrics.callback.p99Microseconds,
            integratedP99Microseconds: SourceValidationMetrics.callback.p99Microseconds,
            baselineMaxMicroseconds: SourceValidationMetrics.callback.maxMicroseconds,
            integratedMaxMicroseconds: SourceValidationMetrics.callback.maxMicroseconds
        ) : .notMeasured,
        playoutTargets: IntegratedAudioMetrics.PlayoutTargets(
            baselineFrames: 32,
            integratedFrames: 32
        ),
        packetHealth: measured ? .notMeasured : IntegratedAudioMetrics.PacketHealth(
            packetAge: SourceValidationMetrics.audioPacketAge,
            lostPackets: 0,
            latePackets: 0,
            underruns: 0,
            hiddenPlayoutGrowthDetected: false
        )
    )
}

// A measured run has no CPU/GPU sampler yet, so those loads are nil; the network value is the
// multi-video format estimate when one exists, never a fixed fallback.
func makeIntegratedSystemLoadMetrics(
    videoTransportReport: VideoTransportReport?,
    measured: Bool
) -> IntegratedSystemLoadMetrics {
    IntegratedSystemLoadMetrics(
        cpuStressEnabled: false,
        gpuStressEnabled: false,
        networkStressEnabled: false,
        cpuP99Percent: measured ? nil : SourceValidationMetrics.cpuP99Percent,
        gpuP99Percent: measured ? nil : 0,
        networkMegabitsPerSecond: videoTransportReport?.multiVideo?.aggregateBandwidthMegabitsPerSecond
            ?? (measured ? nil : 22.1184)
    )
}

func makeIntegratedAvNotes(videoTransportReport: VideoTransportReport?, usesModelledConstants: Bool) -> String {
    let unmeasured = usesModelledConstants ? "" : " This command runs no media: audio callback times, "
        + "video frame-order counts, rendered stale frames and the run window were not measured, and "
        + "durationSeconds is the requested one."
    if videoTransportReport == nil {
        return "Synthetic integrated A/V report; no 30-minute hardware stress run." + unmeasured
    }
    return "Measured partial integrated A/V aggregate from a video transport report. Audio baseline, "
        + "RME hardware, Blackmagic/ATEM source, external control, and 30-minute physical evidence "
        + "remain required for PASS. Audio packet health and CPU/GPU load were not measured; "
        + "systemLoad.networkMegabitsPerSecond is a video-format estimate, not a measured rate."
        + unmeasured
}

func makeIntegratedVideoMetrics(
    durationSeconds: Double,
    videoTransportReport: VideoTransportReport?,
    usesModelledConstants: Bool
) -> IntegratedVideoMetrics {
    guard let videoTransportReport else {
        var metrics = makeSyntheticIntegratedVideoMetrics(durationSeconds: durationSeconds)
        if !usesModelledConstants {
            metrics.frameTiming.nonMonotonicTimestampCount = nil
            metrics.frameTiming.duplicateFrameIdentityCount = nil
            metrics.renderSync.staleFramesRendered = nil
        }
        return metrics
    }

    return IntegratedVideoMetrics(
        capture: IntegratedVideoMetrics.Capture(
            source: videoTransportReport.source,
            format: videoTransportReport.format,
            frameAge: videoTransportReport.frameAge,
            droppedFrames: videoTransportReport.transmitted.framesDroppedBeforeSend
        ),
        transport: IntegratedVideoMetrics.Transport(
            mode: videoTransportReport.transport.mode,
            frameAge: videoTransportReport.frameAge,
            receiverDroppedFrames: videoTransportReport.receiver.droppedFrames,
            receiverLateFrames: videoTransportReport.receiver.lateFrames
        ),
        frameTiming: makeIntegratedVideoFrameTiming(
            durationSeconds: videoTransportReport.durationSeconds,
            frameCount: videoTransportReport.transmitted.framesSent,
            orderCounts: nil
        ),
        renderSync: IntegratedVideoRenderSync(
            selectionPolicy: .nearestUseful,
            staleFrameLimitMicroseconds: 100_000,
            renderedFrameAge: videoTransportReport.frameAge,
            staleFramesDropped: videoTransportReport.receiver.droppedFrames,
            staleFramesRendered: nil,
            audioHoldEvents: videoTransportReport.avSync?.audioDelayFramesAddedForVideo ?? 0
        ),
        degradation: videoTransportReport.degradation
    )
}

func makeSyntheticIntegratedVideoMetrics(durationSeconds: Double) -> IntegratedVideoMetrics {
    IntegratedVideoMetrics(
        capture: IntegratedVideoMetrics.Capture(
            source: VideoSourceDescription(
                kind: .testPattern,
                label: "synthetic-test-pattern",
                deviceUniqueId: nil,
                permissionStatus: "notRequired"
            ),
            format: VideoCaptureFormat(
                width: 1_280,
                height: 720,
                nominalFrameRate: 30,
                pixelFormat: "synthetic-rgb"
            ),
            frameAge: SourceValidationMetrics.videoFrameAge,
            droppedFrames: 2
        ),
        transport: IntegratedVideoMetrics.Transport(
            mode: .raw,
            frameAge: SourceValidationMetrics.videoFrameAge,
            receiverDroppedFrames: 2,
            receiverLateFrames: 0
        ),
        frameTiming: makeIntegratedVideoFrameTiming(durationSeconds: durationSeconds),
        renderSync: makeIntegratedVideoRenderSync(),
        degradation: VideoDegradationPolicy(
            actions: [.dropFrame, .disableVideo],
            triggeredBeforeAudioTargetChange: true,
            triggeredBeforeAudioOrRouteImpact: true
        )
    )
}

func makeIntegratedVideoFrameTiming(
    durationSeconds: Double,
    frameCount: Int? = nil,
    orderCounts: Int? = 0
) -> IntegratedVideoFrameTiming {
    let frameCount = frameCount ?? max(1, Int((durationSeconds * 30).rounded()))
    return IntegratedVideoFrameTiming(
        timestampClock: .continuousMonotonic,
        frameIdentity: .monotonicFrameCounter,
        firstFrameId: 1,
        lastFrameId: frameCount,
        firstFrameMonotonicNanoseconds: 0,
        lastFrameMonotonicNanoseconds: max(0, Int(durationSeconds * 1_000_000_000)),
        nonMonotonicTimestampCount: orderCounts,
        duplicateFrameIdentityCount: orderCounts
    )
}

func makeIntegratedVideoRenderSync() -> IntegratedVideoRenderSync {
    IntegratedVideoRenderSync(
        selectionPolicy: .nearestUseful,
        staleFrameLimitMicroseconds: 100_000,
        renderedFrameAge: SourceValidationMetrics.videoFrameAge,
        staleFramesDropped: 2,
        staleFramesRendered: 0,
        audioHoldEvents: 0
    )
}
