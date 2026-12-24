// Owns observable receiver-preview state and its UI, keeping preview lifecycle separate from the main operator surface.
import Observation
import OpenLolaCore
import SwiftUI

@MainActor
@Observable
final class AppPreviewReceiverState {
    enum Phase: String {
        case idle
        case starting
        case active
        case disabled
        case degraded
        case failed
    }

    enum WindowPhase: String {
        case notRequested
        case requested
        case visible
        case hidden
    }

    var audioPreviewEnabled = true
    var videoPreviewEnabled = true
    var showSafeFrame = true
    var videoScale = 1.0
    var receiverStatus = "Ready."
    var previewPhase: Phase = .idle
    var previewWindowPhase: WindowPhase = .notRequested

    var verifiedReceiverStatus: String {
        switch verifiedPreviewPhase {
        case .active:
            return "The preview is running."
        case .starting:
            return "The preview is starting."
        case .disabled:
            return "The preview is off."
        case .degraded:
            return "The preview works only in part."
        case .failed:
            return failedPreviewStatus
        case .idle:
            return receiverStatus
        }
    }

    var previewWindowStatus: String {
        AppPreviewWindowStatusPolicy.status(phase: previewWindowPhase)
    }

    // Service objects publish through explicit status sampling in this state.
    @ObservationIgnored let videoPreviewController: AppVideoPreviewController
    @ObservationIgnored let audioLevelMeter: AppAudioLevelMeter
    @ObservationIgnored private var previewSessionActive = false

    init(
        audioPreviewEnabled: Bool = true,
        videoPreviewEnabled: Bool = true,
        showSafeFrame: Bool = true,
        videoScale: Double = 1.0,
        videoPreviewController: AppVideoPreviewController = AppVideoPreviewController(),
        audioLevelMeter: AppAudioLevelMeter = AppAudioLevelMeter()
    ) {
        self.videoPreviewController = videoPreviewController
        self.audioLevelMeter = audioLevelMeter
        self.audioPreviewEnabled = audioPreviewEnabled
        self.videoPreviewEnabled = videoPreviewEnabled
        self.showSafeFrame = showSafeFrame
        self.videoScale = videoScale
        videoPreviewController.onStatusChange = { [weak self] in
            self?.reconcilePreviewPhase()
        }
        audioLevelMeter.onStatusChange = { [weak self] in
            self?.reconcilePreviewPhase()
        }
    }

    func startReceiverPreview(
        audioInputUID: String?,
        videoDeviceID: String?
    ) {
        guard audioPreviewEnabled || videoPreviewEnabled else {
            previewSessionActive = false
            previewPhase = .disabled
            receiverStatus = verifiedReceiverStatus
            videoPreviewController.stop()
            audioLevelMeter.stop()
            return
        }
        previewSessionActive = true
        previewPhase = .starting
        receiverStatus = "The preview is starting."
        videoPreviewController.start(deviceID: videoDeviceID, enabled: videoPreviewEnabled)
        audioLevelMeter.start(inputUID: audioInputUID, enabled: audioPreviewEnabled)
        reconcilePreviewPhase()
    }

    func stopReceiverPreview() {
        previewSessionActive = false
        previewPhase = .idle
        videoPreviewController.stop()
        audioLevelMeter.stop()
        receiverStatus = "The preview is stopped."
    }

    func requestPreviewWindow() {
        previewWindowPhase = .requested
        receiverStatus = AppPreviewWindowRequestFeedback.statusMessage
    }

    func markPreviewWindowVisible() {
        previewWindowPhase = .visible
    }

    func markPreviewWindowHidden() {
        previewWindowPhase = .hidden
    }

    func reconcilePreviewPhase() {
        guard previewSessionActive else {
            if !audioPreviewEnabled, !videoPreviewEnabled {
                previewPhase = .disabled
                receiverStatus = verifiedReceiverStatus
            }
            return
        }
        previewPhase = verifiedPreviewPhase
        receiverStatus = verifiedReceiverStatus
    }

    var verifiedPreviewPhase: Phase {
        let requiredPhases = [
            videoPreviewEnabled ? videoPreviewController.phase : nil,
            audioPreviewEnabled ? audioLevelMeter.phase : nil
        ]
        let enabledPhases = requiredPhases.compactMap { $0 }
        guard !enabledPhases.isEmpty else {
            return .disabled
        }
        if enabledPhases.allSatisfy({ $0 == .active }) {
            return .active
        }
        if enabledPhases.contains(.failed) {
            return enabledPhases.contains(.active) ? .degraded : .failed
        }
        if enabledPhases.contains(.starting) {
            return .starting
        }
        if enabledPhases.allSatisfy({ $0 == .disabled }) {
            return .disabled
        }
        return .idle
    }

    private var failedPreviewStatus: String {
        [
            videoPreviewController.phase == .failed ? videoPreviewController.status : nil,
            audioLevelMeter.phase == .failed ? audioLevelMeter.status : nil
        ]
            .compactMap { $0 }
            .joined(separator: " ")
    }
}

enum AppPreviewReceiverWarningPolicy {
    static func showsMainBannerWarning(
        phase: AppPreviewReceiverState.Phase,
        audioPreviewEnabled: Bool,
        videoPreviewEnabled: Bool,
        sessionState: AppSessionState
    ) -> Bool {
        guard audioPreviewEnabled || videoPreviewEnabled else {
            return false
        }
        guard [.supervisorRunning, .awaitingEvidence].contains(sessionState) else {
            return false
        }
        return phase == .degraded || phase == .failed
    }
}

enum AppPreviewWindowRequestFeedback {
    static let statusMessage = "The preview window was asked for and is not visible yet."
    static let menuHelp = "Open the preview window"
}

enum AppPreviewWindowStatusPolicy {
    static func status(phase: AppPreviewReceiverState.WindowPhase) -> String {
        switch phase {
        case .notRequested:
            return "The preview window is closed."
        case .requested:
            return AppPreviewWindowRequestFeedback.statusMessage
        case .visible:
            return "The preview window is open."
        case .hidden:
            return "The preview window is closed."
        }
    }
}

struct AppPreviewReceiverView: View {
    @Binding var operatorSurface: NativeAppShellOperatorPrototypeState
    @Bindable var previewState: AppPreviewReceiverState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            DesignPanel(title: "Preview") {
                Toggle("Show audio levels", isOn: $previewState.audioPreviewEnabled)
                Toggle("Show the camera", isOn: $previewState.videoPreviewEnabled)
                Toggle("Show the safe frame", isOn: $previewState.showSafeFrame)
                LabeledContent("Picture size") {
                    Slider(value: $previewState.videoScale, in: 0.5...2)
                        .frame(maxWidth: 240)
                        .appVideoScaleAccessibility(previewState.videoScale)
                }
                Button("Open preview window") {
                    previewState.requestPreviewWindow()
                    openWindow(id: "receiver")
                }
            }

            DesignPanel(title: "What it shows") {
                AppReadableMetric(
                    label: "Audio input",
                    value: operatorSurface.inventory.selection.audioInputUID ?? "none",
                    monospaced: true
                )
                AppReadableMetric(
                    label: "Audio output",
                    value: operatorSurface.inventory.selection.audioOutputUID ?? "none",
                    monospaced: true
                )
                AppReadableMetric(
                    label: "Camera",
                    value: operatorSurface.inventory.selection.videoDeviceID ?? "none",
                    monospaced: true
                )
                LabeledContent("Preview mode", value: operatorSurface.directPeerCommandFields.preview.rawValue)
                AppReadableMetric(label: "Video output", value: videoOutputStatus)
                LabeledContent("Video format", value: videoFormatSummary)
                AppReadableMetric(label: "Preview window", value: previewState.previewWindowStatus)
                AppReadableMetric(label: "Status", value: previewState.verifiedReceiverStatus)
            }
        }
    }

    private var videoFormatSummary: String {
        let fields = operatorSurface.directPeerCommandFields
        return "\(fields.videoWidth) × \(fields.videoHeight) at \(fields.videoFrameRate) fps, \(fields.videoPixelFormat)"
    }

    private var videoOutputStatus: String {
        AppPreviewVideoOutputStatusPolicy.status(inventory: operatorSurface.inventory)
    }
}

extension View {
    func appVideoScaleAccessibility(_ scale: Double) -> some View {
        accessibilityLabel("Video scale")
            .accessibilityValue("\(Int((scale * 100).rounded())) percent")
    }
}
