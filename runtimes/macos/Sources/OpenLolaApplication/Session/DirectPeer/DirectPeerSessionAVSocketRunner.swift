import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Coordinates direct-peer session execution and its result lifecycle, keeping runtime side effects separate from protocol values and validation policy.
import Darwin
import CoreAudio
import Dispatch
import Foundation
import os

// swiftlint:disable:next identifier_name
let directPeerAVMetricsSnapshotIntervalNanoseconds: UInt64 = 100_000_000

public extension DirectPeerSessionSocketRunner {
    /// Runs one A/V peer until `durationSeconds` elapses, the peer pauses, or `stopRequest` is set.
    ///
    /// A stopped run still tears down normally and returns a PARTIAL report that names the stop signal.
    static func runManualAddressAudioVideo(
        configuration: DirectPeerSessionAVRunConfiguration,
        onReady: (() -> Void)?,
        stopRequest: DirectPeerSessionStopRequest = DirectPeerSessionStopRequest()
    ) throws -> DirectPeerSessionReport {
        try validateAVConfiguration(configuration)
        let readyCallback = DirectPeerAVSessionCallbackBox(onReady)
        return try runDirectPeerAVSessionOnDedicatedThread(previewMode: configuration.preview) {
            try runManualAddressAudioVideoSession(
                configuration: configuration,
                onReady: readyCallback,
                stopRequest: stopRequest
            )
        }
    }
}

private func runManualAddressAudioVideoSession(
    configuration: DirectPeerSessionAVRunConfiguration,
    onReady: DirectPeerAVSessionCallbackBox,
    stopRequest: DirectPeerSessionStopRequest
) throws -> DirectPeerSessionReport {
    let control = try DirectPeerSessionControlSocket.bindIPv4(
        host: configuration.manual.localHost,
        port: configuration.manual.controlPort,
        receiveTimeoutSeconds: configuration.manual.timeoutSeconds
    )
    defer { control.close() }

    var runner = try makeManualAVPeerSessionRunner(configuration: configuration, control: control)
    defer { runner.shutdown(reason: "manual-address audio-video run complete") }
    let resourceRecorder = DirectPeerSessionResourceRecorder()
    resourceRecorder.start(attachingTo: &runner)
    defer { resourceRecorder.sampler.stop() }
    onReady.invoke()

    let session = DirectPeerManualAVSession(
        control: control,
        remoteControl: manualAVRemoteControlEndpoint(configuration),
        configuration: configuration,
        stopRequest: stopRequest
    )
    let avRuntime: DirectPeerSessionAVRuntimeResult
    switch configuration.manual.role {
    case .initiator:
        avRuntime = try runManualAVInitiator(runner: &runner, session: session)
    case .responder:
        avRuntime = try runManualAVResponder(runner: &runner, session: session)
    }
    // A run that ended early reports what moved so far; the useful-media gate applies to full-length runs only.
    if !stopRequest.isRequested, runner.peerReportedError == nil, avRuntime.deviceFault == nil {
        try validateUsefulMediaMoved(runtime: avRuntime, policy: configuration.qualityPolicy)
    }

    return stopRequest.annotating(annotatingEarlyEnd(
        try buildAVReport(
            configuration: configuration,
            runner: runner,
            control: control,
            runtime: avRuntime,
            resourceRecorder: resourceRecorder
        ),
        peerError: runner.peerReportedError,
        runtime: avRuntime
    ))
}

private func annotatingEarlyEnd(
    _ report: DirectPeerSessionReport,
    peerError: SessionErrorMessage?,
    runtime: DirectPeerSessionAVRuntimeResult
) -> DirectPeerSessionReport {
    var annotated = report
    if let deviceFault = runtime.deviceFault {
        annotated.verdict = .fail
        annotated.notes += " The session ended early: \(deviceFault)."
    }
    if let peerError {
        annotated.verdict = .fail
        annotated.notes += " The peer ended the session with an error: \(directPeerOneLine(peerError.message))"
    }
    if let silenceNote = runtime.peerSilenceNote {
        annotated.notes += " \(silenceNote)"
    }
    return annotated
}

/// Sockets, configuration and stop flag shared by the control and media phases of one A/V peer run.
private struct DirectPeerManualAVSession {
    var control: DirectPeerSessionControlSocket
    var remoteControl: SessionNetworkEndpoint
    var configuration: DirectPeerSessionAVRunConfiguration
    var stopRequest: DirectPeerSessionStopRequest
}

func validateAVConfiguration(_ configuration: DirectPeerSessionAVRunConfiguration) throws {
    try validateAVTimingAndBufferPolicy(configuration)
    try configuration.manual.validateManualNetworkShape()
    try validateAVDeviceIdentifiers(configuration)
    try validateAVVideoConfiguration(configuration)
    try validateAVAudioTransportConfiguration(configuration)
    try validateProductionAVPreflight(configuration)
}

private func validateAVTimingAndBufferPolicy(_ configuration: DirectPeerSessionAVRunConfiguration) throws {
    _ = try DirectPeerSessionAVBufferPolicy.resolve(
        avProfile: configuration.avProfile,
        rxBufferProfile: configuration.rxBufferProfile,
        framesPerPacket: configuration.framesPerPacket,
        sampleRateHertz: configuration.sampleRateHertz
    )
    _ = try DirectPeerVideoPacketBudget.validate(configuration)
    guard configuration.durationSeconds > 0 else {
        throw DirectPeerSessionSocketRunnerError.invalidTimeoutSeconds(configuration.durationSeconds)
    }
    guard UInt64(configuration.durationSeconds) <= UInt64.max / 1_000_000_000 else {
        throw DirectPeerSessionSocketRunnerError.invalidTimeoutSeconds(configuration.durationSeconds)
    }
}

private func validateAVDeviceIdentifiers(_ configuration: DirectPeerSessionAVRunConfiguration) throws {
    guard !configuration.audioDeviceUID.isEmpty, !configuration.inputDeviceUID.isEmpty else {
        throw DirectPeerSessionAVRuntimeError.missingAudioDeviceUID
    }
    guard !configuration.outputDeviceUID.isEmpty else {
        throw DirectPeerSessionAVRuntimeError.missingOutputDeviceUID
    }
    guard !configuration.videoDeviceID.isEmpty else {
        throw DirectPeerSessionSocketRunnerError.missingExpectedControlMessage("--video-device-id")
    }
}

private func validateAVVideoConfiguration(_ configuration: DirectPeerSessionAVRunConfiguration) throws {
    guard configuration.videoWidth > 0 else {
        throw DirectPeerSessionAVRuntimeError.avFoundationCaptureStartFailed("invalid video width")
    }
    guard configuration.videoHeight > 0 else {
        throw DirectPeerSessionAVRuntimeError.avFoundationCaptureStartFailed("invalid video height")
    }
    guard directPeerNormalizedVideoPixelFormat(configuration.videoPixelFormat) == "bgra8" else {
        throw DirectPeerSessionAVRuntimeError.avFoundationCaptureStartFailed("unsupported video pixel format")
    }
    guard configuration.videoFrameRate > 0 else {
        throw DirectPeerSessionAVRuntimeError.invalidVideoFrameRate(configuration.videoFrameRate)
    }
}

private func validateAVAudioTransportConfiguration(_ configuration: DirectPeerSessionAVRunConfiguration) throws {
    switch configuration.audioTransport {
    case .openLolaRaw:
        break
    case .openLolaOpusCeltLowDelay:
        do {
            try OpusCELTLowDelayCodecValidation.validate(
                sampleRateHertz: configuration.sampleRateHertz,
                frameCount: configuration.framesPerPacket,
                sampleFormat: configuration.sampleFormat,
                channelCount: configuration.manual.audioChannelCount
            )
        } catch {
            throw DirectPeerSessionAVRuntimeError.unsupportedAudioCompressionShape("\(error)")
        }
    case .aes67ST2110L24:
        guard configuration.sampleRateHertz == AES67ST2110L24Profile.clockRateHertz,
              AES67ST2110L24Profile.packetTime(
                  forFramesPerPacket: configuration.framesPerPacket
              ) != nil,
              configuration.sampleFormat == .float32LittleEndian,
              configuration.manual.audioChannelCount == AES67ST2110L24Profile.channelCount else {
            throw DirectPeerSessionAVRuntimeError.unsupportedAudioCompressionShape(
                "aes67-st2110-l24 requires 48000 Hz, 48 or 6 frames, float32, and 2 channels"
            )
        }
    }
}

private func validateProductionAVPreflight(_ configuration: DirectPeerSessionAVRunConfiguration) throws {
    if configuration.mediaSourceMode == .production {
        let inventory = try CoreAudioInventoryReader().capture()
        let graphConfiguration = try audioGraphConfiguration(for: configuration)
        let preflight = try DirectPeerRealtimeAudioGraph.preflight(
            configuration: graphConfiguration,
            inventory: inventory
        )
        if configuration.avProfile == .fastest, !preflight.canStart {
            throw productionPreflightFailure(preflight, configuration: configuration)
        }
    }
}

/// Names the first real mismatch (sample rate, duplex, frame size, channels) the preflight found.
private func productionPreflightFailure(
    _ preflight: DirectPeerRealtimeAudioGraphPreflight,
    configuration: DirectPeerSessionAVRunConfiguration
) -> DirectPeerAudioGraphError {
    let uid = configuration.audioDeviceUID
    if !preflight.sampleRateSupported {
        return .unsupportedSampleRate(uid: uid, sampleRateHertz: configuration.sampleRateHertz)
    }
    if !preflight.fullDuplexSupported {
        return .deviceNotFullDuplex(uid)
    }
    if !preflight.frameSizeSupported {
        return .unsupportedFrameSize(uid: uid, framesPerBuffer: configuration.framesPerPacket)
    }
    if let device = preflight.device, configuration.inputChannels.count > device.inputChannelCount {
        return .channelMapOutOfRange(
            scope: .input,
            index: configuration.inputChannels.count - 1,
            available: device.inputChannelCount
        )
    }
    if let device = preflight.outputDevice, configuration.outputChannels.count > device.outputChannelCount {
        return .channelMapOutOfRange(
            scope: .output,
            index: configuration.outputChannels.count - 1,
            available: device.outputChannelCount
        )
    }
    return .unsupportedFrameSize(uid: uid, framesPerBuffer: configuration.framesPerPacket)
}

private func validateAcceptedVideoStream(
    configuration: DirectPeerSessionAVRunConfiguration,
    accepted: SessionConfiguration?
) throws {
    guard let stream = accepted?.videoStreams.first(where: { $0.id == configuration.videoStreamID }) else {
        throw DirectPeerSessionAVRuntimeError.acceptedVideoStreamMismatch("missing video stream")
    }
    let pixelFormat = directPeerNormalizedVideoPixelFormat(configuration.videoPixelFormat)
    guard stream.resolution.width == configuration.videoWidth else {
        throw DirectPeerSessionAVRuntimeError.acceptedVideoStreamMismatch("video width")
    }
    guard stream.resolution.height == configuration.videoHeight else {
        throw DirectPeerSessionAVRuntimeError.acceptedVideoStreamMismatch("video height")
    }
    guard acceptedVideoFrameRateMatchesConfiguration(stream, configuration: configuration) else {
        throw DirectPeerSessionAVRuntimeError.acceptedVideoStreamMismatch("video frame rate")
    }
    guard stream.pixelFormat.rawValue == pixelFormat else {
        throw DirectPeerSessionAVRuntimeError.acceptedVideoStreamMismatch("video pixel format")
    }
    guard stream.transportFormat == configuration.videoCompression.transportFormat,
          stream.payloadType == configuration.videoCompression.payloadType else {
        throw DirectPeerSessionAVRuntimeError.acceptedVideoStreamMismatch("video compression")
    }
}

private func validateAcceptedAudioStream(
    configuration: DirectPeerSessionAVRunConfiguration,
    accepted: SessionConfiguration?
) throws {
    guard let stream = accepted?.audioStreams.first(where: { $0.id == 1 }) else {
        throw DirectPeerSessionAVRuntimeError.unsupportedAudioCompressionShape("missing accepted audio stream")
    }
    guard stream.payloadType == configuration.audioTransport.payloadType else {
        throw DirectPeerSessionAVRuntimeError.unsupportedAudioCompressionShape("accepted audio transport")
    }
}

private func acceptedVideoFrameRateMatchesConfiguration(
    _ stream: VideoStreamDescription,
    configuration: DirectPeerSessionAVRunConfiguration
) -> Bool {
    stream.frameRate.denominator > 0 &&
        stream.frameRate.numerator == configuration.videoFrameRate * stream.frameRate.denominator
}

private func makeManualAVPeerSessionRunner(
    configuration: DirectPeerSessionAVRunConfiguration,
    control: DirectPeerSessionControlSocket
) throws -> PeerSessionRunner {
    try PeerSessionRunner.boundIPv4(PeerSessionIPv4BindingRequest(
        peerID: configuration.manual.localPeerID,
        remotePeerID: configuration.manual.remotePeerID,
        localHost: configuration.manual.localHost,
        controlEndpoint: control.endpoint,
        audioPort: configuration.manual.audioPort,
        videoPort: configuration.manual.videoPort,
        metricsPort: configuration.manual.metricsPort,
        audioChannelCount: configuration.manual.audioChannelCount,
        dscp: configuration.manual.dscp
    ))
}

private func manualAVRemoteControlEndpoint(
    _ configuration: DirectPeerSessionAVRunConfiguration
) -> SessionNetworkEndpoint {
    SessionNetworkEndpoint(
        host: configuration.manual.remoteHost,
        port: configuration.manual.remoteControlPort
    )
}

private func runManualAVInitiator(
    runner: inout PeerSessionRunner,
    session: DirectPeerManualAVSession
) throws -> DirectPeerSessionAVRuntimeResult {
    var setup = DirectPeerSetupExchange(control: session.control, remote: session.remoteControl, role: .initiator)
    try DirectPeerSessionSocketRunner.completeInitiatorControlHandshake(runner: &runner, setup: &setup) {
        try makeManualAVSessionProposal(runner: &$0, configuration: session.configuration)
    }
    return try finishManualAVSession(runner: &runner, setup: &setup, session: session)
}

private func makeManualAVSessionProposal(
    runner: inout PeerSessionRunner,
    configuration: DirectPeerSessionAVRunConfiguration
) throws -> SessionControlMessage {
    var request = PeerSessionAVProposalRequest()
    request.sampleRateHertz = configuration.sampleRateHertz
    request.framesPerPacket = configuration.framesPerPacket
    request.sampleFormat = configuration.sampleFormat
    request.audioTransport = configuration.audioTransport
    request.audioChannelCount = configuration.manual.audioChannelCount
    request.videoStreamID = configuration.videoStreamID
    request.videoWidth = configuration.videoWidth
    request.videoHeight = configuration.videoHeight
    request.videoPixelFormat = configuration.videoPixelFormat
    request.videoCompression = configuration.videoCompression
    request.videoFrameRate = configuration.videoFrameRate
    request.avProfile = configuration.avProfile
    request.rxBufferProfile = configuration.rxBufferProfile
    return try runner.makeAudioVideoSessionProposal(request)
}

private func runManualAVResponder(
    runner: inout PeerSessionRunner,
    session: DirectPeerManualAVSession
) throws -> DirectPeerSessionAVRuntimeResult {
    var setup = DirectPeerSetupExchange(control: session.control, remote: session.remoteControl, role: .responder)
    try DirectPeerSessionSocketRunner.completeResponderControlHandshake(runner: &runner, setup: &setup) {
        try validateAcceptedStreams(configuration: session.configuration, accepted: $0)
    }
    return try finishManualAVSession(runner: &runner, setup: &setup, session: session)
}

private func validateAcceptedStreams(
    configuration: DirectPeerSessionAVRunConfiguration,
    accepted: SessionConfiguration?
) throws {
    try validateAcceptedAudioStream(configuration: configuration, accepted: accepted)
    try validateAcceptedVideoStream(configuration: configuration, accepted: accepted)
}

private func finishManualAVSession(
    runner: inout PeerSessionRunner,
    setup: inout DirectPeerSetupExchange,
    session: DirectPeerManualAVSession
) throws -> DirectPeerSessionAVRuntimeResult {
    let control = session.control
    let remoteControl = session.remoteControl
    try validateAcceptedStreams(configuration: session.configuration, accepted: runner.acceptedConfiguration)
    try DirectPeerSessionSocketRunner.publishAndExchangeAudioMetadata(runner: &runner, setup: &setup)
    try DirectPeerSessionSocketRunner.startAndExchangeMediaStart(runner: &runner, setup: &setup)
    do {
        return try runAVMediaLoops(runner: &runner, session: session)
    } catch {
        // The error itself can name a device UID, often with a serial number, so it stays on this computer.
        sendDirectPeerAVSessionError(
            "its audio or video could not run; the cause is in the output on that computer",
            runner: runner, control: control, remoteControl: remoteControl
        )
        throw error
    }
}

private func runAVMediaLoops(
    runner: inout PeerSessionRunner,
    session: DirectPeerManualAVSession
) throws -> DirectPeerSessionAVRuntimeResult {
    let control = session.control
    let remoteControl = session.remoteControl
    let configuration = session.configuration
    // From here a stop runs the pause exchange and resource teardown below instead of exiting at once.
    session.stopRequest.markMediaStarted()
    var resources = try makeDirectPeerAVMediaLoopResources(configuration)
    var lifecycle = DirectPeerAVMediaLoopLifecycle()
    defer { stopDirectPeerAVMediaLoopResources(resources, lifecycle: lifecycle) }

    try startDirectPeerAVMediaLoopProductionResources(
        resources: resources,
        lifecycle: &lifecycle,
        configuration: configuration
    )
    let timing = try DirectPeerAVMediaLoopTiming(configuration: configuration)
    var state = try DirectPeerAVMediaLoopState(configuration: configuration, timing: timing)
    if configuration.mediaSourceMode == .production {
        state.videoFormat = resources.liveVideoSource.videoFormat
    }

    let iterationContext = DirectPeerAVMediaLoopIterationContext(
        control: control,
        remoteControl: remoteControl,
        configuration: configuration,
        timing: timing
    )
    var stopReason: DirectPeerAVControlStopReason?
    var silence = DirectPeerAVPeerSilence(startNanoseconds: DispatchTime.now().uptimeNanoseconds)
    state.captureBaseline = DirectPeerAVCaptureCounterBaseline(
        audioGraph: resources.audioGraph,
        discardBacklog: configuration.avProfile == .fastest && configuration.rxBufferProfile == .direct
    )
    let deviceWatch = makeDirectPeerAVDeviceWatch(
        resources.audioGraph, isStarted: lifecycle.audioGraphStarted, role: configuration.manual.role
    )
    var deviceFault: DirectPeerAudioDeviceFault?
    // A stop request ends the loop as if the duration had elapsed, so the pause exchange and teardown still run.
    while DispatchTime.now().uptimeNanoseconds < timing.deadlineNanoseconds, !session.stopRequest.isRequested {
        deviceFault = deviceWatch?.fault(nowNanoseconds: DispatchTime.now().uptimeNanoseconds)
        if deviceFault != nil {
            break
        }
        stopReason = try runDirectPeerAVMediaLoopIteration(
            runner: &runner,
            resources: &resources,
            state: &state,
            context: iterationContext
        )
        silence.observe(
            arrivals: control.receivedDatagrams + runner.metrics.mediaPacketsReceived
                + runner.metrics.remoteMetricsMessagesReceived + runner.metrics.timingProbePacketsReceived,
            nowNanoseconds: DispatchTime.now().uptimeNanoseconds
        )
        if stopReason != nil {
            break
        }
    }
    let peerSilenceNote = silence.note(endNanoseconds: DispatchTime.now().uptimeNanoseconds)
    // Media quality is measured while media moved, not during the pause exchange below.
    accumulateDirectPeerAVAudioGraphRuntimeCounters(
        resources.audioGraph,
        captureBaseline: state.captureBaseline,
        underrunBaselineBlocks: state.audioRXState.underrunBaselineBlocks,
        into: &state.metrics
    )
    runner.closeOpenReceiveSequences()
    if let deviceFault {
        sendDirectPeerAVSessionError(
            deviceFault.peerDescription, runner: runner, control: control, remoteControl: remoteControl
        )
    } else if stopReason != .terminal {
        try DirectPeerSessionSocketRunner.exchangeMediaPauseForStopBoundary(
            runner: &runner,
            control: control,
            remoteControl: remoteControl,
            peerMediaPauseReceived: stopReason == .peerMediaPause,
            reason: session.stopRequest.signalName.map { "audio-video run stopped by signal (\($0))" }
                ?? "audio-video run duration complete"
        )
    }
    finishDirectPeerAVMediaLoop(resources: &resources, state: &state)
    return DirectPeerSessionAVRuntimeResult(
        metrics: state.metrics,
        videoFormat: state.videoFormat,
        receiveProof: state.receiveProof,
        peerSilenceNote: peerSilenceNote,
        deviceFault: deviceFault
    )
}

#if DEBUG
/// Replaces the device watch of a peer, so that tests can lose a device that does not exist.
enum DirectPeerAVDeviceWatchTesting {
    nonisolated(unsafe) static var makeWatch: ((DirectPeerSessionManualRole) -> DirectPeerAudioDeviceWatch?)?
}
#endif

/// A lost or reconfigured device ends the run early: the peer is told, and the report fails with the reason.
private func makeDirectPeerAVDeviceWatch(
    _ audioGraph: DirectPeerRealtimeAudioGraph,
    isStarted: Bool,
    role: DirectPeerSessionManualRole
) -> DirectPeerAudioDeviceWatch? {
    #if DEBUG
    if let makeWatch = DirectPeerAVDeviceWatchTesting.makeWatch {
        return makeWatch(role)
    }
    #endif
    return isStarted ? audioGraph.makeDeviceWatch(nowNanoseconds: DispatchTime.now().uptimeNanoseconds) : nil
}
