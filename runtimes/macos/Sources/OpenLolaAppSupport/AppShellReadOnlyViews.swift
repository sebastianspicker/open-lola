// Renders AppShellReadOnlyViews in the operator interface, keeping SwiftUI presentation distinct from execution and persistence state.
import OpenLolaCore
import SwiftUI

struct AppShellMetricsView: View {
    let observer: NativeMetricsObserverProfile

    var body: some View {
        GroupBox("Metrics observer") {
            MetricsGrid {
                LabeledContent("Stream", value: observer.streamName)
                LabeledContent("Read only", value: yesNo(observer.readOnly))
                LabeledContent("Blocks realtime", value: yesNo(observer.blocksRealtimePaths))
                LabeledContent("Main actor publish", value: yesNo(observer.publishesOnMainActor))
                LabeledContent("Polling", value: "\(observer.pollingIntervalMilliseconds) ms")
            }
        }
        .appConsoleGroupBoxStyle()
    }
}

struct AppShellBoundariesView: View {
    let boundary: NativeRealtimeBoundaryReport

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.m) {
        GroupBox("Lane ownership") {
            MetricsGrid {
                LabeledContent("UI owns audio", value: yesNo(boundary.uiOwnsAudioLane))
                LabeledContent("UI owns video", value: yesNo(boundary.uiOwnsVideoLane))
                LabeledContent("UI owns control", value: yesNo(boundary.uiOwnsControlLane))
                LabeledContent("SwiftUI lifecycle", value: yesNo(boundary.realtimeDependsOnSwiftUILifecycle))
            }
        }

        GroupBox("Safety guarantees") {
            MetricsGrid {
                LabeledContent("Immutable snapshots", value: yesNo(boundary.usesImmutableConfigSnapshots))
                    LabeledContent(
                        "Explicit latency change",
                        value: yesNo(boundary.latencyChangeRequiresExplicitUserAction)
                    )
                LabeledContent("Settings outside callback", value: yesNo(boundary.settingsPersistedOutsideCallback))
            }
        }
        }
        .appConsoleGroupBoxStyle()
    }
}

struct AppShellPermissionsView: View {
    let permissions: NativePermissionReadiness

    var body: some View {
        GroupBox("Permission entitlements") {
            MetricsGrid {
                LabeledContent("Microphone", value: yesNo(permissions.microphoneUsageDescriptionPlanned))
                LabeledContent("Camera", value: yesNo(permissions.cameraUsageDescriptionPlanned))
                LabeledContent("Local network", value: yesNo(permissions.localNetworkUsageDescriptionPlanned))
                LabeledContent("Network client", value: yesNo(permissions.networkClientEntitlementPlanned))
            }
        }
        .appConsoleGroupBoxStyle()
    }
}

struct AppShellProbeView: View {
    let report: NativeAppShellReport
    let plan: NativeAppShellLaunchProbePlan

    var body: some View {
        GroupBox("Surface Probe") {
            MetricsGrid {
                AppReadableMetric(label: "Source report", value: report.id, monospaced: true)
                AppReadableMetric(label: "Build", value: plan.buildCommand, monospaced: true)
                AppReadableMetric(label: "Launch", value: plan.launchCommand, monospaced: true)
                LabeledContent("Visible window required", value: yesNo(plan.requiresHumanVisibleWindow))
                LabeledContent("Screenshot/log recorded", value: yesNo(plan.recordsScreenshotOrLog))
                LabeledContent("Blocks field-ready PASS", value: yesNo(plan.blocksFieldReadyPass))
            }
        }
        .appConsoleGroupBoxStyle()
    }
}
