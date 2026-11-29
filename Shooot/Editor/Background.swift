import AppKit
import SwiftUI

/// Staging of a capture: background, padding, rounded corners, shadow and aspect ratio.
struct BackgroundStyle: Codable, Equatable {
    var preset: BackgroundPreset = .graphite
    var padding: CGFloat = 56
    var cornerRadius: CGFloat = 10
    var shadow: CGFloat = 0.6
    var aspect: AspectRatio = .auto
    /// Solid color picked with the eyedropper; overrides the preset.
    var customColor: RGBColor?
    /// Padding proportional to the capture (otherwise: fixed padding, identical across a series).
    var scalesPadding: Bool = true
    /// Exact size of the final file, in pixels (social networks, documentation); enforces the ratio.
    var exportPixelSize: CGSize?

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        preset = (try? c.decodeIfPresent(BackgroundPreset.self, forKey: .preset)) ?? .graphite
        padding = try c.decodeIfPresent(CGFloat.self, forKey: .padding) ?? 56
        cornerRadius = try c.decodeIfPresent(CGFloat.self, forKey: .cornerRadius) ?? 10
        shadow = try c.decodeIfPresent(CGFloat.self, forKey: .shadow) ?? 0.6
        aspect = try c.decodeIfPresent(AspectRatio.self, forKey: .aspect) ?? .auto
        customColor = try c.decodeIfPresent(RGBColor.self, forKey: .customColor)
        scalesPadding = try c.decodeIfPresent(Bool.self, forKey: .scalesPadding) ?? true
        exportPixelSize = try c.decodeIfPresent(CGSize.self, forKey: .exportPixelSize)
    }

    /// Light or dark background (for the hairline around the content).
    func isLight(sampled: RGBColor?) -> Bool {
        if let customColor { return customColor.luminance > 0.6 }
        if preset == .auto, let sampled { return sampled.luminance > 0.6 }
        return preset.isLight
    }

    /// Effective padding: proportional to the capture size, so a small capture
    /// isn't swamped and a large one doesn't look cramped.
    func effectivePadding(for content: CGSize) -> CGFloat {
        guard scalesPadding else { return padding.rounded() }
        let factor = min(max(min(content.width, content.height) / 500, 0.4), 1.6)
        return (padding * factor).rounded()
    }

    /// Canvas size and content position, for a given content size (in points).
    func layout(for content: CGSize) -> (canvas: CGSize, contentOrigin: CGPoint) {
        let padding = effectivePadding(for: content)
        var width = content.width + padding * 2
        var height = content.height + padding * 2
        if let ratio = exportPixelSize.map({ $0.width / max($0.height, 1) }) ?? aspect.ratio {
            if width / height < ratio { width = height * ratio } else { height = width / ratio }
        }
        let canvas = CGSize(width: width.rounded(), height: height.rounded())
        let origin = CGPoint(
            x: ((canvas.width - content.width) / 2).rounded(),
            y: ((canvas.height - content.height) / 2).rounded()
        )
        return (canvas, origin)
    }
}

enum AspectRatio: String, CaseIterable, Identifiable, Codable {
    case auto, square, fourThree, threeTwo, sixteenNine, fourFive, threeFour, nineSixteen

    var id: String { rawValue }

    var ratio: CGFloat? {
        switch self {
        case .auto: nil
        case .square: 1
        case .fourThree: 4.0 / 3
        case .threeTwo: 3.0 / 2
        case .sixteenNine: 16.0 / 9
        case .fourFive: 4.0 / 5
        case .threeFour: 3.0 / 4
        case .nineSixteen: 9.0 / 16
        }
    }

    var title: String {
        switch self {
        case .auto: String(localized: "Auto")
        case .square: "1:1"
        case .fourThree: "4:3"
        case .threeTwo: "3:2"
        case .sixteenNine: "16:9"
        case .fourFive: "4:5"
        case .threeFour: "3:4"
        case .nineSixteen: "9:16"
        }
    }
}

/// Hand-drawn backgrounds: a base gradient and hand-placed glows,
/// so each background has its own light (not the same halo everywhere).
enum BackgroundPreset: String, CaseIterable, Identifiable, Codable {
    case auto, blurred, graphite, mist, white, signal, ocean, night, moss, ember, steel, sky

    var id: String { rawValue }

    struct Glow {
        let color: NSColor
        /// Center as a fraction of the canvas (0…1, origin at top left).
        let center: CGPoint
        /// Radius as a fraction of the largest dimension.
        let radius: CGFloat
    }

    static func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }

    /// Base gradient, from top-left to bottom-right.
    var colors: [NSColor] {
        func c(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor { Self.color(hex, alpha) }
        switch self {
        case .auto: return [c(0x3A3A40), c(0x26262A), c(0x161618)]
        case .blurred: return [c(0x6A7080), c(0x353A46), c(0x1E2028)]
        case .graphite: return [c(0x3A3A40), c(0x26262A), c(0x161618)]
        case .mist: return [c(0xF5F6F8), c(0xE6E9EE), c(0xD6DBE2)]
        case .white: return [c(0xFFFFFF)]
        case .signal: return [c(0xFFE58A), c(0xFFC740), c(0xF2A10C)]
        case .ocean: return [c(0x0B2A4D), c(0x0D4A8C), c(0x0A1F3D)]
        case .night: return [c(0x1A2147), c(0x0E1430), c(0x070A1C)]
        case .moss: return [c(0x2F5E43), c(0x1B3A2A), c(0x0F2218)]
        case .ember: return [c(0x5A1620), c(0x2E0D12), c(0x1A0709)]
        case .steel: return [c(0x8D97A6), c(0x5B6676), c(0x363E4B)]
        case .sky: return [c(0xE6F1FF), c(0xBCD7F8), c(0x93BBEE)]
        }
    }

    var glows: [Glow] {
        func c(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor { Self.color(hex, alpha) }
        switch self {
        case .white, .blurred: return []
        case .auto: return [
            Glow(color: c(0xFFFFFF, 0.14), center: CGPoint(x: 0.3, y: -0.15), radius: 0.85),
            Glow(color: c(0x8C93A3, 0.10), center: CGPoint(x: 1.0, y: 1.1), radius: 0.6),
        ]
        case .graphite: return [
            Glow(color: c(0xFFFFFF, 0.14), center: CGPoint(x: 0.3, y: -0.15), radius: 0.85),
            Glow(color: c(0x8C93A3, 0.10), center: CGPoint(x: 1.0, y: 1.1), radius: 0.6),
        ]
        case .mist: return [Glow(color: c(0xFFFFFF, 0.8), center: CGPoint(x: 0.15, y: 0.05), radius: 0.7)]
        case .signal: return [
            Glow(color: c(0xFFF4C2, 0.7), center: CGPoint(x: 0.1, y: 0.0), radius: 0.6),
            Glow(color: c(0xE5700A, 0.35), center: CGPoint(x: 1.0, y: 1.0), radius: 0.7),
        ]
        case .ocean: return [
            Glow(color: c(0x2F7BF6, 0.55), center: CGPoint(x: 0.9, y: 0.95), radius: 0.75),
            Glow(color: c(0x5EEAD4, 0.22), center: CGPoint(x: 0.05, y: 0.1), radius: 0.55),
        ]
        case .night: return [
            Glow(color: c(0x6B5BD2, 0.4), center: CGPoint(x: 0.95, y: 0.05), radius: 0.7),
            Glow(color: c(0x2B6CB0, 0.25), center: CGPoint(x: 0.0, y: 1.0), radius: 0.6),
        ]
        case .moss: return [
            Glow(color: c(0x8FC79A, 0.3), center: CGPoint(x: 0.1, y: 0.05), radius: 0.6),
            Glow(color: c(0xC9B458, 0.14), center: CGPoint(x: 1.0, y: 1.0), radius: 0.6),
        ]
        case .ember: return [
            Glow(color: c(0xF2643D, 0.55), center: CGPoint(x: 0.05, y: 1.0), radius: 0.8),
            Glow(color: c(0xFFB020, 0.2), center: CGPoint(x: 0.95, y: 0.0), radius: 0.5),
        ]
        case .steel: return [Glow(color: c(0xE3E8EF, 0.35), center: CGPoint(x: 0.5, y: -0.05), radius: 0.75)]
        case .sky: return [Glow(color: c(0xFFFFFF, 0.6), center: CGPoint(x: 0.85, y: 0.05), radius: 0.6)]
        }
    }

    var label: LocalizedStringKey {
        switch self {
        case .auto: "Auto (from capture)"
        case .blurred: "Blurred capture"
        case .graphite: "Graphite"
        case .mist: "Mist"
        case .white: "White"
        case .signal: "Signal"
        case .ocean: "Ocean"
        case .night: "Night"
        case .moss: "Moss"
        case .ember: "Ember"
        case .steel: "Steel"
        case .sky: "Sky"
        }
    }

    /// Light background: the hairline around the content will be dark rather than light.
    var isLight: Bool {
        switch self {
        case .mist, .white, .signal, .sky: true
        default: false
        }
    }

    /// Faithful preview (gradient + glows), rendered by the same engine as the export.
    func swatchImage(sampled: RGBColor?) -> NSImage {
        let key = "\(rawValue)-\(sampled.map { "\($0.red)\($0.green)\($0.blue)" } ?? "")" as NSString
        if let cached = Self.swatchCache.object(forKey: key) { return cached }
        let size = CGSize(width: 36, height: 36)
        let image = NSImage(size: size, flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            var style = BackgroundStyle()
            style.preset = self
            BackgroundRenderer.drawFill(style, sampled: sampled, in: rect, context: context)
            return true
        }
        Self.swatchCache.setObject(image, forKey: key)
        return image
    }

    private static let swatchCache = NSCache<NSString, NSImage>()
}

/// Serializable color (sRGB).
struct RGBColor: Codable, Equatable {
    var red: Double
    var green: Double
    var blue: Double

    init(red: Double, green: Double, blue: Double) {
        self.red = red; self.green = green; self.blue = blue
    }

    init(_ color: NSColor) {
        let srgb = color.usingColorSpace(.sRGB) ?? color
        red = Double(srgb.redComponent); green = Double(srgb.greenComponent); blue = Double(srgb.blueComponent)
    }

    var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
    var luminance: Double { 0.299 * red + 0.587 * green + 0.114 * blue }
}

/// Background style saved under a name.
struct NamedStyle: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var style: BackgroundStyle
    /// Annotation style (color, width, text, counters): a whole series looks consistent.
    var annotation: AnnotationStyle?
}

enum BackgroundRenderer {
    /// Draws the background onto `canvas` (flipped coordinates, in points).
    static func drawFill(_ style: BackgroundStyle, sampled: RGBColor?, backdrop: CGImage? = nil, in canvas: CGRect, context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: canvas)
        let space = CGColorSpace(name: CGColorSpace.sRGB)

        // Blurred capture as background: fills the canvas, darkened and vignetted.
        if style.customColor == nil, style.preset == .blurred, let backdrop {
            let imageRatio = CGFloat(backdrop.width) / CGFloat(max(backdrop.height, 1))
            var drawRect = canvas
            if canvas.width / canvas.height > imageRatio {
                drawRect.size.height = canvas.width / imageRatio
                drawRect.origin.y = canvas.midY - drawRect.height / 2
            } else {
                drawRect.size.width = canvas.height * imageRatio
                drawRect.origin.x = canvas.midX - drawRect.width / 2
            }
            context.saveGState()
            context.translateBy(x: drawRect.minX, y: drawRect.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(backdrop, in: CGRect(origin: .zero, size: drawRect.size))
            context.restoreGState()
            context.setFillColor(NSColor.black.withAlphaComponent(0.22).cgColor)
            context.fill(canvas)
            let extent = max(canvas.width, canvas.height)
            if let vignette = CGGradient(colorsSpace: space, colors: [NSColor.black.withAlphaComponent(0).cgColor, NSColor.black.withAlphaComponent(0.28).cgColor] as CFArray, locations: [0.5, 1]) {
                let center = CGPoint(x: canvas.midX, y: canvas.midY)
                context.drawRadialGradient(vignette, startCenter: center, startRadius: 0, endCenter: center, endRadius: extent * 0.75, options: [.drawsAfterEndLocation])
            }
            return
        }

        // Solid color (eyedropper) or color derived from the capture: subtle tonal gradient.
        if let base = style.customColor ?? (style.preset == .auto ? sampled : nil) {
            let color = base.nsColor
            let top = color.blended(withFraction: 0.08, of: .white) ?? color
            let bottom = color.blended(withFraction: 0.12, of: .black) ?? color
            if let gradient = CGGradient(colorsSpace: space, colors: [top.cgColor, bottom.cgColor] as CFArray, locations: nil) {
                context.drawLinearGradient(gradient, start: CGPoint(x: canvas.midX, y: canvas.minY), end: CGPoint(x: canvas.midX, y: canvas.maxY), options: [])
            }
            // Soft light at the top left and slightly darkened edges: adds depth.
            let extent = max(canvas.width, canvas.height)
            if let glow = CGGradient(colorsSpace: space, colors: [NSColor.white.withAlphaComponent(0.16).cgColor, NSColor.white.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1]) {
                let center = CGPoint(x: canvas.minX + canvas.width * 0.25, y: canvas.minY - canvas.height * 0.1)
                context.drawRadialGradient(glow, startCenter: center, startRadius: 0, endCenter: center, endRadius: extent * 0.8, options: [])
            }
            if let vignette = CGGradient(colorsSpace: space, colors: [NSColor.black.withAlphaComponent(0).cgColor, NSColor.black.withAlphaComponent(0.22).cgColor] as CFArray, locations: [0.55, 1]) {
                let center = CGPoint(x: canvas.midX, y: canvas.midY)
                context.drawRadialGradient(vignette, startCenter: center, startRadius: 0, endCenter: center, endRadius: extent * 0.75, options: [.drawsAfterEndLocation])
            }
            return
        }

        let preset = style.preset
        let colors = preset.colors
        if colors.count == 1 {
            context.setFillColor(colors[0].cgColor)
            context.fill(canvas)
        } else if let gradient = CGGradient(colorsSpace: space, colors: colors.map(\.cgColor) as CFArray, locations: nil) {
            context.drawLinearGradient(
                gradient,
                start: CGPoint(x: canvas.minX, y: canvas.minY),
                end: CGPoint(x: canvas.maxX, y: canvas.maxY),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
        let extent = max(canvas.width, canvas.height)
        for glow in preset.glows {
            guard let gradient = CGGradient(
                colorsSpace: space,
                colors: [glow.color.cgColor, glow.color.withAlphaComponent(0).cgColor] as CFArray,
                locations: [0, 1]
            ) else { continue }
            let center = CGPoint(x: canvas.minX + canvas.width * glow.center.x, y: canvas.minY + canvas.height * glow.center.y)
            context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: extent * glow.radius, options: [])
        }
        // Dark backgrounds: slight vignette, for depth.
        if !preset.isLight, colors.count > 1,
           let vignette = CGGradient(colorsSpace: space, colors: [NSColor.black.withAlphaComponent(0).cgColor, NSColor.black.withAlphaComponent(0.2).cgColor] as CFArray, locations: [0.55, 1]) {
            let center = CGPoint(x: canvas.midX, y: canvas.midY)
            context.drawRadialGradient(vignette, startCenter: center, startRadius: 0, endCenter: center, endRadius: extent * 0.75, options: [.drawsAfterEndLocation])
        }
    }

    /// Dominant saturated hue inside the capture (buttons, links, icons), or nil if everything is neutral.
    static func accentColor(of image: CGImage) -> RGBColor? {
        let size = 32
        guard let context = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        guard let data = context.data else { return nil }
        let bytes = data.bindMemory(to: UInt8.self, capacity: size * size * 4)
        // Hue histogram (12 sectors), weighted by saturation.
        var buckets = [(weight: Double, r: Double, g: Double, b: Double)](repeating: (0, 0, 0, 0), count: 12)
        for i in 0..<(size * size) {
            let r = Double(bytes[i * 4]) / 255, g = Double(bytes[i * 4 + 1]) / 255, b = Double(bytes[i * 4 + 2]) / 255
            let maximum = max(r, g, b), minimum = min(r, g, b), chroma = maximum - minimum
            guard chroma > 0.25, maximum > 0.25 else { continue }
            var hue: Double
            if maximum == r { hue = (g - b) / chroma } else if maximum == g { hue = 2 + (b - r) / chroma } else { hue = 4 + (r - g) / chroma }
            hue = (hue / 6).truncatingRemainder(dividingBy: 1); if hue < 0 { hue += 1 }
            let index = min(11, Int(hue * 12))
            buckets[index].weight += chroma
            buckets[index].r += r * chroma; buckets[index].g += g * chroma; buckets[index].b += b * chroma
        }
        // Needs a real colored area (≈ 4% of the image), not a small isolated badge.
        guard let best = buckets.max(by: { $0.weight < $1.weight }), best.weight > 18 else { return nil }
        return RGBColor(red: best.r / best.weight, green: best.g / best.weight, blue: best.b / best.weight)
    }

    /// Dominant color of the capture's edge, darkened: the “Auto” background.
    static func sampleEdgeColor(of image: CGImage) -> RGBColor? {
        let size = 24
        guard let context = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        guard let data = context.data else { return nil }
        let bytes = data.bindMemory(to: UInt8.self, capacity: size * size * 4)
        var r = 0.0, g = 0.0, b = 0.0, n = 0.0
        for y in 0..<size {
            for x in 0..<size where x <= 1 || y <= 1 || x >= size - 2 || y >= size - 2 {
                let o = (y * size + x) * 4
                // Transparent edges (window shadow): not the content's color.
                guard bytes[o + 3] > 200 else { continue }
                r += Double(bytes[o]); g += Double(bytes[o + 1]); b += Double(bytes[o + 2]); n += 1
            }
        }
        guard n > 0 else { return nil }
        let edge = RGBColor(red: r / n / 255, green: g / n / 255, blue: b / n / 255)

        // Neutral, dark edge (typical dark mode): use the capture's accent color,
        // darkened, for a background with character instead of a flat gray.
        let edgeSaturation = max(edge.red, edge.green, edge.blue) - min(edge.red, edge.green, edge.blue)
        if edge.luminance < 0.35, edgeSaturation < 0.08 {
            guard let accent = accentColor(of: image) else {
                // Nothing colorful: a lit midnight blue, noticeably lighter than the capture.
                return RGBColor(red: 0.24, green: 0.28, blue: 0.38)
            }
            let tone = 0.38 / max(accent.luminance, 0.05)
            return RGBColor(red: min(1, accent.red * tone), green: min(1, accent.green * tone), blue: min(1, accent.blue * tone))
        }
        // The background must stand out from the capture's edge: lighten a dark edge,
        // darken a light edge (never “darker than the dark capture”).
        let mix: (Double, Double) -> Double = { value, target in value + (target - value) * 0.32 }
        if edge.luminance < 0.35 {
            // Lightens while keeping and boosting the capture's hue (no dull gray, no blue drift).
            let average = (edge.red + edge.green + edge.blue) / 3
            let saturate: (Double) -> Double = { min(1, max(0, average + ($0 - average) * 1.8)) }
            let lift = 0.42
            return RGBColor(red: mix(saturate(edge.red), lift), green: mix(saturate(edge.green), lift), blue: mix(saturate(edge.blue), lift))
        }
        return RGBColor(red: edge.red * 0.72, green: edge.green * 0.72, blue: edge.blue * 0.72)
    }

    /// Drop shadow under the content, intensity 0…1. On a dark background, a light glow
    /// takes over so the content still lifts off.
    static func drawShadow(for content: CGRect, radius: CGFloat, intensity: CGFloat, darkBackground: Bool = false, context: CGContext) {
        guard intensity > 0 else { return }
        let path = CGPath(roundedRect: content, cornerWidth: radius, cornerHeight: radius, transform: nil)
        if darkBackground {
            context.saveGState()
            context.setFillColor(NSColor.white.withAlphaComponent(0.01).cgColor)
            context.setShadow(offset: .zero, blur: 44 * intensity, color: NSColor.white.withAlphaComponent(0.32 * intensity).cgColor)
            context.addPath(path)
            context.fillPath()
            context.restoreGState()
        }
        context.saveGState()
        context.setFillColor(NSColor.black.cgColor)
        context.setShadow(offset: CGSize(width: 0, height: -2), blur: 4, color: NSColor.black.withAlphaComponent(0.25 * intensity).cgColor)
        context.addPath(path)
        context.fillPath()
        context.setShadow(offset: CGSize(width: 0, height: -18 * intensity), blur: 48 * intensity, color: NSColor.black.withAlphaComponent(0.45 * intensity).cgColor)
        context.addPath(path)
        context.fillPath()
        context.restoreGState()
    }
}

/// Common exact sizes for publishing or documentation.
struct ExactSize {
    let name: String
    let size: CGSize

    static let all: [ExactSize] = [
        ExactSize(name: "X", size: CGSize(width: 1600, height: 900)),
        ExactSize(name: "LinkedIn", size: CGSize(width: 1200, height: 627)),
        ExactSize(name: "Instagram", size: CGSize(width: 1080, height: 1350)),
        ExactSize(name: "Dribbble", size: CGSize(width: 1600, height: 1200)),
        ExactSize(name: "YouTube", size: CGSize(width: 1280, height: 720)),
        ExactSize(name: "Open Graph", size: CGSize(width: 1200, height: 630)),
    ]
}
