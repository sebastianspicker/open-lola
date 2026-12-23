// Renders AppShellDetailView in the operator interface, keeping SwiftUI presentation distinct from execution and persistence state.
import OpenLolaCore
import SwiftUI

struct AppShellDetailView: View {
    let section: NativeAppShellSurfaceSectionID
    var sessionPhase: AppSessionPhase? = nil
    let report: NativeAppShellReport
    @Binding var operatorSurface: NativeAppShellOperatorPrototypeState
    let executionController: AppExecutionController
    let previewState: AppPreviewReceiverState
    let inventoryController: AppLocalOperatorInventoryController
    let appSettings: AppSettings
    let contract: NativeAppShellSurfaceContract
    let captureReport: LoLaCompatibilityCaptureReport?
    let operatorPlan: AppOperatorPrototypePlan
    let surfaceProbe: NativeAppShellSurfaceProbeReport
    let sessionState: AppSessionState
    let inputsLocked: Bool
    let navigateToSection: (NativeAppShellSurfaceSectionID) -> Void

    var body: some View {
        AppOperatorSectionLayout(title: sectionTitle) {
            if section != .session {
                pageHeader.padding(.bottom, AppSpacing.xs)
            }

            switch section {
            case .session:
                AppSessionSectionView(
                    phase: sessionPhase,
                    previewState: previewState,
                    operatorSurface: $operatorSurface,
                    executionController: executionController,
                    operatorPlan: operatorPlan,
                    captureReport: captureReport,
                    sessionState: sessionState,
                    inputsLocked: inputsLocked,
                    navigateToSection: navigateToSection
                )
            case .streams:
                AppStreamsSectionView(
                    operatorSurface: $operatorSurface,
                    previewState: previewState,
                    operatorPlan: operatorPlan,
                    captureReport: captureReport
                )
            case .routing:
                AppRoutingSectionView(
                    operatorSurface: $operatorSurface,
                    operatorPlan: operatorPlan,
                    appSettings: appSettings,
                    inputsLocked: inputsLocked
                )
            case .devices:
                AppDevicesSectionView(
                    operatorSurface: $operatorSurface,
                    inventoryController: inventoryController,
                    appSettings: appSettings,
                    inputsLocked: inputsLocked,
                    onOpenDiagnostics: { navigateToSection(.diagnostics) }
                )
            case .diagnostics:
                AppDiagnosticsSectionView(
                    report: report,
                    operatorPlan: operatorPlan,
                    executionController: executionController
                )
            case .validation:
                AppValidationSectionView(
                    operatorSurface: $operatorSurface,
                    report: report,
                    operatorPlan: operatorPlan,
                    executionController: executionController,
                    surfaceProbe: surfaceProbe,
                    launchProbePlan: contract.launchProbePlan,
                    appSettings: appSettings,
                    navigateToSection: navigateToSection
                )
            case .packetMonitor:
                AppPacketMonitorView(
                    captureReport: captureReport,
                    emptyState: AppPacketMonitorEmptyState.make(
                        plan: operatorPlan,
                        executionSettings: executionController.settings
                    ),
                    navigateToSection: navigateToSection
                )
            case .overview, .settings:
                // Contract sections without a workspace; navigation never offers them.
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var sectionTitle: String {
        section == .devices ? "Configure your session" : AppSignalDeskSectionCopy.title(for: section)
    }

    private var pageHeader: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            Text(sectionTitle)
                .font(.largeTitle.weight(.semibold))
            Text(AppSignalDeskSectionCopy.detail(for: section))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct AppOperatorSectionLayout<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.m) {
            content
        }
        .frame(maxWidth: 1440, alignment: .topLeading)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}
