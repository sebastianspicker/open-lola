import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
import OpenLolaIntegrations
// Coordinates release-readiness execution and its result lifecycle, keeping runtime side effects separate from protocol values and validation policy.
import Foundation
/// Simulates bounded recording-writer pressure and reports queue, drop, and stall metrics.
public enum RecordingSideLanePressureSimulator {
    public static func run(
        producedChunkCount: Int,
        queueCapacityChunks: Int,
        writerPattern: [Int]
    ) -> RecordingWriterPressureMetrics {
        var queued = 0
        var written = 0
        var dropped = 0
        var maxQueued = 0
        var stalls = 0
        let pattern = writerPattern.isEmpty ? [1] : writerPattern
        for index in 0..<producedChunkCount {
            if queued < queueCapacityChunks {
                queued += 1
            } else {
                dropped += 1
            }
            let writeBudget = max(0, pattern[index % pattern.count])
            if writeBudget == 0 {
                stalls += 1
            }
            let writes = min(queued, writeBudget)
            queued -= writes
            written += writes
            maxQueued = max(maxQueued, queued)
        }
        return RecordingWriterPressureMetrics(
            simulatedSlowWriter: true,
            producedChunkCount: producedChunkCount,
            writtenChunkCount: written,
            droppedChunkCount: dropped,
            gapMarkerCount: dropped,
            maxQueuedChunks: maxQueued,
            writerStallCount: stalls
        )
    }
}
/// CLI and programmatic input contract for recording-session artifact generation.
public struct RecordingSessionRunConfiguration: Codable, Equatable, Sendable {
    public let integratedBaselinePath: String
    public let durationSeconds: Int
    public let outputDirectory: String
    public let reportPath: String
    public let capture: RecordingMediaCaptureSelection
    public init(
        integratedBaselinePath: String,
        durationSeconds: Int,
        outputDirectory: String,
        reportPath: String,
        capture: RecordingMediaCaptureSelection = .off
    ) {
        self.integratedBaselinePath = integratedBaselinePath
        self.durationSeconds = durationSeconds
        self.outputDirectory = outputDirectory
        self.reportPath = reportPath
        self.capture = capture
    }
    public static func parse(_ arguments: [String]) throws -> RecordingSessionRunConfiguration {
        let values = try KeyValueArgumentParser.parseValues(
            arguments,
            allowed: RecordingSessionRunArgument.all,
            unknown: RecordingSessionRunConfigurationError.unknownArgument,
            duplicate: RecordingSessionRunConfigurationError.duplicateArgument,
            missingValue: RecordingSessionRunConfigurationError.missingValue
        )
        let audioMode = try optionalRecordingRunSwitch(
RecordingSessionRunArgument.recordAudio,
values,
defaultValue: .off
)
        let videoMode = try optionalRecordingRunSwitch(
RecordingSessionRunArgument.recordVideo,
values,
defaultValue: .off
)
        try validateRecordingAudioArguments(mode: audioMode, values: values)
        try validateRecordingVideoArguments(mode: videoMode, values: values)
        let audio = try recordingAudioCaptureSelection(mode: audioMode, values: values)
        let video = try recordingVideoCaptureSelection(mode: videoMode, values: values)
        return RecordingSessionRunConfiguration(
            integratedBaselinePath: try requiredRecordingRunString(
RecordingSessionRunArgument.integratedBaseline,
values
),
            durationSeconds: try requiredRecordingRunPositiveInteger(
RecordingSessionRunArgument.durationSeconds,
values
),
            outputDirectory: try requiredRecordingRunString(RecordingSessionRunArgument.outputDirectory, values),
            reportPath: try requiredRecordingRunString(RecordingSessionRunArgument.report, values),
            capture: RecordingMediaCaptureSelection(audio: audio, video: video)
        )
    }
}
private func recordingAudioCaptureSelection(
    mode: RecordingMediaSwitch,
    values: [String: String]
) throws -> RecordingAudioCaptureSelection {
    guard mode == .on else {
        return RecordingAudioCaptureSelection(
            mode: mode,
            inputUID: nil,
            sampleRateHertz: nil,
            framesPerBuffer: nil,
            channelCount: nil,
            inputChannels: [],
            sampleFormat: try optionalRecordingSampleFormat(values[RecordingSessionRunArgument.sampleFormat])
        )
    }
    let channelCount = try requiredRecordingRunPositiveInteger(RecordingSessionRunArgument.channels, values)
    return RecordingAudioCaptureSelection(
        mode: mode,
        inputUID: try requiredRecordingRunString(RecordingSessionRunArgument.audioInputUID, values),
        sampleRateHertz: try requiredRecordingRunPositiveInteger(RecordingSessionRunArgument.sampleRate, values),
        framesPerBuffer: try requiredRecordingRunPositiveInteger(RecordingSessionRunArgument.frames, values),
        channelCount: channelCount,
        inputChannels: try optionalRecordingChannelMap(
            values[RecordingSessionRunArgument.inputChannels],
            expectedCount: channelCount
        ),
        sampleFormat: try optionalRecordingSampleFormat(values[RecordingSessionRunArgument.sampleFormat])
    )
}
private func recordingVideoCaptureSelection(
    mode: RecordingMediaSwitch,
    values: [String: String]
) throws -> RecordingVideoCaptureSelection {
    guard mode == .on else {
        return RecordingVideoCaptureSelection(
            mode: mode,
            deviceID: nil,
            streamID: try optionalRecordingRunPositiveUInt32(
                RecordingSessionRunArgument.streamID,
                values,
                defaultValue: 100
            ),
            frameRate: 30,
            queueDepth: 1
        )
    }
    return RecordingVideoCaptureSelection(
        mode: mode,
        deviceID: try requiredRecordingRunString(RecordingSessionRunArgument.videoDeviceID, values),
        streamID: try optionalRecordingRunPositiveUInt32(
            RecordingSessionRunArgument.streamID,
            values,
            defaultValue: 100
        ),
        frameRate: try requiredRecordingRunPositiveDouble(RecordingSessionRunArgument.frameRate, values),
        queueDepth: try requiredRecordingRunPositiveInteger(RecordingSessionRunArgument.queueDepth, values)
    )
}
/// Describes failures that prevent recording-session artifact inputs or evidence from satisfying the required validation invariants.
public enum RecordingSessionRunConfigurationError: Error, Equatable, Sendable {
    case missingRequiredArgument(String)
    case missingValue(String)
    case unknownArgument(String)
    case duplicateArgument(String)
    case invalidSampleFormat(String)
    case invalidInteger(argument: String, value: String)
    case invalidDouble(argument: String, value: String)
    case invalidSwitch(argument: String, value: String)
    case invalidChannelMap(String)
    case channelMapCountMismatch(expected: Int, actual: Int)
    case audioArgumentRequiresAudioMode(String)
    case videoArgumentRequiresVideoMode(String)
    case nonPositiveArgument(String)
    case integratedBaselineReadFailed(String)
    case integratedBaselineDecodeFailed(String)
    case unsafeOutputDirectory(String)
    /// The folder holds recorded audio or video, which is never replaced.
    case outputDirectoryHoldsRecording(String)
    case outputDirectoryNotWritable(String)
}
/// Runs the recording-session artifact evaluation from supplied artifacts while retaining their measurement provenance in the resulting report.
public enum RecordingSessionRunner {
    public static func run(
        configuration: RecordingSessionRunConfiguration,
        integratedBaseline: IntegratedAvReport
    ) throws -> RecordingSessionArtifactReport {
        // Refuse an unusable output folder before capturing, so a take is never recorded and then lost.
        try requireWritableRecordingOutput(at: URL(fileURLWithPath: configuration.outputDirectory, isDirectory: true))
        try requireRecordingAudioTakeFitsMemory(configuration)
        let stop = DispatchSemaphore(value: 0)
        let capturesMedia = configuration.capture.audio.mode == .on || configuration.capture.video.mode == .on
        // The first SIGINT/SIGTERM ends both capture waits so the take so far is still written; a second one exits.
        // Kept until the artifacts are written: the take lives only in memory until then.
        let stopMonitor = capturesMedia ? ManagedProcessStopMonitor { number, isRepeat in
            if isRepeat {
                _exit(128 + number)
            }
            stop.signal()
            stop.signal()
        } : nil
        defer { stopMonitor?.invalidate() }
        var capturedMedia = RecordingSessionLiveMediaCapture.capture(configuration: configuration, stop: stop)
        capturedMedia.stopSignalName = stopMonitor?.receivedSignalName
        return try run(
            configuration: configuration,
            integratedBaseline: integratedBaseline,
            capturedMedia: capturedMedia
        )
    }
    public static func run(
        configuration: RecordingSessionRunConfiguration,
        integratedBaseline: IntegratedAvReport,
        capturedMedia: RecordingCapturedMedia
    ) throws -> RecordingSessionArtifactReport {
        let timing = RecordingTakeTiming(capturedMedia, requestedSeconds: configuration.durationSeconds)
        let written = try RecordingMediaArtifactWriter.write(
            outputDirectory: configuration.outputDirectory,
            durationSeconds: configuration.durationSeconds,
            capture: configuration.capture,
            capturedMedia: capturedMedia
        )
        return RecordingSessionArtifactReport(
            metadata: RecordingSessionArtifactReportMetadata(
                id: "m14-recording-session-run",
                title: "Recording side-lane runtime report",
                capturedAt: ISO8601DateFormatter().string(from: Date()),
                runMode: timing.runMode,
                durationSeconds: timing.durationSeconds,
                notes: recordingRunNotes(configuration, capturedMedia, timing: timing, written: written)
            ),
            evidence: RecordingSessionArtifactReportEvidence(
                session: recordingSessionMetadata(capturedMedia),
                sideLane: recordingSideLanePolicy(),
                capture: configuration.capture,
                writerPressure: written.writerPressure,
                mediaImpact: recordingMediaImpact(
                    integratedBaseline: integratedBaseline,
                    capturedAudio: capturedMedia.audio
                ),
                audioArtifact: written.audio,
                videoArtifact: written.video,
                manifest: written.manifest
            ),
            verdict: .partial
        )
    }
}

/// The measured take length; a run that captured nothing, or has no capture times, is not a measurement.
struct RecordingTakeTiming: Equatable {
    var runMode: RecordingSessionRunMode
    var durationSeconds: Double

    init(_ capturedMedia: RecordingCapturedMedia, requestedSeconds: Int) {
        let captured = capturedMedia.audio != nil || capturedMedia.video != nil
        guard let startedAt = capturedMedia.startedAt, let endedAt = capturedMedia.endedAt else {
            runMode = .synthetic
            durationSeconds = Double(requestedSeconds)
            return
        }
        runMode = captured ? .measured : .synthetic
        // A report needs a positive duration, also for a run that did nothing.
        durationSeconds = max(0.001, endedAt.timeIntervalSince(startedAt))
    }
}

private func recordingRunNotes(
    _ configuration: RecordingSessionRunConfiguration,
    _ capturedMedia: RecordingCapturedMedia,
    timing: RecordingTakeTiming,
    written: RecordingWrittenMediaArtifacts
) -> String {
    var notes = [
        "Recording side-lane wrote opted-in raw media artifacts without realtime file I/O. "
            + "Media is held in memory and written after capture ends; writerPressure counts those "
            + "file writes, not a queue drained during capture.",
        "Requested duration: \(configuration.durationSeconds) s; durationSeconds is "
            + (capturedMedia.startedAt == nil || capturedMedia.endedAt == nil
                ? "the requested one because no capture times are known."
                : "the time from capture start to end.")
    ]
    if capturedMedia.audio?.callbackP99Microseconds != nil {
        notes.append("The recording callback times are those of the recorder's own copy callback, not of a session.")
    }
    notes += capturedMedia.audio?.warnings ?? []
    if written.manifest.rootDirectory != configuration.outputDirectory {
        notes.append(
            "The take was written to \(written.manifest.rootDirectory) because \(configuration.outputDirectory) "
                + "holds files that are not replaced."
        )
    }
    return notes.joined(separator: " ")
}

private func recordingSessionMetadata(_ capturedMedia: RecordingCapturedMedia) -> RecordingSessionMetadata {
    let formatter = ISO8601DateFormatter()
    let now = Date()
    return RecordingSessionMetadata(
        sessionId: "m14-recording-session-run",
        profileName: "headless-side-lane",
        configuredBy: "open-lola",
        startedAt: formatter.string(from: capturedMedia.startedAt ?? now),
        endedAt: formatter.string(from: capturedMedia.endedAt ?? now)
    )
}

private func recordingSideLanePolicy() -> RecordingSideLanePolicy {
    RecordingSideLanePolicy(
        fileIOAllowedInRealtimeCallback: false,
        queueFedByCopiedMedia: true,
        writesAsynchronously: true,
        boundedQueueCapacityChunks: 2,
        dropPolicy: .dropAndMarkGap
    )
}

/// Only the baseline and what the recorder measured; this command runs no session, so the rest stays empty.
private func recordingMediaImpact(
    integratedBaseline: IntegratedAvReport,
    capturedAudio: RecordingCapturedAudio?
) -> RecordingMediaImpactMetrics {
    RecordingMediaImpactMetrics(
        audio: RecordingAudioCallbackImpact(
            baselineP99Microseconds: integratedBaseline.audio.integratedCallbackP99Microseconds,
            recordingP99Microseconds: capturedAudio?.callbackP99Microseconds,
            baselineMaxMicroseconds: integratedBaseline.audio.integratedCallbackMaxMicroseconds,
            recordingMaxMicroseconds: capturedAudio?.callbackMaxMicroseconds,
            underruns: capturedAudio?.underruns
        ),
        playout: RecordingPlayoutImpact(
            baselineTargetFrames: integratedBaseline.audio.integratedPlayoutTargetFrames,
            recordingTargetFrames: nil,
            hiddenGrowthDetected: nil
        ),
        videoDrops: RecordingVideoDropImpact(
            beforeRecording: integratedBaseline.video.receiverDroppedFrames,
            duringRecording: nil
        )
    )
}

/// Creates deterministic synthetic recording-session artifact evidence that exercises report validation without claiming physical measurement.
public enum RecordingSessionSyntheticSmoke {
    public static func run() -> RecordingSessionArtifactReport {
        let pressure = RecordingSideLanePressureSimulator.run(
            producedChunkCount: 8,
            queueCapacityChunks: 2,
            writerPattern: [0]
        )
        return RecordingSessionArtifactReport(
            metadata: RecordingSessionArtifactReportMetadata(
                id: "m14-recording-session-synthetic-smoke",
                title: "Synthetic recording side-lane report",
                capturedAt: "2026-05-02T00:00:00Z",
                runMode: .synthetic,
                durationSeconds: 1,
                notes: "Synthetic recording side-lane validation only."
            ),
            evidence: RecordingSessionArtifactReportEvidence(
                session: syntheticRecordingSessionMetadata(),
                sideLane: recordingSideLanePolicy(),
                capture: .off,
                writerPressure: pressure,
                mediaImpact: syntheticRecordingMediaImpact(),
                audioArtifact: .off,
                videoArtifact: .off,
                manifest: syntheticRecordingArtifactManifest()
            ),
            verdict: .partial
        )
    }
}

private func syntheticRecordingSessionMetadata() -> RecordingSessionMetadata {
    RecordingSessionMetadata(
        sessionId: "synthetic-session",
        profileName: "synthetic-side-lane",
        configuredBy: "test",
        startedAt: "2026-05-02T00:00:00Z",
        endedAt: "2026-05-02T00:00:01Z"
    )
}

private func syntheticRecordingMediaImpact() -> RecordingMediaImpactMetrics {
    RecordingMediaImpactMetrics(
        audio: RecordingAudioCallbackImpact(
            baselineP99Microseconds: 80,
            recordingP99Microseconds: 80,
            baselineMaxMicroseconds: 120,
            recordingMaxMicroseconds: 120,
            underruns: 0
        ),
        playout: RecordingPlayoutImpact(
            baselineTargetFrames: 32,
            recordingTargetFrames: 32,
            hiddenGrowthDetected: false
        ),
        videoDrops: RecordingVideoDropImpact(beforeRecording: 0, duringRecording: 0)
    )
}

private func syntheticRecordingArtifactManifest() -> RecordingArtifactManifest {
    RecordingArtifactManifest(
        rootDirectory: "synthetic",
        includesConfigurationMetadata: true,
        includesVerdictMetadata: false,
        entries: [
            RecordingArtifactEntry(
                kind: .manifest,
                relativePath: "manifest.json",
                byteCount: 16,
                checksum: recordingSessionChecksum(Data("synthetic-recording-manifest".utf8))
            )
        ]
    )
}
