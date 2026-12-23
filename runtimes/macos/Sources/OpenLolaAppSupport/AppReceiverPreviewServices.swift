// Supplies receiver-preview lifecycle services, keeping camera and audio setup outside SwiftUI state ownership.
import AppKit
@preconcurrency import AVFoundation
import COpenLolaAtomics
import CoreAudio
import Foundation
import Observation
import OpenLolaCore
import SwiftUI
import os

/// The system permission a capture needs; tests replace it so that nothing prompts.
struct AppCapturePermission {
    var status: @MainActor () -> AVAuthorizationStatus
    var request: @MainActor (@escaping @Sendable (Bool) -> Void) -> Void

    static let camera = AppCapturePermission(
        status: { AVCaptureDevice.authorizationStatus(for: .video) },
        request: { AVCaptureDevice.requestAccess(for: .video, completionHandler: $0) }
    )
    static let microphone = AppCapturePermission(
        status: { AVCaptureDevice.authorizationStatus(for: .audio) },
        request: { AVCaptureDevice.requestAccess(for: .audio, completionHandler: $0) }
    )
}

@MainActor
@Observable
final class AppVideoPreviewController {
    var status = "Video preview idle." {
        didSet { onStatusChange?() }
    }
    var phase: AppPreviewReceiverState.Phase = .idle {
        didSet { onStatusChange?() }
    }

    @ObservationIgnored private let queue: DispatchQueue
    @ObservationIgnored private let permission: AppCapturePermission
    @ObservationIgnored private let startCapture: @Sendable (String) throws -> AppStartedVideoPreview
    @ObservationIgnored private let faultMonitor: AppVideoFaultMonitor
    /// Observers of the current session; a stop removes them.
    @ObservationIgnored private var observation: AppCaptureObservation?
    /// The generation the capture queue may still start; a stop moves it on before the queue gets there.
    @ObservationIgnored private let wantedGeneration = OSAllocatedUnfairLock(initialState: 0)
    @ObservationIgnored private var session: AVCaptureSession?
    @ObservationIgnored weak var previewLayer: AVCaptureVideoPreviewLayer?
    @ObservationIgnored private var previewGeneration = 0
    @ObservationIgnored var onStatusChange: (() -> Void)?

    init(
        permission: AppCapturePermission = .camera,
        queue: DispatchQueue = DispatchQueue(label: "de.hfmt.open-lola.app.video-preview"),
        startCapture: @escaping @Sendable (String) throws -> AppStartedVideoPreview = makeStartedVideoPreview,
        faultMonitor: AppVideoFaultMonitor = .notifications()
    ) {
        self.faultMonitor = faultMonitor
        self.permission = permission
        self.queue = queue
        self.startCapture = startCapture
    }

    func attach(_ layer: AVCaptureVideoPreviewLayer) {
        previewLayer = layer
        layer.videoGravity = .resizeAspect
        layer.session = session
    }

    func start(deviceID: String?, enabled: Bool) {
        stop()
        guard enabled else {
            phase = .disabled
            status = "Video preview disabled."
            return
        }
        guard let deviceID, !deviceID.isEmpty else {
            phase = .failed
            status = AppPreviewSetupRecoveryCopy.noVideoDeviceSelected
            return
        }

        switch permission.status() {
        case .authorized:
            startAuthorized(deviceID: deviceID)
        case .notDetermined:
            phase = .starting
            status = "Camera permission requested."
            let requested = previewGeneration
            permission.request { [weak self] granted in
                Task { @MainActor [weak self] in
                    // An answer that arrives after a stop or a newer start changes nothing.
                    guard let self, self.previewGeneration == requested else {
                        return
                    }
                    if granted {
                        self.startAuthorized(deviceID: deviceID)
                    } else {
                        self.setDeniedStatus()
                    }
                }
            }
        case .denied, .restricted:
            setDeniedStatus()
        @unknown default:
            phase = .failed
            status = AppPreviewSetupRecoveryCopy.cameraPermissionUnknown
        }
    }

    func stop() {
        previewGeneration += 1
        let stopped = previewGeneration
        wantedGeneration.withLock { $0 = stopped }
        observation?.cancel()
        observation = nil
        releaseSession()
        phase = .idle
        status = "Video preview idle."
    }

    private func releaseSession() {
        let currentSession = session
        session = nil
        previewLayer?.session = nil
        queue.async {
            currentSession?.stopRunning()
        }
    }

    private func startAuthorized(deviceID: String) {
        previewGeneration += 1
        let generation = previewGeneration
        phase = .starting
        status = "Video preview starting."
        wantedGeneration.withLock { $0 = generation }
        queue.async { [weak self, startCapture, wantedGeneration] in
            guard wantedGeneration.withLock({ $0 }) == generation else {
                return
            }
            do {
                let preview = try startCapture(deviceID)
                Task { @MainActor [weak self] in
                    self?.finishStartedPreview(preview, deviceID: deviceID, generation: generation)
                }
            } catch {
                Task { @MainActor [weak self] in
                    self?.failPreviewStart(error, generation: generation)
                }
            }
        }
    }

    private func finishStartedPreview(_ preview: AppStartedVideoPreview, deviceID: String, generation: Int) {
        guard previewGeneration == generation else {
            queue.async {
                preview.session.stopRunning()
            }
            return
        }
        session = preview.session
        previewLayer?.session = preview.session
        phase = .active
        status = "Live video preview: \(preview.deviceName)"
        observation = faultMonitor.observe(preview.session, deviceID) { [weak self] fault in
            Task { @MainActor [weak self] in
                self?.handle(fault, generation: generation)
            }
        }
    }

    /// Only a fault of the session that is running now counts; nothing starts again by itself.
    private func handle(_ fault: AppCaptureFault, generation: Int) {
        guard previewGeneration == generation else {
            return
        }
        let reason: String
        switch fault {
        case .runtimeError(let message):
            reason = "capture error: \(message)"
        case .interrupted:
            reason = "the capture was interrupted."
        case .interruptionEnded:
            guard phase == .failed else {
                return
            }
            reason = "the capture was interrupted. The interruption has ended."
        case .disconnected:
            reason = "the camera was disconnected."
        case .streamChanged:
            return
        }
        releaseSession()
        // After an interruption the observers stay, so that its end can still be reported.
        if fault != .interrupted, fault != .interruptionEnded {
            observation?.cancel()
            observation = nil
        }
        phase = .failed
        status = "Video preview stopped: \(reason) Turn Video Preview off and on to restart it."
    }

    private func failPreviewStart(_ error: Error, generation: Int) {
        guard previewGeneration == generation else {
            return
        }
        phase = .failed
        switch error {
        case AppVideoPreviewStartError.missingDevice:
            status = AppPreviewSetupRecoveryCopy.selectedVideoDeviceUnavailable
        case AppVideoPreviewStartError.cannotAddSelectedInput:
            status = "Video preview unavailable: cannot add selected input."
        case AppVideoPreviewStartError.sessionDidNotStart:
            status = "Video preview unavailable: capture session did not start."
        default:
            status = "Video preview unavailable: \(error)"
        }
    }

    private func setDeniedStatus() {
        phase = .failed
        status = AppPreviewSetupRecoveryCopy.cameraDenied
    }
}

struct AppStartedVideoPreview: @unchecked Sendable {
    let deviceName: String
    let session: AVCaptureSession
}

private enum AppVideoPreviewStartError: Error {
    case missingDevice
    case cannotAddSelectedInput
    case sessionDidNotStart
}

private func makeStartedVideoPreview(_ deviceID: String) throws -> AppStartedVideoPreview {
    guard let device = AVCaptureDevice(uniqueID: deviceID) else {
        throw AppVideoPreviewStartError.missingDevice
    }
    let input = try AVCaptureDeviceInput(device: device)
    let session = AVCaptureSession()
    try configureVideoPreviewSession(session, input: input)
    session.startRunning()
    guard session.isRunning else {
        throw AppVideoPreviewStartError.sessionDidNotStart
    }
    return AppStartedVideoPreview(deviceName: device.localizedName, session: session)
}

private func configureVideoPreviewSession(
    _ session: AVCaptureSession,
    input: AVCaptureDeviceInput
) throws {
    session.beginConfiguration()
    defer { session.commitConfiguration() }
    guard session.canAddInput(input) else {
        throw AppVideoPreviewStartError.cannotAddSelectedInput
    }
    session.addInput(input)
}

struct AppVideoPreviewLayerView: NSViewRepresentable {
    let controller: AppVideoPreviewController

    func makeNSView(context: Context) -> AppVideoPreviewNSView {
        let view = AppVideoPreviewNSView()
        controller.attach(view.previewLayer)
        return view
    }

    func updateNSView(_ nsView: AppVideoPreviewNSView, context: Context) {
        controller.attach(nsView.previewLayer)
    }
}

final class AppVideoPreviewNSView: NSView {
    let previewLayer = AVCaptureVideoPreviewLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer = previewLayer
    }

    required init?(coder: NSCoder) {
        nil
    }
}

@MainActor
@Observable
final class AppAudioLevelMeter {
    var status = "Audio meter idle." {
        didSet { onStatusChange?() }
    }
    var phase: AppPreviewReceiverState.Phase = .idle {
        didSet { onStatusChange?() }
    }
    var levels: [Double] = []
    var channelCount = 0

    @ObservationIgnored private let permission: AppCapturePermission
    @ObservationIgnored private let tap: any AppInputMeterTapping
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let deviceMonitor: AppInputDeviceMonitor
    @ObservationIgnored private var observation: AppCaptureObservation?
    @ObservationIgnored var onStatusChange: (() -> Void)?

    init(
        permission: AppCapturePermission = .microphone,
        tap: any AppInputMeterTapping = AppCoreAudioInputMeterTap(),
        deviceMonitor: AppInputDeviceMonitor = .coreAudio()
    ) {
        self.permission = permission
        self.tap = tap
        self.deviceMonitor = deviceMonitor
    }

    func start(inputUID: String?, enabled: Bool) {
        stop()
        guard enabled else {
            phase = .disabled
            status = "Audio meter disabled."
            return
        }
        guard let inputUID, !inputUID.isEmpty else {
            phase = .failed
            status = AppPreviewSetupRecoveryCopy.noAudioInputSelected
            return
        }

        switch permission.status() {
        case .authorized:
            startAuthorized(inputUID: inputUID)
        case .notDetermined:
            phase = .starting
            status = "Microphone permission requested."
            let requested = generation
            permission.request { [weak self] granted in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == requested else {
                        return
                    }
                    if granted {
                        self.startAuthorized(inputUID: inputUID)
                    } else {
                        self.setDeniedStatus()
                    }
                }
            }
        case .denied, .restricted:
            setDeniedStatus()
        @unknown default:
            phase = .failed
            status = AppPreviewSetupRecoveryCopy.microphonePermissionUnknown
        }
    }

    func stop() {
        generation += 1
        release()
        phase = .idle
        status = "Audio meter idle."
    }

    private func release() {
        timer?.invalidate()
        timer = nil
        observation?.cancel()
        observation = nil
        tap.stop()
        levels = []
        channelCount = 0
    }

    private func startAuthorized(inputUID: String) {
        do {
            try tap.start(inputUID: inputUID)
            phase = .active
            status = "Live input meter: \(inputUID)"
            timer = Timer.scheduledTimer(
                timeInterval: 0.08,
                target: AppAudioLevelMeterTimerTarget(meter: self),
                selector: #selector(AppAudioLevelMeterTimerTarget.updateLevels(_:)),
                userInfo: nil,
                repeats: true
            )
            let started = generation
            observation = try deviceMonitor.observe(inputUID) { [weak self] fault in
                Task { @MainActor [weak self] in
                    self?.handle(fault, generation: started)
                }
            }
        } catch {
            release()
            phase = .failed
            status = "Audio meter unavailable: \(error)"
        }
    }

    /// Only a fault of the capture that is running now counts; nothing starts again by itself.
    private func handle(_ fault: AppCaptureFault, generation faulted: Int) {
        guard generation == faulted, phase == .active else {
            return
        }
        release()
        phase = .failed
        let reason = fault == .streamChanged
            ? "the input device changed its streams."
            : "the input device is no longer there."
        status = "Audio meter stopped: \(reason) Turn Audio Preview off and on to restart it."
    }

    private func setDeniedStatus() {
        phase = .failed
        status = AppPreviewSetupRecoveryCopy.microphoneDenied
    }

    func updateLevels() {
        guard phase == .active else {
            return
        }
        let snapshot = tap.snapshot()
        if levels != snapshot.levels {
            levels = snapshot.levels
        }
        if channelCount != snapshot.channelCount {
            channelCount = snapshot.channelCount
        }
    }
}

enum AppPreviewSetupRecoveryCopy {
    static let noVideoDeviceSelected =
        "No video device selected. Open Devices, choose a video device, or refresh inventory."
    static let selectedVideoDeviceUnavailable =
        "Selected video device unavailable. Refresh inventory or choose another video device in Devices."
    static let cameraDenied =
        "Camera permission denied or restricted. Enable Camera for Open LoLa in macOS System Settings "
            + "> Privacy & Security, then restart preview."
    static let cameraPermissionUnknown =
        "Camera permission state unknown. Check macOS System Settings > Privacy & Security, then restart preview."
    static let noAudioInputSelected =
        "No audio input selected. Open Devices, choose an audio input, or refresh inventory."
    static let microphoneDenied =
        "Microphone permission denied or restricted. Enable Microphone for Open LoLa in macOS System Settings "
            + "> Privacy & Security, then restart preview."
    static let microphonePermissionUnknown =
        "Microphone permission state unknown. Check macOS System Settings > Privacy & Security, then restart preview."
}

@MainActor
private final class AppAudioLevelMeterTimerTarget: NSObject {
    weak var meter: AppAudioLevelMeter?

    init(meter: AppAudioLevelMeter) {
        self.meter = meter
    }

    @objc func updateLevels(_ timer: Timer) {
        guard let meter else {
            timer.invalidate()
            return
        }
        meter.updateLevels()
    }
}
