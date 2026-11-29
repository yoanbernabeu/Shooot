import AppKit
import QuartzCore

/// Menu bar item shown while recording: a rec dot and the elapsed time. One click stops.
/// Shooot's own windows are excluded from the recording, so it never shows in the video.
final class RecordingStatusItem {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let action: () -> Void
    private var lastTitle = ""

    init(action: @escaping () -> Void) {
        self.action = action
        guard let button = item.button else { return }
        button.target = self
        button.action = #selector(clicked)
        button.imagePosition = .imageLeading
        button.image = Self.dot(active: true)
        button.toolTip = String(localized: "Stop Recording")
        button.setAccessibilityLabel(String(localized: "Stop Recording"))
        update(elapsed: 0)
    }

    isolated deinit {
        NSStatusBar.system.removeStatusItem(item)
    }

    /// Recording: "● 0:12".
    func update(elapsed: Double) {
        setTitle(RecordingMath.formatElapsed(elapsed), active: true)
    }

    /// After the stop: saving, then encoding the GIF (0…1).
    func showProcessing(progress: Double?) {
        let title = progress.map { String(localized: "GIF \($0.formatted(.percent.precision(.fractionLength(0))))") }
            ?? String(localized: "Saving…")
        setTitle(title, active: false)
        item.button?.toolTip = nil
    }

    private func setTitle(_ title: String, active: Bool) {
        guard title != lastTitle, let button = item.button else { return }
        lastTitle = title
        button.image = Self.dot(active: active)
        // Monospaced digits: the item doesn't jitter as the seconds change.
        button.attributedTitle = NSAttributedString(string: " " + title, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium),
        ])
    }

    @objc private func clicked() { action() }

    /// Restrained red while recording (the universal convention), grey while processing.
    private static func dot(active: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { rect in
            (active ? NSColor.systemRed : NSColor.secondaryLabelColor).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}

/// Thin frame around the recorded area: a hairline and the AF brackets, just outside the area.
/// It ignores the mouse and, like every Shooot window, is excluded from the recording.
final class RecordingFramePanel: NSPanel {
    private static let margin: CGFloat = 8

    init(area: CGRect) {
        let frame = area.insetBy(dx: -Self.margin, dy: -Self.margin)
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        setFrame(frame, display: false)

        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        let local = CGRect(origin: CGPoint(x: Self.margin, y: Self.margin), size: area.size)

        let border = CAShapeLayer()
        border.path = CGPath(rect: local.insetBy(dx: -1.5, dy: -1.5), transform: nil)
        border.strokeColor = NSColor.white.withAlphaComponent(0.55).cgColor
        border.fillColor = nil
        border.lineWidth = 1
        border.shadowColor = NSColor.black.cgColor
        border.shadowOpacity = 0.5
        border.shadowRadius = 1
        border.shadowOffset = .zero

        let brackets = CAShapeLayer()
        brackets.path = Self.bracketsPath(around: local.insetBy(dx: -5, dy: -5))
        brackets.strokeColor = Theme.signalNS.cgColor
        brackets.fillColor = nil
        brackets.lineWidth = 2
        brackets.lineCap = .square
        brackets.shadowColor = NSColor.black.cgColor
        brackets.shadowOpacity = 0.5
        brackets.shadowRadius = 1.5
        brackets.shadowOffset = .zero

        for layer in [border, brackets] {
            layer.frame = view.bounds
            layer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
            view.layer?.addSublayer(layer)
        }
        contentView = view
    }

    private static func bracketsPath(around r: CGRect) -> CGPath {
        let length = min(16, r.width / 3, r.height / 3)
        let path = CGMutablePath()
        for (point, sx, sy) in [
            (CGPoint(x: r.minX, y: r.minY), CGFloat(1), CGFloat(1)),
            (CGPoint(x: r.maxX, y: r.minY), -1, 1),
            (CGPoint(x: r.minX, y: r.maxY), 1, -1),
            (CGPoint(x: r.maxX, y: r.maxY), -1, -1),
        ] {
            path.move(to: CGPoint(x: point.x + sx * length, y: point.y))
            path.addLine(to: point)
            path.addLine(to: CGPoint(x: point.x, y: point.y + sy * length))
        }
        return path
    }
}
