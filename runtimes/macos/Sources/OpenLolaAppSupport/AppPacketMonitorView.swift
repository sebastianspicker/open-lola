// Renders AppPacketMonitorView in the operator interface, keeping SwiftUI presentation distinct from execution and persistence state.
import Foundation
import OpenLolaCore
import SwiftUI

// MARK: - Packet Monitor

struct AppPacketMonitorView: View {
    private enum Layout {
        static let streamPickerMaxWidth: CGFloat = 240
        static let packetTableMaxHeight: CGFloat = 480
    }

    let captureReport: LoLaCompatibilityCaptureReport?
    let emptyState: AppPacketMonitorEmptyState
    let navigateToSection: (NativeAppShellSurfaceSectionID) -> Void

    @State private var searchText = ""
    @State private var streamFilter: NativeAppPacketStreamFilter = .all
    @State private var rowsState: AppPacketMonitorRowsState?
    @State var selectedPacketRowID: NativeAppPacketMonitorRow.ID?
    @State var copyFeedback: AppPasteboardCopyFeedback?

    var body: some View {
        if let report = captureReport {
            VStack(alignment: .leading, spacing: AppSpacing.m) {
                summary(report)
                filterToolbar
                packetTable(report)
                if let copyFeedback {
                    AppCopyFeedbackText(feedback: copyFeedback)
                }
            }
        } else {
            DesignPanel(title: emptyState.title) {
                Text(emptyState.reason)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                AppReadableMetric(label: "Expected report", value: emptyState.expectedReportPath, monospaced: true)
                Button(emptyState.actionTitle) { navigateToSection(emptyState.targetSection) }
            }
        }
    }

    // MARK: - Summary

    private func summary(_ report: LoLaCompatibilityCaptureReport) -> some View {
        let total = report.summary.packetCount
        return HStack(alignment: .top, spacing: AppSpacing.xl) {
            count("Packets", "\(total)")
            count("Audio", "\(report.summary.audioPacketCount)", share: pct(report.summary.audioPacketCount, of: total))
            count("Video", "\(report.summary.videoPacketCount)", share: pct(report.summary.videoPacketCount, of: total))
            count("Verdict", report.verdict.rawValue.uppercased(), tone: verdictColor(report.verdict))
            Spacer(minLength: 0)
        }
    }

    private func count(_ label: String, _ value: String, share: String? = nil, tone: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).foregroundStyle(.secondary)
            Text(value).font(.appDisplay(22)).monospacedDigit().foregroundStyle(tone)
            if let share { Text(share).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Filter toolbar

    private var filterToolbar: some View {
        HStack(spacing: AppSpacing.s) {
            Picker("Stream", selection: $streamFilter) {
                ForEach(NativeAppPacketStreamFilter.allCases) { filter in
                    Text(filter.rawValue).tag(filter)
                }
            }
            .pickerStyle(.menu)
            .frame(maxWidth: Layout.streamPickerMaxWidth)

            TextField("Filter packets…", text: $searchText)
                .textFieldStyle(.plain)
                .padding(.horizontal, AppSpacing.s)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    // MARK: - Packet table

    private func packetTable(_ report: LoLaCompatibilityCaptureReport) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            packetTableContent(rowsState)
        }
        .background(AppDesignSystem.elevatedBackground, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(AppDesignSystem.panelBorder, lineWidth: 1)
        }
        .task(id: AppPacketMonitorQuery(report: report, streamFilter: streamFilter, searchText: searchText)) {
            let next = await AppPacketMonitorRowsState.makeInBackground(
                report: report,
                streamFilter: streamFilter,
                searchText: searchText
            )
            if !Task.isCancelled {
                rowsState = next
            }
        }
    }

    @ViewBuilder
    private func packetTableContent(_ rowsState: AppPacketMonitorRowsState?) -> some View {
        switch rowsState {
        case .rows(let rows, let matchCount):
            packetRowsContent(rows)
            if matchCount > rows.count {
                Text("First \(rows.count) of \(matchCount) matching packets.")
                    .font(.appSmall)
                    .foregroundStyle(.secondary)
                    .padding(AppSpacing.s)
            }
        case .failure(let message):
            packetRowsFailure(message)
        case nil:
            ProgressView()
                .controlSize(.small)
                .padding(AppSpacing.m)
        }
    }

    @ViewBuilder
    private func packetRowsContent(_ rows: [NativeAppPacketMonitorRow]) -> some View {
        if rows.isEmpty {
            packetTableEmptyState
        } else {
            packetRowsTable(rows)
            packetRowDetail(AppPacketMonitorRowDetailState.selectedRow(
                rows: rows,
                selectedID: selectedPacketRowID
            ))
        }
    }

    private func packetRowsTable(_ rows: [NativeAppPacketMonitorRow]) -> some View {
        Table(rows) {
            TableColumn("#") { row in
                packetTableCell("\(row.id)", help: row.accessibilityLabel)
                    .monospacedDigit()
            }
            TableColumn("Stream") { row in
                packetTableCell(row.stream, color: streamColor(row.streamType), help: row.accessibilityLabel)
            }
            TableColumn("Source") { row in
                packetTableCell(row.source, help: row.source)
            }
            TableColumn("Destination") { row in
                packetTableCell(row.destination, help: row.destination)
            }
            TableColumn("Payload") { row in
                packetTableCell(row.payload, help: row.payload)
            }
            TableColumn("Candidate") { row in
                packetTableCell(row.candidate, help: row.candidate)
            }
            TableColumn("Actions") { row in
                packetRowActionButtons(row)
            }
        }
        .frame(minHeight: 160, maxHeight: Layout.packetTableMaxHeight)
        .accessibilityLabel("Decoded packet table")
    }

}

/// What the shown rows depend on.
struct AppPacketMonitorQuery: Equatable {
    let report: LoLaCompatibilityCaptureReport
    let streamFilter: NativeAppPacketStreamFilter
    let searchText: String
}

enum AppPacketMonitorRowsState: Equatable, Sendable {
    case rows([NativeAppPacketMonitorRow], matchCount: Int)
    case failure(String)

    static func make(
        report: LoLaCompatibilityCaptureReport,
        streamFilter: NativeAppPacketStreamFilter,
        searchText: String,
        limit: Int = AppConstants.packetMonitorCapacity
    ) -> AppPacketMonitorRowsState {
        do {
            let page = try NativeAppPacketMonitorRows.page(
                report: report,
                streamFilter: streamFilter,
                searchText: searchText,
                limit: limit
            )
            return .rows(page.rows, matchCount: page.matchCount)
        } catch {
            return .failure("Packet monitor failed to build rows: \(error)")
        }
    }

    /// Filtering a large capture runs off the main thread; a newer search cancels the older one.
    static func makeInBackground(
        report: LoLaCompatibilityCaptureReport,
        streamFilter: NativeAppPacketStreamFilter,
        searchText: String
    ) async -> AppPacketMonitorRowsState {
        let work = Task.detached(priority: .userInitiated) {
            make(report: report, streamFilter: streamFilter, searchText: searchText)
        }
        return await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
    }
}

enum AppPacketMonitorRowDetailState {
    static func selectedRow(
        rows: [NativeAppPacketMonitorRow],
        selectedID: NativeAppPacketMonitorRow.ID?
    ) -> NativeAppPacketMonitorRow? {
        guard let selectedID else { return nil }
        return rows.first { $0.id == selectedID }
    }

    static func copyText(_ row: NativeAppPacketMonitorRow) -> String {
        row.accessibilityLabel
    }
}
