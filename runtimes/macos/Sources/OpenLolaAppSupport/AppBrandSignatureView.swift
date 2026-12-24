// Draws the Open LoLa mark and wordmark from the same outlines as the published logo files.
import SwiftUI

/// Two players on one note: an open notehead with a stem for each of them, as in printed music.
/// Coordinates are those of the 256-point mark in `.github/assets/open-lola-mark-light.svg`.
enum AppUnisonNote {
    static let size: CGFloat = 256
    static let center = CGPoint(x: 128, y: 128)
    static let stemWidth: CGFloat = 25
    /// Where the head is widest: the stems leave it there, the right one upward, the left one downward.
    static let shoulder = CGPoint(x: 72.94, y: -14.01)

    static let head = ellipse(width: 152, height: 110, degrees: -24)
    static let counter = ellipse(width: 106, height: 56, degrees: -33)

    /// The right stem from `top` and the left stem to `bottom`, both in the mark's coordinates.
    static func stems(top: CGFloat, bottom: CGFloat) -> Path {
        var path = Path()
        path.addRect(CGRect(
            x: center.x + shoulder.x - stemWidth, y: top,
            width: stemWidth, height: center.y + shoulder.y - top
        ))
        path.addRect(CGRect(
            x: center.x - shoulder.x, y: center.y - shoulder.y,
            width: stemWidth, height: bottom - center.y + shoulder.y
        ))
        return path
    }

    private static func ellipse(width: CGFloat, height: CGFloat, degrees: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: -width / 2, y: -height / 2, width: width, height: height))
            .applying(CGAffineTransform(rotationAngle: degrees * .pi / 180))
            .applying(CGAffineTransform(translationX: center.x, y: center.y))
    }
}

/// A notehead that marks a step: open while it is ahead, filled once it is reached.
struct AppNoteheadBullet: View {
    let filled: Bool

    var body: some View {
        Ellipse()
            .rotation(.degrees(-24))
            .stroke(lineWidth: 1.5)
            .background { Ellipse().rotation(.degrees(-24)).fill(filled ? AnyShapeStyle(.foreground) : AnyShapeStyle(.clear)) }
            .frame(width: 11, height: 8)
            .frame(width: 16, height: 16)
            .accessibilityHidden(true)
    }
}

enum AppBrandSignaturePolicy {
    static let masterName = "Open LoLa"
    static let descriptor = "Low-latency audio and video sessions"
}

struct AppBrandSignature: View {
    var body: some View {
        AppWordmark()
            .fill(AppDesignSystem.interactionAccent)
            .aspectRatio(AppWordmark.size.width / AppWordmark.size.height, contentMode: .fit)
            .frame(height: 33)
            .help("sample[0]")
            .accessibilityElement()
            .accessibilityLabel(AppBrandSignaturePolicy.masterName)
            .accessibilityValue(AppBrandSignaturePolicy.descriptor)
            .accessibilityAddTraits(.isImage)
    }
}

/// The name in letters made from the notehead and stems of the mark.
struct AppWordmark: Shape {
    static let size = CGSize(width: 764.44, height: 195)

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width / Self.size.width, rect.height / Self.size.height)
        return Self.outline.applying(CGAffineTransform(
            a: scale, b: 0, c: 0, d: scale,
            tx: rect.midX - Self.size.width * scale / 2, ty: rect.midY - Self.size.height * scale / 2
        ))
    }

    private static let outline = parse(outlineData)

    /// Reads the four absolute commands the outline uses: move, line, curve and close.
    static func parse(_ data: String) -> Path {
        var path = Path()
        let scanner = Scanner(string: data)
        func point() -> CGPoint? {
            guard let horizontal = scanner.scanDouble(), let vertical = scanner.scanDouble() else { return nil }
            return CGPoint(x: horizontal, y: vertical)
        }
        while let command = scanner.scanCharacter() {
            switch command {
            case "M": if let end = point() { path.move(to: end) }
            case "L": if let end = point() { path.addLine(to: end) }
            case "C":
                if let first = point(), let second = point(), let end = point() {
                    path.addCurve(to: end, control1: first, control2: second)
                }
            case "Z": path.closeSubpath()
            default: continue
            }
        }
        return path
    }

    /// The same path data as in `.github/assets/open-lola-wordmark-light.svg`.
    private static let outlineData = """
    M97.96 78.66C106.61 98.09 93.17 122.94 67.95 134.17C42.72 145.4 15.26 138.76 6.61 119.34
    C-2.04 99.91 11.4 75.06 36.63 63.83C61.85 52.6 89.32 59.24 97.96 78.66ZM80.7 81.25
    C74.55 71.41 56.85 71.39 41.16 81.19C25.47 91 17.73 106.92 23.88 116.75
    C30.02 126.59 47.73 126.61 63.42 116.81C79.11 107 86.84 91.08 80.7 81.25ZM209.54 78.66
    C218.19 98.09 204.75 122.94 179.52 134.17C154.29 145.4 126.83 138.76 118.18 119.34
    C109.54 99.91 122.97 75.06 148.2 63.83C173.43 52.6 200.89 59.24 209.54 78.66ZM192.27 81.25
    C186.12 71.41 168.42 71.39 152.73 81.19C137.04 91 129.31 106.92 135.45 116.75
    C141.6 126.59 159.3 126.61 174.99 116.81C190.68 107 198.42 91.08 192.27 81.25ZM115.57 106.83L132.57 106.83
    L132.57 191L115.57 191ZM295.07 132.23C275.62 142.54 252.8 142.03 238.89 130.98
    C224.97 119.93 223.25 100.95 234.66 84.26C246.06 67.57 267.9 57.1 288.4 58.5
    C308.91 59.89 323.26 72.82 323.71 90.32L245.63 113.74C247.48 119.49 252.79 123.22 260.26 123.99
    C267.74 124.77 276.67 122.53 284.86 117.83ZM304.52 82.47C300.64 74.48 289.46 71.72 276.6 75.58
    C263.73 79.44 251.95 89.08 247.13 99.69ZM338.72 139.63L338.72 106.83L338.72 106.83
    C338.72 84.81 360.34 63.46 387.01 59.13C413.68 54.81 435.3 69.15 435.3 91.17L435.3 139.63L418.3 139.63
    L418.3 90.76C418.3 76.73 404.29 69.05 387.01 73.6C369.73 78.16 355.72 93.22 355.72 107.24L355.72 139.63Z
    M488.3 4L505.3 4L505.3 139.63L488.3 139.63ZM614.26 78.66C622.91 98.09 609.47 122.94 584.24 134.17
    C559.01 145.4 531.55 138.76 522.91 119.34C514.26 99.91 527.7 75.06 552.92 63.83
    C578.15 52.6 605.61 59.24 614.26 78.66ZM596.99 81.25C590.85 71.41 573.14 71.39 557.45 81.19
    C541.76 91 534.03 106.92 540.17 116.75C546.32 126.59 564.02 126.61 579.71 116.81
    C595.4 107 603.14 91.08 596.99 81.25ZM631.87 4L648.87 4L648.87 139.63L631.87 139.63ZM757.83 78.66
    C766.48 98.09 753.04 122.94 727.82 134.17C702.59 145.4 675.13 138.76 666.48 119.34
    C657.83 99.91 671.27 75.06 696.5 63.83C721.72 52.6 749.19 59.24 757.83 78.66ZM740.57 81.25
    C734.42 71.41 716.72 71.39 701.03 81.19C685.34 91 677.6 106.92 683.75 116.75
    C689.89 126.59 707.59 126.61 723.28 116.81C738.97 107 746.71 91.08 740.57 81.25ZM743.44 91.17L760.44 91.17
    L760.44 139.63L743.44 139.63Z
    """
}
