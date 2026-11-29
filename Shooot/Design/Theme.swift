import AppKit
import CoreText
import SwiftUI

/// "Precision instrument" visual language.
///
/// - A single signal yellow, reserved for what is targeted or active.
/// - Instrument surfaces (overlay, viewfinder) are always dark.
/// - All measurements in SF Pro Condensed with tabular figures.
nonisolated enum Theme {
    /// Autofocus yellow #FFD240.
    static let signal = Color(red: 1.0, green: 0.824, blue: 0.251)
    static var signalNS: NSColor { NSColor(srgbRed: 1.0, green: 0.824, blue: 0.251, alpha: 1) }

    /// Graphite for instrument surfaces.
    static let panel = Color(red: 0.11, green: 0.11, blue: 0.118)
    static var panelNS: NSColor { NSColor(srgbRed: 0.11, green: 0.11, blue: 0.118, alpha: 1) }

    static let hairline = Color.white.opacity(0.14)

    /// Font for measurements (dimensions, coordinates, shortcuts).
    static func readout(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight).width(.condensed).monospacedDigit()
    }

    static func readoutNS(_ size: CGFloat, _ weight: NSFont.Weight = .semibold) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight, width: .condensed)
        let tabular: [NSFontDescriptor.FeatureKey: Int] = [
            .typeIdentifier: kNumberSpacingType,
            .selectorIdentifier: kMonospacedNumbersSelector,
        ]
        let descriptor = base.fontDescriptor.addingAttributes([.featureSettings: [tabular]])
        return NSFont(descriptor: descriptor, size: size) ?? base
    }
}

/// Focus brackets at the four corners of a rectangle.
nonisolated struct AFBrackets: Shape {
    var length: CGFloat = 18

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let l = min(length, rect.width / 3, rect.height / 3)
        for (corner, dx, dy) in [
            (CGPoint(x: rect.minX, y: rect.minY), l, l),
            (CGPoint(x: rect.maxX, y: rect.minY), -l, l),
            (CGPoint(x: rect.minX, y: rect.maxY), l, -l),
            (CGPoint(x: rect.maxX, y: rect.maxY), -l, -l),
        ] {
            path.move(to: CGPoint(x: corner.x + dx, y: corner.y))
            path.addLine(to: corner)
            path.addLine(to: CGPoint(x: corner.x, y: corner.y + dy))
        }
        return path
    }
}

/// Primary action: the app's only filled button, in signal yellow.
struct PrimaryButtonStyle: ButtonStyle {
    var height: CGFloat = 30

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color(white: 0.08))
            .padding(.horizontal, 18)
            .frame(height: height)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Theme.signal.opacity(configuration.isPressed ? 0.8 : 1))
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// System accessibility settings, read at animation time.
enum Motion {
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Announces a message to VoiceOver.
    static func announce(_ text: String) {
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue]
        )
    }
}

/// Subtle secondary button (light or dark windows).
struct PanelSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.primary.opacity(configuration.isPressed ? 0.6 : 0.85))
            .padding(.horizontal, 16)
            .frame(height: 30)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
