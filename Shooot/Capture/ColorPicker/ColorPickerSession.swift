import AppKit
import QuartzCore

/// Colour chosen in a picking session, with the format active when it was picked.
struct PickedColor {
    let color: SRGBColor
    let format: ColorFormat

    var text: String { color.formatted(format) }
}

/// Colour picking session: one frozen window per screen, the loupe follows the cursor.
///
/// - click or Return: copies the targeted pixel
/// - arrows: move by one physical pixel (⇧: by 10)
/// - Tab / ⇧Tab: next / previous format
/// - Escape: cancels
final class ColorPickerSession {
    private let snapshot: CaptureSnapshot
    private var format: ColorFormat
    private let completion: @MainActor (PickedColor?) -> Void
    private var windows: [ColorPickerWindow] = []
    private var isFinished = false

    init(snapshot: CaptureSnapshot, format: ColorFormat, completion: @escaping @MainActor (PickedColor?) -> Void) {
        self.snapshot = snapshot
        self.format = format
        self.completion = completion
    }

    func begin() {
        let mouse = NSEvent.mouseLocation
        for display in snapshot.displays {
            let window = ColorPickerWindow(display: display, format: format)
            let view = window.pickerView
            view.onPick = { [weak self] color in self?.finish(color) }
            view.onCancel = { [weak self] in self?.finish(nil) }
            // The format chosen on one screen applies to all.
            view.onFormatChange = { [weak self] format in
                self?.format = format
                self?.windows.forEach { $0.pickerView.format = format }
            }
            windows.append(window)
        }
        for window in windows {
            window.orderFrontRegardless()
            let isUnderMouse = NSMouseInRect(mouse, window.frame, false)
            window.pickerView.setInitialMouse(isUnderMouse ? window.convertPoint(fromScreen: mouse) : nil)
            if isUnderMouse { window.makeKey() }
        }
        if !windows.contains(where: \.isKeyWindow) { windows.first?.makeKey() }
        NSCursor.crosshair.set()
    }

    private func finish(_ color: SRGBColor?) {
        guard !isFinished else { return }
        isFinished = true
        let windows = self.windows
        let picked = color.map { PickedColor(color: $0, format: format) }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for window in windows { window.animator().alphaValue = 0 }
        } completionHandler: { [completion] in
            MainActor.assumeIsolated {
                for window in windows { window.orderOut(nil) }
                NSCursor.arrow.set()
                completion(picked)
            }
        }
    }
}

/// Borderless window that covers a screen with its frozen image.
final class ColorPickerWindow: NSPanel {
    let pickerView: ColorPickerView

    init(display: DisplaySnapshot, format: ColorFormat) {
        let frame = display.screen.frame
        pickerView = ColorPickerView(snapshot: display, format: format, frame: CGRect(origin: .zero, size: frame.size))
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .screenSaver
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = pickerView
        setFrame(frame, display: false)
    }

    override var canBecomeKey: Bool { true }
}

/// Frozen screen, loupe with the live colour readout, key hints at the bottom.
final class ColorPickerView: NSView {
    var onPick: ((SRGBColor) -> Void)?
    var onCancel: (() -> Void)?
    var onFormatChange: ((ColorFormat) -> Void)?

    var format: ColorFormat { didSet { refresh() } }

    private let snapshot: DisplaySnapshot
    private let loupe: LoupeLayer
    private let hintPill = PillLayer()

    /// Targeted pixel in the snapshot (origin at the top-left); nil when the cursor is on another screen.
    private var target: (x: Int, y: Int)?
    private var sampled: SRGBColor?
    /// Where the cursor was moved by an arrow key: the mouse event that may follow
    /// (rounded by the system) must not undo the one-pixel step.
    private var warpedTo: CGPoint?

    init(snapshot: DisplaySnapshot, format: ColorFormat, frame: CGRect) {
        self.snapshot = snapshot
        self.format = format
        // Larger pixels than the selection loupe: picking is all about the centre pixel.
        self.loupe = LoupeLayer(contentsScale: snapshot.screen.backingScaleFactor, pixelSize: 11)
        super.init(frame: frame)
        setupLayers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setInitialMouse(_ point: CGPoint?) {
        target = point.map(pixel(at:))
        refresh()
    }

    private func setupLayers() {
        wantsLayer = true
        guard let root = layer else { return }
        let scale = snapshot.screen.backingScaleFactor
        root.contents = snapshot.image
        root.contentsGravity = .resize
        root.contentsScale = scale
        for sublayer in [hintPill, loupe] {
            sublayer.contentsScale = scale
            root.addSublayer(sublayer)
        }
    }

    // MARK: - Geometry

    private func pixel(at point: CGPoint) -> (x: Int, y: Int) {
        let scale = snapshot.scale
        let x = Int((point.x * scale).rounded(.down))
        let y = Int(((bounds.height - point.y) * scale).rounded(.down))
        return (min(max(x, 0), snapshot.image.width - 1), min(max(y, 0), snapshot.image.height - 1))
    }

    /// Centre of a pixel, in view points.
    private func point(of pixel: (x: Int, y: Int)) -> CGPoint {
        let scale = snapshot.scale
        return CGPoint(x: (CGFloat(pixel.x) + 0.5) / scale, y: bounds.height - (CGFloat(pixel.y) + 0.5) / scale)
    }

    // MARK: - Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect, .cursorUpdate],
            owner: self
        ))
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }

    override func mouseEntered(with event: NSEvent) {
        window?.makeKey()
        NSCursor.crosshair.set()
    }

    override func mouseMoved(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        if let warpedTo, abs(location.x - warpedTo.x) < 1, abs(location.y - warpedTo.y) < 1 { return }
        warpedTo = nil
        target = pixel(at: location)
        refresh()
    }

    override func mouseExited(with event: NSEvent) {
        target = nil
        refresh()
    }

    override func mouseDown(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        if warpedTo == nil { target = pixel(at: location) }
        refresh()
        if let sampled { onPick?(sampled) }
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        let shift = event.modifierFlags.contains(.shift)
        switch Int(event.keyCode) {
        case 53: // escape
            onCancel?()
        case 36, 76: // return
            if let sampled { onPick?(sampled) }
        case 48: // tab: cycles formats (⇧: backwards)
            let next = shift ? format.previous : format.next
            format = next
            onFormatChange?(next)
        case 123, 124, 125, 126: // arrows
            nudge(keyCode: event.keyCode, step: shift ? 10 : 1)
        default:
            super.keyDown(with: event)
        }
    }

    /// Moves the target by `step` physical pixels, and the cursor with it.
    private func nudge(keyCode: UInt16, step: Int) {
        guard let current = target else { return }
        let (dx, dy): (Int, Int) = switch keyCode {
        case 123: (-step, 0)
        case 124: (step, 0)
        case 125: (0, step) // down: pixel rows grow downwards
        default: (0, -step)
        }
        let next = (
            x: min(max(current.x + dx, 0), snapshot.image.width - 1),
            y: min(max(current.y + dy, 0), snapshot.image.height - 1)
        )
        target = next
        warpCursor(to: point(of: next))
        refresh()
    }

    private func warpCursor(to point: CGPoint) {
        guard let window else { return }
        let global = window.convertPoint(toScreen: convert(point, to: nil))
        // Quartz coordinates: origin at the top-left of the primary screen.
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        CGWarpMouseCursorPosition(CGPoint(x: global.x, y: primaryHeight - global.y))
        // Without this, the mouse stays frozen for a quarter of a second after the warp.
        CGAssociateMouseAndMouseCursorPosition(1)
        warpedTo = point
    }

    // MARK: - Rendering

    private func refresh() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        guard let target else {
            sampled = nil
            loupe.isHidden = true
            hintPill.isHidden = true
            return
        }
        sampled = ColorSampler.sample(snapshot.image, x: target.x, y: target.y)

        let center = point(of: target)
        loupe.isHidden = false
        loupe.update(
            image: snapshot.image,
            pixelX: target.x,
            pixelY: target.y,
            pointLabel: (Int(center.x), Int(bounds.height - center.y))
        )
        if let sampled {
            loupe.setReadout(value: sampled.formatted(format), tag: format.label, swatch: sampled.cgColor)
        }

        // Bottom-right of the cursor, flipped near the edges.
        let size = loupe.bounds.size
        let offset: CGFloat = 22
        var origin = CGPoint(x: center.x + offset, y: center.y - offset - size.height)
        if origin.x + size.width > bounds.maxX - 8 { origin.x = center.x - offset - size.width }
        if origin.y < 8 { origin.y = center.y + offset }
        loupe.frame.origin = origin

        layoutHint()
    }

    /// Help at the bottom of the hovered screen.
    private func layoutHint() {
        let key: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white]
        let label: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.white.withAlphaComponent(0.55)]
        let text = NSMutableAttributedString()
        text.append(NSAttributedString(string: String(localized: "Pick a colour") + "      ", attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: Theme.signalNS,
        ]))
        let hints = [
            ("⇥", String(localized: "Format")),
            ("←↑↓→", String(localized: "Nudge")),
            ("↩", String(localized: "Copy")),
            (String(localized: "Esc"), String(localized: "Cancel")),
        ]
        for (index, (keys, action)) in hints.enumerated() {
            if index > 0 { text.append(NSAttributedString(string: "      ", attributes: label)) }
            text.append(NSAttributedString(string: keys + "  ", attributes: key))
            text.append(NSAttributedString(string: action, attributes: label))
        }
        hintPill.isHidden = false
        hintPill.update(text, height: 30, padding: 14)
        let size = hintPill.bounds.size
        hintPill.frame.origin = CGPoint(x: (bounds.midX - size.width / 2).rounded(), y: 28)
    }
}
