import AppKit

/// Draws the image and its annotations into a context in points, origin at top left.
/// The same code serves the screen and the export: the exported render matches the preview.
enum AnnotationRenderer {
    /// `drawsImage: false`: the image was already drawn (cut-out subject with its shadow).
    static func draw(_ document: AnnotationDocument, in context: CGContext, includeDraft: Bool, hiding hiddenID: UUID? = nil, drawsImage: Bool = true) {
        if drawsImage { drawImage(document.image, in: document.bounds, context: context) }

        var all = document.annotations
        if includeDraft, let draft = document.draft { all.append(draft) }
        all.removeAll { $0.id == hiddenID }

        // 1. Redacted areas (pixelation, blur, solid fill).
        for annotation in all {
            guard case let .redaction(rect, mode) = annotation.kind else { continue }
            let r = rect.standardized
            context.saveGState()
            switch mode {
            case .pixelate, .blur:
                if let source = document.redactionSource(mode) {
                    context.clip(to: r)
                    drawImage(source, in: document.bounds, context: context)
                }
            case .solid:
                let radius = min(2, r.width / 2, r.height / 2)
                context.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil))
                context.setFillColor(NSColor(srgbRed: 0.08, green: 0.08, blue: 0.08, alpha: 1).cgColor)
                context.fillPath()
            }
            context.restoreGState()
        }

        // 2. Spotlight: everything darkens except the highlighted areas.
        let spots = all.compactMap { annotation -> CGRect? in
            if case let .spotlight(rect) = annotation.kind { return rect.standardized }
            return nil
        }
        if !spots.isEmpty {
            let path = CGMutablePath()
            path.addRect(document.bounds)
            for spot in spots {
                let radius = min(8, spot.width / 2, spot.height / 2)
                path.addRoundedRect(in: spot, cornerWidth: radius, cornerHeight: radius)
            }
            context.saveGState()
            context.addPath(path)
            context.setFillColor(NSColor.black.withAlphaComponent(0.55).cgColor)
            context.fillPath(using: .evenOdd)
            context.restoreGState()
        }

        // 3. Shapes, strokes, text, counters.
        for annotation in all {
            drawShape(annotation, in: context)
        }
    }

    static func drawImage(_ image: CGImage, in rect: CGRect, context: CGContext) {
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }

    // MARK: - Shapes

    private static func drawShape(_ annotation: Annotation, in context: CGContext) {
        let color = annotation.style.resolvedColor.cgColor
        let w = annotation.style.width.value

        context.saveGState()
        defer { context.restoreGState() }
        // Subtle shadow to stay readable on any capture.
        context.setShadow(offset: CGSize(width: 0, height: -1), blur: 3, color: NSColor.black.withAlphaComponent(0.3).cgColor)
        context.setStrokeColor(color)
        context.setFillColor(color)
        context.setLineWidth(w)
        context.setLineCap(.round)
        context.setLineJoin(.round)

        switch annotation.kind {
        case let .arrow(from, to):
            if let path = arrowPath(from: from, to: to, width: w) {
                context.addPath(path)
                context.fillPath()
            }

        case let .rectangle(rect):
            let r = rect.standardized
            let radius = min(3, r.width / 2, r.height / 2)
            context.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.strokePath()

        case let .ellipse(rect):
            context.strokeEllipse(in: rect.standardized)

        case let .line(from, to):
            context.move(to: from)
            context.addLine(to: to)
            context.strokePath()

        case let .text(origin, string):
            drawText(string, at: origin, style: annotation.style, context: context)

        case let .highlighter(points):
            context.setShadow(offset: .zero, blur: 0, color: nil)
            context.setBlendMode(.multiply)
            context.setStrokeColor(annotation.style.resolvedColor.withAlphaComponent(0.4).cgColor)
            context.setLineWidth(w * 5)
            context.setLineCap(.square)
            context.addPath(smoothPath(points))
            context.strokePath()

        case let .pen(points):
            context.addPath(smoothPath(points))
            context.strokePath()

        case let .counter(center, number):
            let d = counterDiameter(annotation.style)
            context.fillEllipse(in: CGRect(x: center.x - d / 2, y: center.y - d / 2, width: d, height: d))
            context.setShadow(offset: .zero, blur: 0, color: nil)
            let font = NSFont.systemFont(ofSize: d * 0.52, weight: .bold)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: annotation.style.contrastingColor,
            ]
            let text = (annotation.style.counterLetters == true ? Self.letters(number) : "\(number)") as NSString
            let size = text.size(withAttributes: attributes)
            withAppKitContext(context) {
                text.draw(at: CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2), withAttributes: attributes)
            }

        case .redaction, .spotlight:
            break
        }
    }

    /// Calligraphic arrow: tapered shaft that thickens toward the tip.
    static func arrowPath(from p0: CGPoint, to p1: CGPoint, width w: CGFloat) -> CGPath? {
        let dx = p1.x - p0.x, dy = p1.y - p0.y
        let length = hypot(dx, dy)
        guard length > 1 else { return nil }

        let ux = dx / length, uy = dy / length
        let nx = -uy, ny = ux
        let headLength = min(length * 0.6, max(14, w * 4.5))
        let headHalf = headLength * 0.55
        let tailHalf = w * 0.3
        let baseHalf = w * 0.8
        let base = CGPoint(x: p1.x - ux * headLength, y: p1.y - uy * headLength)

        func offset(_ p: CGPoint, _ d: CGFloat) -> CGPoint { CGPoint(x: p.x + nx * d, y: p.y + ny * d) }

        let path = CGMutablePath()
        path.move(to: offset(p0, tailHalf))
        path.addLine(to: offset(base, baseHalf))
        path.addLine(to: offset(base, headHalf))
        path.addLine(to: p1)
        path.addLine(to: offset(base, -headHalf))
        path.addLine(to: offset(base, -baseHalf))
        path.addLine(to: offset(p0, -tailHalf))
        path.closeSubpath()
        path.addEllipse(in: CGRect(x: p0.x - tailHalf, y: p0.y - tailHalf, width: tailHalf * 2, height: tailHalf * 2))
        return path
    }

    /// Smoothed curve passing through the segment midpoints.
    static func smoothPath(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        guard points.count > 2 else {
            points.dropFirst().forEach { path.addLine(to: $0) }
            if points.count == 1 { path.addLine(to: first) }
            return path
        }
        for i in 1..<(points.count - 1) {
            let mid = CGPoint(x: (points[i].x + points[i + 1].x) / 2, y: (points[i].y + points[i + 1].y) / 2)
            path.addQuadCurve(to: mid, control: points[i])
        }
        path.addLine(to: points[points.count - 1])
        return path
    }

    // MARK: - Text

    /// A, B… Z, AA, AB… for letter counters.
    static func letters(_ number: Int) -> String {
        var n = max(1, number), result = ""
        while n > 0 {
            n -= 1
            result = String(UnicodeScalar(65 + n % 26)!) + result
            n /= 26
        }
        return result
    }

    static func fontSize(_ style: AnnotationStyle) -> CGFloat { style.textSize ?? style.width.textSize }

    static func textFont(_ style: AnnotationStyle, scale: CGFloat = 1) -> NSFont {
        NSFont.systemFont(ofSize: fontSize(style) * scale, weight: .bold)
    }

    /// Padding of the pill around the text.
    static func pillInsets(_ style: AnnotationStyle) -> CGSize {
        style.textPill == true ? CGSize(width: fontSize(style) * 0.45, height: fontSize(style) * 0.18) : .zero
    }

    static func textAttributes(_ style: AnnotationStyle) -> [NSAttributedString.Key: Any] {
        [.font: textFont(style), .foregroundColor: style.textPill == true ? style.contrastingColor : style.resolvedColor]
    }

    static func textSize(_ string: String, style: AnnotationStyle) -> CGSize {
        let measured = (string.isEmpty ? " " : string) as NSString
        let size = measured.size(withAttributes: textAttributes(style))
        let insets = pillInsets(style)
        return CGSize(width: max(size.width, 8) + insets.width * 2, height: size.height + insets.height * 2)
    }

    static func drawText(_ string: String, at origin: CGPoint, style: AnnotationStyle, context: CGContext) {
        guard !string.isEmpty else { return }
        let insets = pillInsets(style)
        if style.textPill == true {
            let size = textSize(string, style: style)
            let rect = CGRect(origin: origin, size: size)
            let radius = min(size.height / 2, fontSize(style) * 0.45)
            context.setFillColor(style.resolvedColor.cgColor)
            context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.fillPath()
            context.setShadow(offset: .zero, blur: 0, color: nil)
        }
        withAppKitContext(context) {
            (string as NSString).draw(at: CGPoint(x: origin.x + insets.width, y: origin.y + insets.height), withAttributes: textAttributes(style))
        }
    }

    static func counterDiameter(_ style: AnnotationStyle) -> CGFloat {
        14 + style.width.value * 4
    }

    /// AppKit text needs a current NSGraphicsContext (flipped coordinates).
    private static func withAppKitContext(_ context: CGContext, _ body: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        body()
        NSGraphicsContext.restoreGraphicsState()
    }
}
