// Asks before Quit or menu Stop ends a running session, on the main window or, failing that, in an alert.
import AppKit
import Observation
import SwiftUI

enum AppStopQuestion: Equatable {
    case quit
    case stop
}

/// What asking needs from the windows; tests replace it so that no window opens.
struct AppStopQuestionWindow {
    /// Brings the main window forward, opening it if needed; false when it cannot take a question.
    var prepare: @MainActor () async -> Bool
    /// Whether the question that was just set appeared.
    var questionAppeared: @MainActor () async -> Bool
    var holdsQuestion: @MainActor () -> Bool
    var bringForward: @MainActor () -> Void
    /// Returns true when the session is to be ended.
    var askWithAlert: @MainActor (AppStopQuestion) -> Bool
}

struct AppStopQuestionActions {
    var isRunning: @MainActor () -> Bool
    var needsStopConfirmation: @MainActor () -> Bool
    var stop: @MainActor () -> Void
    var quit: @MainActor () -> Void
}

/// Keeps one question open at a time and makes sure that an open one can be seen.
@MainActor
@Observable
final class AppStopConfirmation {
    /// The question the main window's dialog shows.
    private(set) var question: AppStopQuestion?

    @ObservationIgnored var window: AppStopQuestionWindow?
    @ObservationIgnored var actions: AppStopQuestionActions?
    @ObservationIgnored private var isAsking = false
    @ObservationIgnored private var dialogAppeared = false
    @ObservationIgnored private(set) var presentation: Task<Void, Never>?

    func request(_ requested: AppStopQuestion) {
        guard let window, let actions else {
            return
        }
        if requested == .stop, !actions.needsStopConfirmation() {
            actions.stop()
            return
        }
        if isAsking {
            // Ask again only when a dialog that had appeared is gone without an answer.
            guard dialogAppeared, !window.holdsQuestion() else {
                window.bringForward()
                return
            }
            close()
        }
        isAsking = true
        presentation = Task { await ask(requested, on: window) }
    }

    func confirm(_ confirmed: AppStopQuestion) {
        close()
        guard let actions else {
            return
        }
        if actions.isRunning() {
            actions.stop()
        }
        if confirmed == .quit {
            actions.quit()
        }
    }

    func dismiss(_ dismissed: AppStopQuestion) {
        if question == dismissed {
            close()
        }
    }

    private func close() {
        question = nil
        isAsking = false
        dialogAppeared = false
    }

    private func ask(_ requested: AppStopQuestion, on window: AppStopQuestionWindow) async {
        if await window.prepare() {
            question = requested
            let appeared = await window.questionAppeared()
            guard question == requested else {
                return
            }
            if appeared {
                dialogAppeared = true
                return
            }
            question = nil
        }
        if window.askWithAlert(requested) {
            confirm(requested)
        } else {
            close()
        }
    }
}

extension AppStopQuestion {
    var title: String {
        switch self {
        case .quit: AppTransportStopConfirmationPolicy.quitConfirmationTitle
        case .stop: AppTransportStopConfirmationPolicy.stopConfirmationTitle
        }
    }

    var buttonTitle: String {
        switch self {
        case .quit: AppTransportStopConfirmationPolicy.quitConfirmationButtonTitle
        case .stop: AppTransportStopConfirmationPolicy.stopConfirmationButtonTitle
        }
    }

    var message: String {
        switch self {
        case .quit: AppTransportStopConfirmationPolicy.quitConfirmationMessage
        case .stop: AppTransportStopConfirmationPolicy.stopConfirmationMessage
        }
    }
}

struct AppStopConfirmationDialog: ViewModifier {
    let confirmation: AppStopConfirmation
    let question: AppStopQuestion

    func body(content: Content) -> some View {
        content.confirmationDialog(
            question.title,
            isPresented: Binding(
                get: { confirmation.question == question },
                set: { presented in
                    if !presented {
                        confirmation.dismiss(question)
                    }
                }
            ),
            titleVisibility: .visible
        ) {
            Button(question.buttonTitle, role: .destructive) { confirmation.confirm(question) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(question.message)
        }
    }
}

/// The main window of the running app.
@MainActor
final class AppMainWindow {
    weak var window: NSWindow?
    var open: () -> Void = {}

    var questionWindow: AppStopQuestionWindow {
        AppStopQuestionWindow(
            prepare: {
                self.bringForward()
                return await Self.settles { self.window?.isVisible == true } && self.window?.attachedSheet == nil
            },
            questionAppeared: {
                await Self.settles { self.window?.attachedSheet != nil }
            },
            holdsQuestion: { self.window?.attachedSheet != nil },
            bringForward: { self.bringForward() },
            askWithAlert: Self.askWithAlert
        )
    }

    /// AppKit refuses to quit while a sheet is open; that of an answered question closes a few run-loop turns later.
    func sheetHasClosed() async {
        _ = await Self.settles { self.window?.attachedSheet == nil }
    }

    private func bringForward() {
        NSApplication.shared.activate(ignoringOtherApps: true)
        open()
        window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Windows and sheets appear a few run-loop turns after they were asked for.
    private static func settles(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<20 {
            if condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }

    private static func askWithAlert(_ question: AppStopQuestion) -> Bool {
        NSApplication.shared.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = question.title
        alert.informativeText = question.message
        let confirm = alert.addButton(withTitle: question.buttonTitle)
        confirm.hasDestructiveAction = true
        // Return must not end a running session.
        confirm.keyEquivalent = ""
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}

/// Hands the window that hosts the main content to `AppMainWindow`.
struct AppMainWindowReader: NSViewRepresentable {
    let mainWindow: AppMainWindow

    func makeNSView(context: Context) -> NSView {
        ReaderView(mainWindow: mainWindow)
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class ReaderView: NSView {
        let mainWindow: AppMainWindow

        init(mainWindow: AppMainWindow) {
            self.mainWindow = mainWindow
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) {
            nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                mainWindow.window = window
            }
        }
    }
}
