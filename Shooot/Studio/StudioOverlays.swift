import CoreGraphics
import CoreImage
import CoreText
import Foundation
import Synchronization

/// Keystrokes on screen: a dark translucent pill with keycaps, centred near the bottom (or
/// the top) of the recording. A new shortcut replaces the one shown.
nonisolated struct KeystrokeOverlay: StudioOverlay {
    let items: [KeystrokeDisplay.Item]
    let position: StudioEdit.OverlayPosition
    let fontSize: CGFloat
    /// Camera bubble to keep clear of, in Core Image coordinates.
    let avoid: CGRect?
    let images: StudioTextImages

    var layer: StudioOverlayLayer { .canvas }

    func image(for frame: StudioFrameContext) -> CIImage? {
        guard let (item, opacity) = KeystrokeDisplay.state(at: frame.sourceTime, in: items), opacity > 0.001 else { return nil }
        let caps = item.isTyping ? [] : KeystrokeDisplay.caps(item.label)
        let key = "key|\(fontSize)|" + (item.isTyping ? "typing" : caps.joined(separator: "\u{1}"))
        guard let pill = images.image(key, make: { StudioOverlayRenderer.keystrokePill(caps: caps, fontSize: fontSize) }) else { return nil }
        let rect = StudioOverlayPlacement.rect(
            size: pill.extent.size, content: frame.contentRect, position: position,
            offset: 0, margin: StudioOverlayPlacement.margin(frame.contentRect), avoid: avoid
        )
        let placed = pill.transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
        return opacity < 0.999 ? StudioCompositor.withOpacity(placed, opacity) : placed
    }
}

/// Captions on screen: white text on a rounded dark box, above the keystroke pill.
nonisolated struct CaptionOverlay: StudioOverlay {
    let captions: [StudioEdit.Caption]
    let position: StudioEdit.OverlayPosition
    let fontSize: CGFloat
    /// Room kept for the keystroke pill on the same side, in pixels.
    let offset: CGFloat
    let avoid: CGRect?
    let images: StudioTextImages

    var layer: StudioOverlayLayer { .canvas }

    func image(for frame: StudioFrameContext) -> CIImage? {
        guard let (caption, opacity) = CaptionTiming.state(at: frame.sourceTime, in: captions), opacity > 0.001 else { return nil }
        let maxWidth = (frame.contentRect.width * 0.9).rounded()
        let key = "caption|\(fontSize)|\(maxWidth)|" + caption.text
        guard let box = images.image(key, make: {
            StudioOverlayRenderer.captionBox(lines: CaptionText.lines(caption.text), fontSize: fontSize, maxWidth: maxWidth)
        }) else { return nil }
        let rect = StudioOverlayPlacement.rect(
            size: box.extent.size, content: frame.contentRect, position: position,
            offset: offset, margin: StudioOverlayPlacement.margin(frame.contentRect), avoid: avoid
        )
        let placed = box.transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
        return opacity < 0.999 ? StudioCompositor.withOpacity(placed, opacity) : placed
    }
}

/// Overlay sizes, scaled with the frame so a 720p and a 4K export look the same.
nonisolated enum StudioOverlayMetrics {
    static func keystrokeFontSize(_ size: StudioEdit.OverlaySize, canvas: CGSize) -> CGFloat {
        (min(canvas.width, canvas.height) * 0.024 * factor(size)).rounded()
    }

    static func captionFontSize(_ size: StudioEdit.OverlaySize, canvas: CGSize) -> CGFloat {
        (min(canvas.width, canvas.height) * 0.03 * factor(size)).rounded()
    }

    /// Height of the keystroke pill for a font size (keycap plus padding).
    static func pillHeight(fontSize: CGFloat) -> CGFloat {
        (fontSize * 1.85 + fontSize * 0.45 * 2).rounded(.up)
    }

    private static func factor(_ size: StudioEdit.OverlaySize) -> CGFloat {
        switch size {
        case .small: 0.8
        case .medium: 1
        case .large: 1.3
        }
    }
}

/// Where an overlay goes in the recording area (Core Image coordinates, bottom-left origin).
nonisolated enum StudioOverlayPlacement {
    /// Distance from the recording's edge.
    static func margin(_ content: CGRect) -> CGFloat {
        max(6, (min(content.width, content.height) * 0.035).rounded())
    }

    /// Centred horizontally, `offset` + `margin` from the chosen edge. When that covers
    /// `avoid` (the camera bubble), the overlay slides sideways if there is room, else it
    /// moves past the bubble vertically.
    static func rect(size: CGSize, content: CGRect, position: StudioEdit.OverlayPosition, offset: CGFloat, margin: CGFloat, avoid: CGRect?) -> CGRect {
        let y = position == .bottom ? content.minY + margin + offset : content.maxY - margin - offset - size.height
        var rect = CGRect(x: (content.midX - size.width / 2).rounded(), y: y.rounded(), width: size.width, height: size.height)
        guard let avoid, rect.insetBy(dx: -margin / 2, dy: -margin / 2).intersects(avoid) else { return rect }

        let right = avoid.maxX + margin, left = avoid.minX - margin - size.width
        let candidates = [right, left].filter { $0 >= content.minX + margin && $0 + size.width <= content.maxX - margin }
        if let x = candidates.min(by: { abs($0 + size.width / 2 - content.midX) < abs($1 + size.width / 2 - content.midX) }) {
            rect.origin.x = x.rounded()
            return rect
        }
        rect.origin.y = (position == .bottom ? max(rect.minY, avoid.maxY + margin) : min(rect.minY, avoid.minY - margin - size.height)).rounded()
        return rect
    }
}

/// Rendered overlay images, cached across frames and plans: a caption or a shortcut is
/// drawn once, then only composited.
nonisolated final class StudioTextImages: Sendable {
    private let cache = Mutex<[String: CIImage]>([:])
    private static let limit = 160

    func image(_ key: String, make: () -> CIImage?) -> CIImage? {
        if let cached = cache.withLock({ $0[key] }) { return cached }
        guard let image = make() else { return nil }
        cache.withLock { cache in
            if cache.count >= Self.limit { cache.removeAll(keepingCapacity: true) }
            cache[key] = image
        }
        return image
    }
}

/// Draws the overlays with Core Graphics and Core Text (the look of the approved mockup).
nonisolated enum StudioOverlayRenderer {
    /// The keystroke pill; no caps = the "typing…" badge.
    static func keystrokePill(caps: [String], fontSize f: CGFloat) -> CIImage? {
        let capHeight = (f * 1.85).rounded(.up)
        let padding = (f * 0.45).rounded(.up)
        let gap = (f * 0.3).rounded()
        let font = systemFont(size: f, weight: 0.3)
        let typing = caps.isEmpty
        let labels = typing ? [String(localized: "typing…", comment: "Badge shown in a studio video while the person types")] : caps
        let lines = labels.map { line($0, font: typing ? systemFont(size: f * 0.9, weight: 0.23) : font, alpha: typing ? 0.75 : 1) }
        let widths = lines.map { item -> CGFloat in
            typing ? item.width.rounded(.up) : max((f * 1.7).rounded(.up), (item.width + f * 0.9).rounded(.up))
        }
        let width = padding * 2 + widths.reduce(0, +) + gap * CGFloat(max(widths.count - 1, 0)) + (typing ? f * 0.5 : 0)
        let height = capHeight + padding * 2
        return draw(width: width, height: height) { context in
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            let border = max(1, (f * 0.06).rounded())
            let pill = CGPath(roundedRect: bounds.insetBy(dx: border / 2, dy: border / 2), cornerWidth: f * 0.7, cornerHeight: f * 0.7, transform: nil)
            context.addPath(pill)
            context.setFillColor(CGColor(srgbRed: 0.078, green: 0.078, blue: 0.086, alpha: 0.82))
            context.fillPath()
            context.addPath(pill)
            context.setStrokeColor(CGColor(gray: 1, alpha: 0.16))
            context.setLineWidth(border)
            context.strokePath()

            var x = padding + (typing ? f * 0.25 : 0)
            for (item, capWidth) in zip(lines, widths) {
                let cap = CGRect(x: x, y: padding, width: capWidth, height: capHeight)
                let lip = typing ? 0 : max(1, (f * 0.14).rounded())
                if !typing {
                    let shape = CGPath(roundedRect: cap, cornerWidth: f * 0.38, cornerHeight: f * 0.38, transform: nil)
                    context.saveGState()
                    context.addPath(shape)
                    context.clip()
                    context.setFillColor(CGColor(gray: 1, alpha: 0.1))
                    context.fill(cap)
                    // The keycap's lower edge, like the mockup's bottom border.
                    context.setFillColor(CGColor(gray: 1, alpha: 0.09))
                    context.fill(CGRect(x: cap.minX, y: cap.minY, width: cap.width, height: lip))
                    context.restoreGState()
                }
                let baseline = cap.minY + lip + (cap.height - lip - (item.ascent + item.descent)) / 2 + item.descent
                context.textPosition = CGPoint(x: cap.midX - item.width / 2, y: baseline)
                CTLineDraw(item.line, context)
                x += capWidth + gap
            }
        }
    }

    /// The caption box, lines centred; the font shrinks if a line is wider than `maxWidth`.
    static func captionBox(lines texts: [String], fontSize: CGFloat, maxWidth: CGFloat) -> CIImage? {
        guard !texts.isEmpty else { return nil }
        var f = fontSize
        var lines = texts.map { line($0, font: systemFont(size: f, weight: 0.23), alpha: 1) }
        let padding = (fontSize * 0.75).rounded()
        let widest = lines.map(\.width).max() ?? 0
        if widest > maxWidth - padding * 2, widest > 0 {
            f = max(8, (f * (maxWidth - padding * 2) / widest).rounded(.down))
            lines = texts.map { line($0, font: systemFont(size: f, weight: 0.23), alpha: 1) }
        }
        let lineHeight = (f * 1.28).rounded()
        let vertical = (fontSize * 0.38).rounded()
        let width = ((lines.map(\.width).max() ?? 0) + padding * 2).rounded(.up)
        let height = lineHeight * CGFloat(lines.count) + vertical * 2
        return draw(width: width, height: height) { context in
            let radius = fontSize * 0.36
            context.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: width, height: height), cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.setFillColor(CGColor(gray: 0, alpha: 0.72))
            context.fillPath()
            for (index, item) in lines.enumerated() {
                // First line at the top (Core Graphics has its origin at the bottom).
                let top = height - vertical - lineHeight * CGFloat(index)
                let baseline = top - (lineHeight - (item.ascent + item.descent)) / 2 - item.ascent
                context.textPosition = CGPoint(x: (width - item.width) / 2, y: baseline)
                CTLineDraw(item.line, context)
            }
        }
    }

    private struct TextLine {
        let line: CTLine
        let width: CGFloat
        let ascent: CGFloat
        let descent: CGFloat
    }

    private static func line(_ text: String, font: CTFont, alpha: CGFloat) -> TextLine {
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: alpha),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        return TextLine(line: line, width: width, ascent: ascent, descent: descent)
    }

    /// The system font at a weight (Core Text scale: 0 regular, 0.23 medium, 0.3 semibold).
    private static func systemFont(size: CGFloat, weight: CGFloat) -> CTFont {
        let base = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let traits = [kCTFontWeightTrait: weight] as CFDictionary
        let descriptor = CTFontDescriptorCreateCopyWithAttributes(CTFontCopyFontDescriptor(base), [kCTFontTraitsAttribute: traits] as CFDictionary)
        return CTFontCreateWithFontDescriptor(descriptor, size, nil)
    }

    private static func draw(width: CGFloat, height: CGFloat, _ body: (CGContext) -> Void) -> CIImage? {
        let w = Int(width.rounded(.up)), h = Int(height.rounded(.up))
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.setShouldSmoothFonts(false)
        body(context)
        return context.makeImage().map { CIImage(cgImage: $0) }
    }
}
