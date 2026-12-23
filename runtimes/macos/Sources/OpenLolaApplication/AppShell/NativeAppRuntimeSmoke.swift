import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Builds native app runtime smoke reports from validated integrated AV evidence.
import Foundation
import OpenLolaContracts

/// Builds a shell report from a validated headless report.
///
/// It starts no app, asks for no permission and compares no metrics, so none of that is attested.
public enum NativeAppRuntimeSmoke {
    public static func run(
        configuration: NativeAppRuntimeSmokeConfiguration,
        headlessReport: IntegratedAvReport
    ) -> NativeAppShellReport {
        let metadata = NativeAppShellReport.Metadata(
            id: "m13-native-app-runtime-smoke",
            title: "M13 native app runtime smoke",
            capturedAt: ISO8601DateFormatter().string(from: Date()),
            runMode: .synthetic
        )
        let metricsObserver = NativeMetricsObserverProfile(
            streamName: "app-runtime-\(headlessReport.id)-metrics",
            readOnly: false,
            blocksRealtimePaths: false,
            publishesOnMainActor: true,
            pollingIntervalMilliseconds: 250
        )
        let realtimeBoundary = nativeAppRuntimeRealtimeBoundary()
        let permissions = NativePermissionReadiness(
            microphoneUsageDescriptionPlanned: false,
            cameraUsageDescriptionPlanned: false,
            localNetworkUsageDescriptionPlanned: false,
            networkClientEntitlementPlanned: false
        )
        let smokeProbe = NativeAppShellSmokeProbe(
            appTargetName: "open-lola-app",
            appTargetBuilds: false,
            runtimeSmokeProbed: false,
            cliMetricsReportId: headlessReport.id,
            comparedWithCLIMetrics: false
        )
        let evidence = NativeAppShellReport.Evidence(
            configuration: nativeAppRuntimeConfiguration(from: headlessReport),
            metricsObserver: metricsObserver,
            realtimeBoundary: realtimeBoundary,
            permissions: permissions,
            smokeProbe: smokeProbe
        )
        let outcome = NativeAppShellReport.Outcome(
            verdict: .partial,
            notes: "Built from \(configuration.headlessReportPath). No app was built or started: "
                + "app target, runtime probe, CLI metrics comparison, permission descriptions, "
                + "configuration handoff and observer behaviour were not checked."
        )
        return NativeAppShellReport(
            metadata: metadata,
            evidence: evidence,
            outcome: outcome
        )
    }
}

private func nativeAppRuntimeRealtimeBoundary() -> NativeRealtimeBoundaryReport {
    NativeRealtimeBoundaryReport(
        uiOwnsAudioLane: false,
        uiOwnsVideoLane: false,
        uiOwnsControlLane: false,
        realtimeDependsOnSwiftUILifecycle: false,
        usesImmutableConfigSnapshots: false,
        latencyChangeRequiresExplicitUserAction: false,
        settingsPersistedOutsideCallback: false
    )
}

private func nativeAppRuntimeConfiguration(from headlessReport: IntegratedAvReport) -> NativeAppConfigurationSnapshot {
    let proof = headlessReport.proof
    let rmeUID = proof?.rmeAudioDeviceUid ?? ""
    let outputDeviceUID = proof?.rmeAudioDeviceVisible == true && !rmeUID.isEmpty ? rmeUID : nil

    return NativeAppConfigurationSnapshot(
        profile: .init(
            name: "Runtime Smoke from \(headlessReport.id)",
            audioDeviceSelection: proof?.rmeAudioDeviceVisible == true ? "rme-madi" : "headless-baseline",
            outputDeviceUID: outputDeviceUID
        ),
        audio: .init(
            sampleRateHertz: 48_000,
            framesPerBuffer: headlessReport.audio.integratedPlayoutTargetFrames,
            requestedPlayoutTargetFrames: headlessReport.audio.integratedPlayoutTargetFrames
        ),
        features: .init(
            videoEnabled: proof?.videoCaptureEnabled ?? true,
            showControlEnabled: proof?.oscPollingEnabled ?? false,
            lightingEnabled: false,
            createdByUI: false,
            immutableHandoff: false
        )
    )
}
