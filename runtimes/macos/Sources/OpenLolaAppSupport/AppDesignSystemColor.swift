// Renders AppDesignSystemColor in the operator interface, keeping SwiftUI presentation distinct from execution and persistence state.
import Foundation
#if canImport(AppKit)
import AppKit
#endif
import SwiftUI

enum AppColorRole: Sendable {
    case appBackground
    case sidebarBackground
    case panelBackground
    case elevatedBackground
    case panelBorder
    case interactionAccent
    case signalAccent
    case onSignal
    case stageBackground
    case onStage
    case onStageSecondary
    case stateUnconfigured
    case stateReady
    case stateArmed
    case stateConnecting
    case stateLive
    case stateError
    case stateWarning
    case stateWarningBackground
    case meterSafe
    case meterCaution
    case meterClip
}

struct AppColorTheme: Sendable {
    private let palettes: [AppColorRole: AppColorPalette] = [
        .appBackground: AppColorPalette(
            lightStandard: AppColorComponents(hex: 0xFFFFFF),
            lightIncreased: AppColorComponents(hex: 0xFFFFFF),
            darkStandard: AppColorComponents(hex: 0x1D1E21),
            darkIncreased: AppColorComponents(hex: 0x101113)
        ),
        .sidebarBackground: AppColorPalette(
            lightStandard: AppColorComponents(hex: 0xF1F2F4),
            lightIncreased: AppColorComponents(hex: 0xF5F6F7),
            darkStandard: AppColorComponents(hex: 0x17181A),
            darkIncreased: AppColorComponents(hex: 0x0A0B0C)
        ),
        .panelBackground: AppColorPalette(
            lightStandard: AppColorComponents(hex: 0xF6F7F8),
            lightIncreased: AppColorComponents(hex: 0xF6F7F8),
            darkStandard: AppColorComponents(hex: 0x26282B),
            darkIncreased: AppColorComponents(hex: 0x2A2C30)
        ),
        .elevatedBackground: AppColorPalette(
            lightStandard: AppColorComponents(hex: 0xF6F7F8),
            lightIncreased: AppColorComponents(hex: 0xF6F7F8),
            darkStandard: AppColorComponents(hex: 0x26282B),
            darkIncreased: AppColorComponents(hex: 0x2A2C30)
        ),
        .panelBorder: AppColorPalette(
            lightStandard: AppColorComponents(hex: 0x121316, alpha: 0.13),
            lightIncreased: AppColorComponents(hex: 0x121316, alpha: 0.5),
            darkStandard: AppColorComponents(hex: 0xF4F5F7, alpha: 0.14),
            darkIncreased: AppColorComponents(hex: 0xF4F5F7, alpha: 0.5)
        ),
        .interactionAccent: AppColorPalette(
            lightStandard: AppColorComponents(hex: 0x121316),
            lightIncreased: AppColorComponents(hex: 0x000000),
            darkStandard: AppColorComponents(hex: 0xF4F5F7),
            darkIncreased: AppColorComponents(hex: 0xFFFFFF)
        ),
        .signalAccent: AppColorPalette(
            lightStandard: AppColorComponents(hex: 0xFFE200),
            darkStandard: AppColorComponents(hex: 0xFFE200)
        ),
        .onSignal: AppColorPalette(
            lightStandard: AppColorComponents(hex: 0x121316),
            lightIncreased: AppColorComponents(hex: 0x000000),
            darkStandard: AppColorComponents(hex: 0x121316),
            darkIncreased: AppColorComponents(hex: 0x000000)
        ),
        .stageBackground: AppColorPalette(
            lightStandard: AppColorComponents(hex: 0x121316),
            lightIncreased: AppColorComponents(hex: 0x000000),
            darkStandard: AppColorComponents(hex: 0x0B0C0D),
            darkIncreased: AppColorComponents(hex: 0x000000)
        ),
        .onStage: AppColorPalette(
            lightStandard: AppColorComponents(hex: 0xF4F5F7),
            lightIncreased: AppColorComponents(hex: 0xFFFFFF),
            darkStandard: AppColorComponents(hex: 0xF4F5F7),
            darkIncreased: AppColorComponents(hex: 0xFFFFFF)
        ),
        .onStageSecondary: AppColorPalette(
            lightStandard: AppColorComponents(hex: 0xA9AEB6),
            lightIncreased: AppColorComponents(hex: 0xD5D8DD),
            darkStandard: AppColorComponents(hex: 0xA9AEB6),
            darkIncreased: AppColorComponents(hex: 0xD5D8DD)
        ),
        .stateUnconfigured: AppColorPalette(
            lightStandard: AppColorComponents(hex: 0x5B616A),
            lightIncreased: AppColorComponents(hex: 0x3C4148),
            darkStandard: AppColorComponents(hex: 0xA3A8B0),
            darkIncreased: AppColorComponents(hex: 0xD0D4DA)
        ),
        .stateReady: AppColorPalette(
            lightStandard: AppColorComponents(hex: 0x3A4048),
            lightIncreased: AppColorComponents(hex: 0x24282E),
            darkStandard: AppColorComponents(hex: 0xC9CDD4),
            darkIncreased: AppColorComponents(hex: 0xF4F5F7)
        ),
        .stateArmed: AppColorPalette(
            lightStandard: AppColorComponents(hex: 0x121316),
            lightIncreased: AppColorComponents(hex: 0x000000),
            darkStandard: AppColorComponents(hex: 0xFFE200),
            darkIncreased: AppColorComponents(hex: 0xFFEB4D)
        ),
        .stateConnecting: AppColorPalette(
            lightStandard: AppColorComponents(hex: 0x0A53BE),
            lightIncreased: AppColorComponents(hex: 0x063A8A),
            darkStandard: AppColorComponents(hex: 0x6EA8FF),
            darkIncreased: AppColorComponents(hex: 0x9CC5FF)
        ),
        .stateLive: AppColorPalette(
            lightStandard: AppColorComponents(hex: 0x0B7A35),
            lightIncreased: AppColorComponents(hex: 0x06561F),
            darkStandard: AppColorComponents(hex: 0x3FD071),
            darkIncreased: AppColorComponents(hex: 0x7BE6A0)
        ),
        .stateError: AppColorPalette(
            lightStandard: AppColorComponents(hex: 0xC4161C),
            lightIncreased: AppColorComponents(hex: 0x930B10),
            darkStandard: AppColorComponents(hex: 0xFF6B66),
            darkIncreased: AppColorComponents(hex: 0xFF9C98)
        ),
        .stateWarning: AppColorPalette(
            lightStandard: AppColorComponents(hex: 0xA84300),
            lightIncreased: AppColorComponents(hex: 0x7A2F00),
            darkStandard: AppColorComponents(hex: 0xFFA54A),
            darkIncreased: AppColorComponents(hex: 0xFFC387)
        ),
        .stateWarningBackground: AppColorPalette(
            lightStandard: AppColorComponents(hex: 0xFFF1E3),
            darkStandard: AppColorComponents(hex: 0xFFA54A, alpha: 0.16)
        ),
        .meterSafe: AppColorPalette(
            lightStandard: AppColorComponents(hex: 0x22A95A),
            lightIncreased: AppColorComponents(hex: 0x0B7A35),
            darkStandard: AppColorComponents(hex: 0x3FD071),
            darkIncreased: AppColorComponents(hex: 0x7BE6A0)
        ),
        .meterCaution: AppColorPalette(
            lightStandard: AppColorComponents(hex: 0xF2A900),
            lightIncreased: AppColorComponents(hex: 0xC27C00),
            darkStandard: AppColorComponents(hex: 0xFFC53D),
            darkIncreased: AppColorComponents(hex: 0xFFD87A)
        ),
        .meterClip: AppColorPalette(
            lightStandard: AppColorComponents(hex: 0xE5262C),
            lightIncreased: AppColorComponents(hex: 0xC4161C),
            darkStandard: AppColorComponents(hex: 0xFF5A55),
            darkIncreased: AppColorComponents(hex: 0xFF8A86)
        )
    ]

    func color(for role: AppColorRole, scheme: ColorScheme, contrast: ColorSchemeContrast) -> Color {
        components(for: role, scheme: scheme, contrast: contrast).color
    }

    func components(for role: AppColorRole, scheme: ColorScheme, contrast: ColorSchemeContrast) -> AppColorComponents {
        palettes[role]?.components(scheme: scheme, contrast: contrast)
            ?? AppColorComponents(red: 0, green: 0, blue: 0)
    }
}

struct AppColorComponents: Sendable {
    let red: Double
    let green: Double
    let blue: Double
    let alpha: Double

    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            red: Double(hex >> 16 & 0xFF) / 255,
            green: Double(hex >> 8 & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            alpha: alpha
        )
    }

    var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }

    #if canImport(AppKit)
    var nsColor: NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }
    #endif

}

struct AppColorPalette: Sendable {
    let lightStandard: AppColorComponents
    let lightIncreased: AppColorComponents
    let darkStandard: AppColorComponents
    let darkIncreased: AppColorComponents

    init(
        lightStandard: AppColorComponents,
        lightIncreased: AppColorComponents? = nil,
        darkStandard: AppColorComponents,
        darkIncreased: AppColorComponents? = nil
    ) {
        self.lightStandard = lightStandard
        self.lightIncreased = lightIncreased ?? lightStandard
        self.darkStandard = darkStandard
        self.darkIncreased = darkIncreased ?? darkStandard
    }

    func components(scheme: ColorScheme, contrast: ColorSchemeContrast) -> AppColorComponents {
        switch (scheme, contrast) {
        case (.light, .increased):
            lightIncreased
        case (.light, _):
            lightStandard
        case (_, .increased):
            darkIncreased
        case (_, _):
            darkStandard
        }
    }
}

#if canImport(AppKit)
struct AppColorEnvironment {
    let scheme: ColorScheme
    let contrast: ColorSchemeContrast

    init(appearance: NSAppearance) {
        let match = appearance.bestMatch(from: [
            .accessibilityHighContrastDarkAqua,
            .darkAqua,
            .accessibilityHighContrastAqua,
            .aqua
        ])
        switch match {
        case .darkAqua, .accessibilityHighContrastDarkAqua:
            scheme = .dark
        default:
            scheme = .light
        }
        switch match {
        case .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua:
            contrast = .increased
        default:
            contrast = .standard
        }
    }
}
#endif
