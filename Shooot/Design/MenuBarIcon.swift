import AppKit

/// Menu bar icon: AF brackets and a center dot, as a "template" image
/// (macOS adapts it to the light or dark menu bar).
enum MenuBarIcon {
    static let image: NSImage = {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setStrokeColor(NSColor.black.cgColor)
            context.setLineWidth(1.6)
            context.setLineCap(.square)
            let frame = rect.insetBy(dx: 2.3, dy: 3.8)
            let l: CGFloat = 4.2
            for (corner, dx, dy) in [
                (CGPoint(x: frame.minX, y: frame.minY), l, l),
                (CGPoint(x: frame.maxX, y: frame.minY), -l, l),
                (CGPoint(x: frame.minX, y: frame.maxY), l, -l),
                (CGPoint(x: frame.maxX, y: frame.maxY), -l, -l),
            ] {
                context.move(to: CGPoint(x: corner.x + dx, y: corner.y))
                context.addLine(to: corner)
                context.addLine(to: CGPoint(x: corner.x, y: corner.y + dy))
            }
            context.strokePath()
            context.setFillColor(NSColor.black.cgColor)
            context.fillEllipse(in: CGRect(x: rect.midX - 1.6, y: rect.midY - 1.6, width: 3.2, height: 3.2))
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Shooot"
        return image
    }()
}
