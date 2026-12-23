// Hands window events to AppKit while a command-line tool waits on the main thread for its session.
import AppKit

/// The event loop of a command-line session that shows a window. Running the run loop alone delivers no clicks,
/// so a window could be neither moved, resized nor closed.
@MainActor
public enum AppKitEventPump {
    private static var launched = false

    /// Dispatches window events and main-actor work until `isFinished` returns true, which is asked at least
    /// every `pollInterval`. The session itself must run on another thread.
    public static func run(pollInterval: TimeInterval = 0.005, until isFinished: () -> Bool) {
        let application = NSApplication.shared
        if !launched {
            launched = true
            application.finishLaunching()
        }
        while !isFinished() {
            autoreleasepool {
                if let event = application.nextEvent(
                    matching: .any, until: Date(timeIntervalSinceNow: pollInterval), inMode: .default, dequeue: true
                ) {
                    application.sendEvent(event)
                }
            }
        }
    }
}
