// Titles and one-line descriptions of the app's sections.
import OpenLolaCore

enum AppSignalDeskSectionCopy {
    private static let values: [NativeAppShellSurfaceSectionID: AppSignalDeskSectionCopyValue] = [
        .overview: .init(
            title: "Session",
            detail: "Check the settings, run the session and review the result."
        ),
        .session: .init(
            title: "Session",
            detail: "Check the settings, run the session and review the result."
        ),
        .devices: .init(
            title: "Devices",
            detail: "Choose how to connect, which devices to use and who is at the other end."
        ),
        .routing: .init(
            title: "Routing",
            detail: "Names, addresses and ports of both ends, and files to exchange with the other Mac."
        ),
        .streams: .init(
            title: "Streams",
            detail: "Preview this Mac's camera and microphone, and see what is known about the other end."
        ),
        .packetMonitor: .init(
            title: "Packets",
            detail: "Recorded network packets of the last session."
        ),
        .validation: .init(
            title: "Validation",
            detail: "Whether the report of the last run is complete, and what stands in the way."
        ),
        .diagnostics: .init(
            title: "Diagnostics",
            detail: "Permissions, source checks and log files, for finding a fault."
        ),
        .settings: .init(
            title: "Settings",
            detail: "Settings that stay after the app is closed."
        )
    ]

    static func title(for section: NativeAppShellSurfaceSectionID) -> String {
        value(for: section).title
    }

    static func detail(for section: NativeAppShellSurfaceSectionID) -> String {
        value(for: section).detail
    }

    private static func value(
        for section: NativeAppShellSurfaceSectionID
    ) -> AppSignalDeskSectionCopyValue {
        guard let value = values[section] else {
            preconditionFailure("Missing signal desk copy for \(section.rawValue)")
        }
        return value
    }
}

private struct AppSignalDeskSectionCopyValue {
    var title: String
    var detail: String
}
