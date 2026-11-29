import AppKit
import QuartzCore

/// Visible click highlight for recordings: a signal-yellow ring grows and fades at each
/// click, in a transparent, click-through panel over the recorded display. This panel is
/// the one Shooot window kept in the video (see `RecordingOptions.clickOverlayWindowID`).
///
/// Mouse-down events come from NSEvent monitors: unlike key events, global mouse
/// monitors need no Accessibility permission.
final class ClickHighlighter {
    private let panel: NSPanel
    private let screen: NSScreen
    private var monitors: [Any] = []

    /// Window number to keep in the capture filter.
    var windowID: CGWindowID { CGWindowID(panel.windowNumber) }

    init(screen: NSScreen) {
        self.screen = screen
        panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.setFrame(screen.frame, display: false)
        let view = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        panel.contentView = view
    }

    isolated deinit {
        stop()
    }

    /// Shows the (empty) overlay: it must be on screen before the capture filter is built.
    func show() {
        panel.orderFrontRegardless()
    }

    /// Starts drawing rings at each click.
    func start() {
        guard monitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            let secondary = event.type != .leftMouseDown
            MainActor.assumeIsolated { self?.ring(at: NSEvent.mouseLocation, secondary: secondary) }
        }) { monitors.append(global) }
        // Clicks on Shooot's own windows (thumbnails, menu bar item) don't reach the global monitor.
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.ring(at: NSEvent.mouseLocation, secondary: event.type != .leftMouseDown)
            return event
        }) { monitors.append(local) }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        panel.orderOut(nil)
    }

    /// Left click: yellow ring with a thin dark outline (visible on light and dark content).
    /// Right or other click: a white ring, smaller, to tell them apart.
    private func ring(at global: CGPoint, secondary: Bool) {
        guard NSMouseInRect(global, screen.frame, false), let root = panel.contentView?.layer else { return }
        let point = CGPoint(x: global.x - screen.frame.minX, y: global.y - screen.frame.minY)
        let radius = RecordingMath.clickRingRadius * (secondary ? 0.8 : 1)
        let color = secondary ? NSColor.white : Theme.signalNS

        let container = CALayer()
        container.frame = CGRect(x: point.x - radius - 4, y: point.y - radius - 4, width: 2 * radius + 8, height: 2 * radius + 8)
        let circle = CGPath(ellipseIn: container.bounds.insetBy(dx: 4, dy: 4), transform: nil)
        for (stroke, width) in [(NSColor.black.withAlphaComponent(0.45), CGFloat(5)), (color, CGFloat(2.5))] {
            let layer = CAShapeLayer()
            layer.frame = container.bounds
            layer.path = circle
            layer.fillColor = nil
            layer.strokeColor = stroke.cgColor
            layer.lineWidth = width
            layer.contentsScale = screen.backingScaleFactor
            container.addSublayer(layer)
        }
        root.addSublayer(container)

        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = RecordingMath.clickRingStartScale
        scale.toValue = 1
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 1, 0]
        fade.keyTimes = [0, 0.4, 1]
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = RecordingMath.clickRingDuration
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        CATransaction.begin()
        CATransaction.setCompletionBlock { container.removeFromSuperlayer() }
        container.opacity = 0
        container.add(group, forKey: "ring")
        CATransaction.commit()
    }
}
