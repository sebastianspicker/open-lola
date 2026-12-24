// Shows delay, loss and jitter of the last loaded report in large figures, each with its judgement in words.
import OpenLolaCore
import SwiftUI

/// Values come only from a loaded report and are never presented as live.
struct AppRunReadoutsView: View {
    let audioLatencyMs: Double?
    let packetLossPercent: Double?
    let jitterMs: Double?
    let evidenceStatusMessage: String?

    fileprivate enum Thresholds {
        static let comparisonTolerance: Double = 0.01
        static let latencyTargetMs: Double = 5
        static let latencyAcceptableMs: Double = 15
        static let packetLossTargetPercent: Double = 0.01
        static let packetLossAcceptablePercent: Double = 1.0
        static let jitterTargetMs: Double = 1
        static let jitterAcceptableMs: Double = 5
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            HStack(alignment: .top, spacing: 0) {
                readout("Audio delay", audioLatencyMs, unit: "ms", tone: latencyStatus, judgement: latencyStatusLabel)
                    .help(AppLatencyHeroMetrics.audioLatencyMetricLabel)
                separator
                readout("Packet loss", packetLossPercent, unit: "%", tone: lossStatus, judgement: lossStatusLabel)
                separator
                readout("Jitter", jitterMs, unit: "ms", tone: jitterStatus, judgement: jitterStatusLabel)
            }
            .fixedSize(horizontal: false, vertical: true)
            Text(provenance)
                .font(.appSmall)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let evidenceStatusMessage {
                AppWarningBanner(title: "The measurement is incomplete", message: evidenceStatusMessage)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Measured values")
    }

    private var separator: some View {
        Rectangle().fill(AppDesignSystem.panelBorder).frame(width: 1).padding(.trailing, AppSpacing.m)
    }

    private func readout(
        _ label: String, _ value: Double?, unit: String, tone: (Double?) -> Color, judgement: (Double?) -> String
    ) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.xxs) {
            Text(label).foregroundStyle(.secondary)
            if let value {
                HStack(alignment: .firstTextBaseline, spacing: AppSpacing.xxs) {
                    Text(String(format: "%.2f", value)).font(.appDisplay(32)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Text(unit).font(.appSectionTitle).foregroundStyle(.secondary)
                }
                Text(judgement(value)).fontWeight(.medium).foregroundStyle(tone(value))
            } else {
                Text("–").font(.appDisplay(32)).foregroundStyle(.secondary)
                Text("Not measured").foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value.map { "\(String(format: "%.2f", $0)) \(unit), \(judgement($0))" } ?? "Not measured")
    }

    private var provenance: String {
        if audioLatencyMs == nil, packetLossPercent == nil, jitterMs == nil {
            return "No report with measured values is loaded."
        }
        let source = "From the loaded reports, not live."
        return audioLatencyMs == nil
            ? source : "\(source) 99 of 100 measured audio delays were at most this long, at the slower end."
    }
}

// MARK: - Threshold helpers

private extension AppRunReadoutsView {
    func latencyStatus(_ milliseconds: Double?) -> Color {
        bandColor(milliseconds, target: Thresholds.latencyTargetMs, acceptable: Thresholds.latencyAcceptableMs)
    }

    func latencyStatusLabel(_ milliseconds: Double?) -> String {
        bandLabel(milliseconds, target: Thresholds.latencyTargetMs, acceptable: Thresholds.latencyAcceptableMs,
                  met: "On target", ok: "Acceptable", high: "Above target")
    }

    func lossStatus(_ pct: Double?) -> Color {
        bandColor(pct, target: Thresholds.packetLossTargetPercent, acceptable: Thresholds.packetLossAcceptablePercent)
    }

    func lossStatusLabel(_ pct: Double?) -> String {
        bandLabel(pct, target: Thresholds.packetLossTargetPercent, acceptable: Thresholds.packetLossAcceptablePercent,
                  met: "None to speak of", ok: "Some loss", high: "High loss")
    }

    func jitterStatus(_ milliseconds: Double?) -> Color {
        bandColor(milliseconds, target: Thresholds.jitterTargetMs, acceptable: Thresholds.jitterAcceptableMs)
    }

    func jitterStatusLabel(_ milliseconds: Double?) -> String {
        bandLabel(milliseconds, target: Thresholds.jitterTargetMs, acceptable: Thresholds.jitterAcceptableMs,
                  met: "Steady", ok: "Moderate", high: "Unsteady")
    }

    func bandColor(_ value: Double?, target: Double, acceptable: Double) -> Color {
        guard let value else { return .secondary }
        if isWithin(value, target) { return AppDesignSystem.stateLive }
        if isWithin(value, acceptable) { return AppDesignSystem.stateWarning }
        return AppDesignSystem.stateError
    }

    func bandLabel(
        _ value: Double?,
        target: Double,
        acceptable: Double,
        met: String,
        ok: String,
        high: String
    ) -> String {
        guard let value else { return "no data" }
        if isWithin(value, target) { return met }
        if isWithin(value, acceptable) { return ok }
        return high
    }

    func isWithin(_ value: Double, _ threshold: Double) -> Bool {
        value <= threshold + Thresholds.comparisonTolerance
    }
}
