// Renders AppDesignSystem in the operator interface, keeping SwiftUI presentation distinct from execution and persistence state.
import Foundation
#if canImport(AppKit)
import AppKit
#endif
import SwiftUI

enum AppDesignSystem {
    private static let colorTheme = AppColorTheme()

    /// Adaptive porcelain and graphite application surface.
    static let appBackground = color(.appBackground)
    /// Subtle panel surface stepped from the application background.
    static let panelBackground = color(.panelBackground)
    /// Elevated card surface for cards nested inside panels.
    static let elevatedBackground = color(.elevatedBackground)
    /// Hairline separator and border color.
    static let panelBorder = color(.panelBorder)
    static let footerBackground = color(.footerBackground)
    /// Single interaction accent for selection, primary actions, and navigation focus.
    static let interactionAccent = color(.interactionAccent)
    /// Decorative signal marker. Do not use this for status or interactive text.
    static let signalAccent = color(.signalAccent)
    /// Shared panel geometry for Quiet surfaces.
    static let panelCornerRadius: CGFloat = 8
    static let panelHairlineWidth: CGFloat = 1

    /// No configuration present.
    static let stateUnconfigured = color(.stateUnconfigured)
    /// All required fields filled; ready to arm.
    static let stateReady = color(.stateReady)
    /// Armed and awaiting explicit start.
    static let stateArmed = color(.stateArmed)
    /// In the process of establishing a P2P connection.
    static let stateConnecting = color(.stateConnecting)
    /// Session is live and passing media.
    static let stateLive = color(.stateLive)
    /// An unrecoverable error has occurred.
    static let stateError = color(.stateError)
    /// Warning text and icon color with a WCAG-compliant light-mode variant.
    static let stateWarning = color(.stateWarning)
    /// Warning banner background paired with `stateWarning`.
    static let stateWarningBackground = color(.stateWarningBackground)

    /// Safe level: −∞ to −12 dBFS.
    static let meterSafe = color(.meterSafe)
    /// Caution level: −12 to −3 dBFS.
    static let meterCaution = color(.meterCaution)
    /// Clip level: −3 to 0 dBFS.
    static let meterClip = color(.meterClip)

    static func color(
        _ role: AppColorRole,
        scheme: ColorScheme? = nil,
        contrast: ColorSchemeContrast? = nil
    ) -> Color {
        guard let scheme else {
            return dynamicColor(role)
        }
        let contrast = contrast ?? .standard
        return colorTheme.color(for: role, scheme: scheme, contrast: contrast)
    }

    private static func dynamicColor(_ role: AppColorRole) -> Color {
        #if canImport(AppKit)
        Color(nsColor: NSColor(name: nil) { appearance in
            let environment = AppColorEnvironment(appearance: appearance)
            return colorTheme.components(
                for: role,
                scheme: environment.scheme,
                contrast: environment.contrast
            ).nsColor
        })
        #else
        colorTheme.color(for: role, scheme: .dark, contrast: .standard)
        #endif
    }

}
