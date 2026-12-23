// Renders AppChannelMeterView in the operator interface, keeping SwiftUI presentation distinct from execution and persistence state.
import SwiftUI

// MARK: - Channel Meter View

/// Broadcast-style vertical VU meters rendered via Canvas.
/// One bar per level with three color zones and peak-hold.
struct AppChannelMeterView: View {
    /// Current true peak levels, each in 0…1 range (linear amplitude).
    let levels: [Double]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var peakState = PeakHoldState.empty
    @StateObject private var peakDecayTask = PeakDecayTaskOwner()

    private enum Layout {
        static let meterWidth: CGFloat = 6
        static let meterGap: CGFloat = 2
    }

    var body: some View {
        let levels = levels
        Canvas { context, size in
            let channelCount = levels.count
            let totalWidth = CGFloat(channelCount) * (Layout.meterWidth + Layout.meterGap) - Layout.meterGap
            let startX = (size.width - totalWidth) / 2

            // swiftlint:disable:next identifier_name
            for (i, level) in levels.enumerated() {
                // A steady level changes nothing that would lift its line again, so the line never lies below it.
                let peak = max(level, i < peakState.holds.count ? peakState.holds[i] : 0)
                // swiftlint:disable:next identifier_name
                let x = startX + CGFloat(i) * (Layout.meterWidth + Layout.meterGap)
                drawBar(context: context, x: x, height: size.height, level: level, peak: peak)
            }
        }
        .frame(minHeight: 120)
        .onAppear {
            startPeakDecay(reduceMotion: reduceMotion)
        }
        .onDisappear {
            peakDecayTask.cancel()
        }
        .onChange(of: levels) { _, newLevels in updatePeaks(newLevels) }
        .onChange(of: reduceMotion) { _, reduceMotionEnabled in
            startPeakDecay(reduceMotion: reduceMotionEnabled)
        }
        .accessibilityChildren {
            HStack {
                ForEach(levels.indices, id: \.self) { index in
                    Rectangle()
                        .accessibilityLabel(AppChannelMeterAccessibilityPolicy.label(channel: index))
                        .accessibilityValue(AppChannelMeterAccessibilityPolicy.value(level: levels[index]))
                }
            }
        }
        .accessibilityLabel("Audio level meters")
    }

    // MARK: - Drawing

    private func drawBar(
        context: GraphicsContext,
        // swiftlint:disable:next identifier_name
        x: CGFloat,
        height: CGFloat,
        level: Double,
        peak: Double
    ) {
        guard Layout.meterWidth > 0, height > 0 else {
            return
        }
        let barRect = CGRect(x: x, y: 0, width: Layout.meterWidth, height: height)

        // Track background
        context.fill(
            Path(barRect),
            with: .color(.primary.opacity(0.10))
        )

        // Split the filled level into three threshold zones.
        let clampedLevel = min(1.0, max(0.0, level))
        let safeThreshold = 0.25  // −12 dBFS approx (linear)
        let cautionThreshold = 0.7 // −3 dBFS approx (linear)

        drawLevelZones(
            context: context,
            x: x,
            height: height,
            level: clampedLevel,
            thresholds: MeterZoneThresholds(safe: safeThreshold, caution: cautionThreshold)
        )

        // Peak hold line
        if peak > 0.001 {
            let clampedPeak = min(1.0, max(0.0, peak))
            let peakY = min(max(0, height * (1 - CGFloat(clampedPeak))), max(0, height - 2))
            let peakColor: Color = peak > cautionThreshold ? AppDesignSystem.meterClip
                : peak > safeThreshold ? AppDesignSystem.meterCaution
                : AppDesignSystem.meterSafe
            let peakRect = CGRect(x: x, y: peakY, width: Layout.meterWidth, height: 2)
            context.fill(Path(peakRect), with: .color(peakColor))
        }
    }

    private func drawLevelZones(
        context: GraphicsContext,
        // swiftlint:disable:next identifier_name
        x: CGFloat,
        height: CGFloat,
        level: Double,
        thresholds: MeterZoneThresholds
    ) {
        guard level > 0 else {
            return
        }
        fillZone(
            context,
            x: x,
            height: height,
            bounds: MeterZoneBounds(lower: 0, upper: min(level, thresholds.safe)),
            color: AppDesignSystem.meterSafe
        )
        fillZone(
            context,
            x: x,
            height: height,
            bounds: MeterZoneBounds(lower: thresholds.safe, upper: min(level, thresholds.caution)),
            color: AppDesignSystem.meterCaution
        )
        fillZone(
            context,
            x: x,
            height: height,
            bounds: MeterZoneBounds(lower: thresholds.caution, upper: level),
            color: AppDesignSystem.meterClip
        )
    }

    private func fillZone(
        _ context: GraphicsContext,
        // swiftlint:disable:next identifier_name
        x: CGFloat,
        height: CGFloat,
        bounds: MeterZoneBounds,
        color: Color
    ) {
        guard bounds.upper > bounds.lower else {
            return
        }
        let yTop = height * (1 - CGFloat(bounds.upper))
        let yBottom = height * (1 - CGFloat(bounds.lower))
        let zoneRect = CGRect(
            x: x,
            y: max(0, yTop),
            width: Layout.meterWidth,
            height: max(0, min(height, yBottom) - max(0, yTop))
        )
        context.fill(Path(zoneRect), with: .color(color))
    }

    // MARK: - Peak hold logic

    private func updatePeaks(_ newLevels: [Double]) {
        var nextState = peakState
        nextState.hold(newLevels)
        if nextState != peakState {
            peakState = nextState
        }
    }

    private func startPeakDecay(reduceMotion: Bool) {
        let interval = PeakHoldState.decayInterval(reduceMotion: reduceMotion)
        peakDecayTask.start(interval: interval) {
            decayPeaks(after: interval)
        }
    }

    private func decayPeaks(after interval: Duration) {
        var nextState = peakState
        nextState.decay(after: interval)
        if nextState != peakState {
            peakState = nextState
        }
    }
}

private struct MeterZoneBounds {
    var lower: Double
    var upper: Double
}

private struct MeterZoneThresholds {
    var safe: Double
    var caution: Double
}

private final class PeakDecayTaskOwner: ObservableObject {
    private var task: Task<Void, Never>?

    deinit {
        task?.cancel()
    }

    @MainActor
    func start(interval: Duration, tick: @escaping @MainActor () -> Void) {
        cancel()
        task = Task { @MainActor in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    return
                }
                tick()
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}

struct PeakHoldState: Equatable {
    static let empty = PeakHoldState(capacity: 0)
    private static let holdSeconds = 2.0
    private static let fallPerSecond = 0.24

    var holds: [Double]
    var timers: [Double]

    init(capacity: Int) {
        holds = Array(repeating: 0, count: capacity)
        timers = Array(repeating: 0, count: capacity)
    }

    /// With Reduce Motion the lines fall in steps instead of moving; the speed is the same.
    static func decayInterval(reduceMotion: Bool) -> Duration {
        reduceMotion ? .milliseconds(500) : .nanoseconds(33_333_333)
    }

    mutating func hold(_ levels: [Double]) {
        while holds.count < levels.count {
            holds.append(0)
            timers.append(0)
        }
        for (index, level) in levels.enumerated() where level > holds[index] {
            holds[index] = level
            timers[index] = Self.holdSeconds
        }
    }

    mutating func decay(after interval: Duration) {
        let seconds = interval / .seconds(1)
        for index in holds.indices {
            if timers[index] > 0 {
                timers[index] -= seconds
            } else if holds[index] > 0 {
                holds[index] = max(0, holds[index] - Self.fallPerSecond * seconds)
            }
        }
    }
}

enum AppChannelMeterAccessibilityPolicy {
    /// A peak this close to full scale is called clipping.
    static let clippingLevel = 0.999

    static func label(channel index: Int) -> String {
        "Channel \(index + 1)"
    }

    static func value(level: Double) -> String {
        if level >= clippingLevel {
            return "0 dB, clipping"
        }
        guard level >= 0.001 else {
            return "below -60 dB"
        }
        return "\(Int((20 * log10(level)).rounded())) dB"
    }

    static func channelCountText(_ channelCount: Int) -> String {
        let shown = AppCoreAudioInputMeterCallbackState.levelChannelCount
        if channelCount > shown {
            return "First \(shown) of \(channelCount) channels"
        }
        return channelCount == 1 ? "1 channel" : "\(channelCount) channels"
    }
}
