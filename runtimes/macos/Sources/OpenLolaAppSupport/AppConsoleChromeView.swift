// Renders AppConsoleChromeView in the operator interface, keeping SwiftUI presentation distinct from execution and persistence state.
import OpenLolaCore
import SwiftUI

enum AppSignalDeskNavigationPolicy {
    static let visibleSectionIDs: [NativeAppShellSurfaceSectionID] = [
        .session,
        .devices,
        .routing,
        .streams,
        .packetMonitor,
        .validation,
        .diagnostics
    ]

    static func visibleSections(
        from sections: [NativeAppShellSurfaceSection]
    ) -> [NativeAppShellSurfaceSection] {
        visibleSectionIDs.compactMap { id in sections.first { $0.id == id } }
    }
}
