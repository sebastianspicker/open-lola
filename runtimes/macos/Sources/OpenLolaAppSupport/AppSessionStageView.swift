// The band above the session steps: both ends of the session with the note between them, lit while a run is live.
import OpenLolaCore
import SwiftUI

/// What the note shows. The state is also written out in the page title and the transport bar.
enum AppStageLight: Equatable {
    case dark, armed, live

    /// Only a real run lights the stage; a dry run starts no media, and a validation reads a file.
    @MainActor
    static func make(controller: AppExecutionController, isConfigured: Bool) -> Self {
        if controller.isRunLive { return .live }
        return controller.armedForExecution && isConfigured && !controller.isRunning ? .armed : .dark
    }
}

struct AppStageEnd: Equatable {
    let name: String
    let lines: [String]
}

struct AppSessionStageView: View {
    let local: AppStageEnd
    let remote: AppStageEnd
    let light: AppStageLight
    let stateTitle: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            end(local, alignment: .leading)
            Color.clear.frame(width: 150, height: 1)
            end(remote, alignment: .trailing)
        }
        .padding(.horizontal, AppSpacing.xl)
        .frame(height: 132)
        .background {
            AppStageNote(light: light)
                .background(light == .live ? AppDesignSystem.signalAccent : AppDesignSystem.stageBackground)
                .ignoresSafeArea(.container, edges: .top)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: light)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(describe(local)) and \(describe(remote)). \(stateTitle)."
        )
    }

    private func describe(_ end: AppStageEnd) -> String {
        ([end.name] + end.lines).joined(separator: ", ")
    }

    private func end(_ end: AppStageEnd, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 3) {
            Text(end.name)
                .font(.appDisplay(26))
                .foregroundStyle(light == .live ? AppDesignSystem.onSignal : AppDesignSystem.onStage)
                .minimumScaleFactor(0.6)
                .padding(.bottom, 2)
            ForEach(end.lines, id: \.self) { line in
                Text(line)
                    .font(.appBody)
                    .foregroundStyle(light == .live ? AppDesignSystem.onSignal : AppDesignSystem.onStageSecondary)
            }
        }
        .lineLimit(1)
        .truncationMode(.middle)
        .help(([end.name] + end.lines).joined(separator: "\n"))
        .frame(maxWidth: .infinity, alignment: alignment == .leading ? .leading : .trailing)
    }
}

/// The mark with stems that run off the band. Open: nothing sounds. Filled: a run is live.
private struct AppStageNote: View {
    let light: AppStageLight

    var body: some View {
        GeometryReader { proxy in
            let scale: CGFloat = 0.6
            let middle = CGPoint(x: proxy.size.width / 2, y: proxy.size.height / 2)
            let placed = CGAffineTransform(
                a: scale, b: 0, c: 0, d: scale,
                tx: middle.x - AppUnisonNote.center.x * scale, ty: middle.y - AppUnisonNote.center.y * scale
            )
            let reach = middle.y / scale + 2
            let ink = light == .live ? AppDesignSystem.onSignal : AppDesignSystem.onStage
            let note = AppUnisonNote.head
                .union(AppUnisonNote.stems(top: AppUnisonNote.center.y - reach, bottom: AppUnisonNote.center.y + reach))
            // While live the whole head is filled; cutting the counter out first would leave a hairline.
            (light == .live ? note : note.subtracting(AppUnisonNote.counter)).applying(placed).fill(ink)
            if light == .armed {
                AppUnisonNote.counter.applying(placed).fill(AppDesignSystem.signalAccent)
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }
}
