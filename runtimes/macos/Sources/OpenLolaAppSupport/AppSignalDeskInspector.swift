// Renders AppSignalDeskInspector in the operator UI, keeping presentation and user affordances separate from execution state.
import OpenLolaCore
import SwiftUI

struct AppEvidenceInspectorView: View {
    let plan: AppOperatorPrototypePlan
    let snapshot: AppConsoleStatusSnapshot
    let executionController: AppExecutionController
    let syntheticMetricsRefreshState: AppSyntheticMetricsRefreshState
    let refreshReport: () -> Void
    let navigateToSection: (NativeAppShellSurfaceSectionID) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppSpacing.l) {
                VStack(alignment: .leading, spacing: AppSpacing.xs) {
                    Text("Evidence")
                        .font(.appDisplay(18))
                    Text("What is measured, and what is not.")
                        .font(.appBody)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                AppEvidenceCardList(items: evidenceItems)

                VStack(alignment: .leading, spacing: AppSpacing.s) {
                    Text("Report file").font(.appSectionTitle)
                    AppReadableValue(label: "Report file", value: latestReportPath, monospaced: true)
                }

                HStack(spacing: AppSpacing.s) {
                    Button("Open validation") { navigateToSection(.validation) }
                    Button(syntheticMetricsRefreshState.isRefreshing ? "Refreshing" : "Refresh", action: refreshReport)
                        .disabled(syntheticMetricsRefreshState.isRefreshing)
                }
            }
            .padding(AppSpacing.l)
        }
        .background(AppDesignSystem.sidebarBackground)
        .appPageStyles()
        .inspectorColumnWidth(min: 290, ideal: AppWindowSize.inspectorWidth, max: 380)
    }

    private var measuredReportDetail: String {
        if executionController.hasValidatedRuntimeEvidence {
            return "The report of the last run passed validation."
        }
        if executionController.lastValidationExitCode == 0 {
            return "The report is readable, but parts of the measurement are missing."
        }
        if executionController.lastValidationExitCode != nil {
            return "The latest report did not pass validation."
        }
        return "No report of a run has been validated."
    }

    private var latestReportPath: String {
        switch plan.sessionMode {
        case .windowsLoLa:
            plan.windowsLoLaFields.outputPath
        case .jackTrip, .ultraGrid:
            plan.externalConnectorFields.outputPath
        case .directMacPeer:
            executionController.settings.supervisorReportPath
        }
    }

    private var evidenceItems: [AppEvidenceCardItem] {
        [
            .init(
                kind: "Source checks",
                title: snapshot.verdictTitle,
                detail: "Checks of the program itself. They measure no session."
            ),
            .init(
                kind: "Measured report",
                title: snapshot.validationTitle,
                detail: measuredReportDetail,
                isProven: executionController.hasValidatedRuntimeEvidence
            ),
            .init(
                kind: "Packet capture",
                title: snapshot.packetTitle,
                detail: "Packets from the latest loaded recording."
            ),
            .init(
                kind: "Remote media",
                title: snapshot.remoteStreamTitle,
                detail: "The preview of this Mac says nothing about the other end."
            )
        ]
    }
}

private struct AppEvidenceCardItem: Identifiable {
    let kind: String
    let title: String
    let detail: String
    var isProven = false

    var id: String { kind }
}

private struct AppEvidenceCardList: View {
    let items: [AppEvidenceCardItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items) { item in
                Divider()
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.kind).foregroundStyle(.secondary)
                    Label(item.title, systemImage: item.isProven ? "checkmark.seal.fill" : "circle.dotted")
                        .fontWeight(.semibold)
                        .foregroundStyle(item.isProven ? AppDesignSystem.stateLive : .primary)
                    Text(item.detail).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, AppSpacing.s)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(item.kind): \(item.title). \(item.detail)")
            }
        }
    }
}
