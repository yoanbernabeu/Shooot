import AppKit
import QuartzCore
import SwiftUI

/// What the user is currently capturing.
enum SelectionPurpose {
    case capture, text, scrolling, recordVideo, recordGIF

    var allowsWindowMode: Bool { self != .scrolling }

    /// Recording: the output format; `nil` for still captures.
    var recordingFormat: RecordingFormat? {
        switch self {
        case .recordVideo: .mp4
        case .recordGIF: .gif
        case .capture, .text, .scrolling: nil
        }
    }

    var title: String? {
        switch self {
        case .capture: nil
        case .text: String(localized: "Capture text")
        case .scrolling: String(localized: "Scrolling capture")
        case .recordVideo: String(localized: "Record video")
        case .recordGIF: String(localized: "Record GIF")
        }
    }
}

/// Selection view, fully in Core Animation to stay smooth even on a 5K display.
///
/// - drag: draws the area (⇧ square, hold space to move it)
/// - pending area: drag inside to move it, drag a corner or an edge to resize it
/// - space: toggles between area and window
/// - escape: cancels
final class SelectionView: NSView {
    enum Mode { case area, window }

    var onArea: ((CGRect) -> Void)?
    var onWindow: ((WindowInfo) -> Void)?
    var onCancel: (() -> Void)?
    var onModeChange: ((Mode) -> Void)?

    private let snapshot: DisplaySnapshot
    private var windows: [WindowInfo]
    var purpose: SelectionPurpose { didSet { refresh() } }
    /// All-in-one bar shown on this screen (nil otherwise).
    private var modeBar: ModeBarModel?
    private var modeBarHost: NSView?
    private(set) var mode: Mode

    private let dimLayer = CAShapeLayer()
    private let crosshairLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()
    private let cornersLayer = CAShapeLayer()
    private let sizePill = PillLayer()
    private let hintPill = PillLayer()
    private let loupe: LoupeLayer

    private var mouse: CGPoint?
    private var dragStart: CGPoint?
    private var dragCurrent: CGPoint = .zero
    private var isMovingSelection = false
    private var lastMovePoint: CGPoint = .zero
    private var isShiftDown = false
    private var hoveredWindow: (info: WindowInfo, rect: CGRect)?
    /// Finished area that is still adjustable ("adjust before capturing" setting).
    private var pendingRect: CGRect?
    private var isMovingPending = false
    /// Handle being dragged on the pending area, with the area and point at grab time.
    private var resizing: (handle: SelectionHandle, rect: CGRect, start: CGPoint)?
    /// Active fixed size (F key), centered under the cursor.
    private var presetIndex: Int?
    /// The pending area comes from a fixed size: measurements in pixels.
    private var pendingFromPreset = false
    /// The captured area comes from a fixed size (pixel-exact file).
    private(set) var capturedFromPreset = false

    private var presetRect: CGRect? {
        guard mode == .area, let index = presetIndex, let mouse else { return nil }
        let sizes = Preferences.shared.areaPresetSizes
        guard sizes.indices.contains(index) else { return nil }
        // Sizes in pixels: a "1280×800" yields exactly 1280×800 px, even on a Retina display.
        let points = CGSize(width: sizes[index].width / snapshot.scale, height: sizes[index].height / snapshot.scale)
        let size = CGSize(width: min(points.width, bounds.width), height: min(points.height, bounds.height))
        let x = min(max(mouse.x - size.width / 2, 0), bounds.maxX - size.width)
        let y = min(max(mouse.y - size.height / 2, 0), bounds.maxY - size.height)
        return CGRect(origin: CGPoint(x: x.rounded(), y: y.rounded()), size: size)
    }

    /// Finishes on an area, or keeps it adjustable depending on the setting.
    private func complete(_ rect: CGRect) {
        if Preferences.shared.confirmSelection {
            pendingRect = rect
            pendingFromPreset = presetIndex != nil
            presetIndex = nil
            dragStart = nil
            refresh()
        } else {
            capturedFromPreset = presetIndex != nil
            onArea?(rect)
        }
    }

    init(snapshot: DisplaySnapshot, windows: [WindowInfo], purpose: SelectionPurpose, mode: Mode, frame: CGRect) {
        self.snapshot = snapshot
        self.windows = windows
        self.purpose = purpose
        self.mode = mode
        self.loupe = LoupeLayer(contentsScale: snapshot.screen.backingScaleFactor)
        super.init(frame: frame)
        setupLayers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setInitialMouse(_ point: CGPoint?) {
        mouse = point
        refresh()
    }

    /// Attaches the all-in-one bar to this screen (keys 1–5) and shows it if `visible`.
    func showModeBar(_ model: ModeBarModel, visible: Bool) {
        modeBar = model
        guard visible else { return }
        let host = ModeBarHostingView(rootView: ModeBar(model: model))
        // Reports its SwiftUI size: `fittingSize` alone is zero before the first layout pass,
        // which left the bar drawn but impossible to click.
        host.sizingOptions = [.intrinsicContentSize]
        addSubview(host)
        modeBarHost = host
        layoutModeBar()
        // The bar grows or shrinks (microphone list, video ⇄ GIF): re-laid out once SwiftUI updated.
        model.onResize = { [weak self] in
            Task { @MainActor in self?.layoutModeBar() }
        }
        refresh()
    }

    private func layoutModeBar() {
        guard let host = modeBarHost else { return }
        host.layoutSubtreeIfNeeded()
        let size = host.intrinsicContentSize
        // At the bottom, above the help: the top of the screen (tabs, toolbars) stays selectable.
        // Anchored by its bottom edge, so the microphone list opens upward.
        host.frame = CGRect(x: (bounds.midX - size.width / 2).rounded(), y: 52, width: size.width, height: size.height)
    }

    func updateWindows(_ windows: [WindowInfo]) {
        self.windows = windows
        refresh()
    }

    func setMode(_ newMode: Mode) {
        // Same mode during a drag: the bar stays hidden.
        guard newMode != mode else {
            if dragStart == nil { modeBarHost?.alphaValue = 1 }
            return
        }
        mode = newMode
        dragStart = nil
        pendingRect = nil
        presetIndex = nil
        modeBarHost?.alphaValue = 1
        refresh()
    }

    // MARK: - Layers

    private func setupLayers() {
        wantsLayer = true
        guard let root = layer else { return }
        let scale = snapshot.screen.backingScaleFactor

        root.contents = snapshot.image
        root.contentsGravity = .resize
        root.contentsScale = scale

        dimLayer.fillRule = .evenOdd
        dimLayer.fillColor = NSColor.black.withAlphaComponent(0.42).cgColor

        crosshairLayer.strokeColor = NSColor.white.withAlphaComponent(0.55).cgColor
        crosshairLayer.lineWidth = 1 / scale
        crosshairLayer.fillColor = nil
        crosshairLayer.shadowColor = NSColor.black.cgColor
        crosshairLayer.shadowOpacity = 0.6
        crosshairLayer.shadowRadius = 0.5
        crosshairLayer.shadowOffset = .zero

        // Frame: subtle white hairline. Signal yellow is reserved for the AF brackets.
        borderLayer.strokeColor = NSColor.white.withAlphaComponent(0.6).cgColor
        borderLayer.fillColor = nil
        borderLayer.lineWidth = 1
        borderLayer.shadowColor = NSColor.black.cgColor
        borderLayer.shadowOpacity = 0.4
        borderLayer.shadowRadius = 1
        borderLayer.shadowOffset = .zero

        cornersLayer.strokeColor = Theme.signalNS.cgColor
        cornersLayer.fillColor = nil
        cornersLayer.lineWidth = 2
        cornersLayer.lineCap = .square
        cornersLayer.lineJoin = .miter
        cornersLayer.shadowColor = NSColor.black.cgColor
        cornersLayer.shadowOpacity = 0.5
        cornersLayer.shadowRadius = 1.5
        cornersLayer.shadowOffset = .zero

        for sublayer in [dimLayer, crosshairLayer, borderLayer, cornersLayer, sizePill, hintPill, loupe] {
            sublayer.contentsScale = scale
            root.addSublayer(sublayer)
        }
        dimLayer.frame = bounds
        crosshairLayer.frame = bounds
        borderLayer.frame = bounds
        cornersLayer.frame = bounds
    }

    // MARK: - Mouse tracking

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect, .cursorUpdate],
            owner: self
        ))
    }

    override func cursorUpdate(with event: NSEvent) { updateCursor() }

    private func updateCursor() {
        if mouse == nil, let window, isOverModeBar(convert(window.mouseLocationOutsideOfEventStream, from: nil)) {
            return NSCursor.arrow.set()
        }
        if mode == .area, let pending = pendingRect, let window {
            if let resizing { return Self.cursor(for: resizing.handle).set() }
            if isMovingPending { return NSCursor.closedHand.set() }
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            if let handle = SelectionHandle.hit(point, in: pending) { return Self.cursor(for: handle).set() }
            if pending.contains(point) { return NSCursor.openHand.set() }
        }
        (mode == .window ? NSCursor.pointingHand : NSCursor.crosshair).set()
    }

    private static func cursor(for handle: SelectionHandle) -> NSCursor {
        let position: NSCursor.FrameResizePosition = switch handle {
        case .topLeft: .topLeft
        case .top: .top
        case .topRight: .topRight
        case .right: .right
        case .bottomRight: .bottomRight
        case .bottom: .bottom
        case .bottomLeft: .bottomLeft
        case .left: .left
        }
        return NSCursor.frameResize(position: position, directions: .all)
    }

    override func mouseEntered(with event: NSEvent) {
        window?.makeKey()
        updateCursor()
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        // Over the bar: no loupe or guides on top of its buttons, and the usual arrow.
        if dragStart == nil, isOverModeBar(point) {
            if mouse != nil { mouse = nil; refresh() }
            NSCursor.arrow.set()
            return
        }
        mouse = point
        updateCursor()
        refresh()
    }

    private func isOverModeBar(_ point: CGPoint) -> Bool {
        guard let host = modeBarHost, !host.isHidden, host.alphaValue > 0 else { return false }
        return host.frame.insetBy(dx: 24, dy: 24).contains(point)
    }

    override func mouseExited(with event: NSEvent) {
        guard dragStart == nil else { return }
        mouse = nil
        refresh()
    }

    override func mouseDown(with event: NSEvent) {
        let point = clamp(convert(event.locationInWindow, from: nil))
        if mode == .window {
            if let hovered = hoveredWindow { onWindow?(hovered.info) }
            return
        }
        if let rect = presetRect { return complete(rect) }
        // Pending area: a corner or an edge resizes it, clicking inside moves it,
        // clicking elsewhere starts a new one.
        if let pending = pendingRect {
            if let handle = SelectionHandle.hit(point, in: pending) {
                resizing = (handle, pending, point)
                updateCursor()
                return
            }
            if pending.contains(point) {
                isMovingPending = true
                lastMovePoint = point
                updateCursor()
                return
            }
        }
        pendingRect = nil
        dragStart = point
        dragCurrent = point
        lastMovePoint = point
        mouse = point
        refresh()
    }

    override func mouseDragged(with event: NSEvent) {
        if let resizing {
            // From the area at grab time: no drift once an edge hits the screen or the minimum size.
            let point = clamp(convert(event.locationInWindow, from: nil))
            let rect = resizing.handle.resize(resizing.rect, dx: point.x - resizing.start.x, dy: point.y - resizing.start.y, within: bounds)
            pendingRect = alignedToPixels(rect)
            mouse = point
            refresh()
            return
        }
        if isMovingPending, let pending = pendingRect {
            let point = convert(event.locationInWindow, from: nil)
            moveRect(pending, dx: point.x - lastMovePoint.x, dy: point.y - lastMovePoint.y)
            lastMovePoint = point
            return
        }
        guard mode == .area, var start = dragStart else { return }
        if modeBarHost?.alphaValue == 1 { modeBarHost?.animator().alphaValue = 0 }
        let point = clamp(convert(event.locationInWindow, from: nil))

        if isMovingSelection {
            // Space held: translate the whole area, clamped to the screen.
            var dx = point.x - lastMovePoint.x
            var dy = point.y - lastMovePoint.y
            let rect = selectionRect ?? .zero
            dx = min(max(dx, -rect.minX), bounds.maxX - rect.maxX)
            dy = min(max(dy, -rect.minY), bounds.maxY - rect.maxY)
            start.x += dx; start.y += dy
            dragStart = start
            dragCurrent.x += dx; dragCurrent.y += dy
        } else {
            dragCurrent = point
        }
        lastMovePoint = point
        mouse = dragCurrent
        refresh()
    }

    override func mouseUp(with event: NSEvent) {
        if resizing != nil || isMovingPending {
            resizing = nil
            isMovingPending = false
            updateCursor()
            return
        }
        guard mode == .area else { return }
        guard let rect = selectionRect, rect.width >= 4, rect.height >= 4 else {
            modeBarHost?.animator().alphaValue = 1
            modeBarHost?.isHidden = false
            dragStart = nil
            refresh()
            return
        }
        complete(rect)
    }

    /// Moves the pending area, clamped to the screen.
    private func moveRect(_ rect: CGRect, dx: CGFloat, dy: CGFloat) {
        let x = min(max(rect.minX + dx, 0), bounds.maxX - rect.width)
        let y = min(max(rect.minY + dy, 0), bounds.maxY - rect.height)
        pendingRect = CGRect(x: x, y: y, width: rect.width, height: rect.height)
        refresh()
    }

    /// Arrows: move the area (⇧: by 10); with ⌥: resize it.
    private func nudge(_ event: NSEvent) -> Bool {
        let deltas: [UInt16: CGPoint] = [123: CGPoint(x: -1, y: 0), 124: CGPoint(x: 1, y: 0), 125: CGPoint(x: 0, y: -1), 126: CGPoint(x: 0, y: 1)]
        guard let delta = deltas[event.keyCode] else { return false }
        // Area from a fixed size: step pixel by pixel.
        let unit: CGFloat = pendingRect != nil && pendingFromPreset ? 1 / snapshot.scale : 1
        let step: CGFloat = (event.modifierFlags.contains(.shift) ? 10 : 1) * unit
        let resize = event.modifierFlags.contains(.option)
        if let pending = pendingRect {
            if resize {
                let width = max(8, pending.width + delta.x * step), height = max(8, pending.height - delta.y * step)
                pendingRect = CGRect(x: pending.minX, y: pending.maxY - height, width: min(width, bounds.maxX - pending.minX), height: min(height, pending.maxY))
                refresh()
            } else {
                moveRect(pending, dx: delta.x * step, dy: delta.y * step)
            }
            return true
        }
        if dragStart != nil {
            // During a drag: the arrow fine-tunes the dragged corner.
            dragCurrent = clamp(CGPoint(x: dragCurrent.x + delta.x * step, y: dragCurrent.y + delta.y * step))
            refresh()
            return true
        }
        return false
    }

    override func keyDown(with event: NSEvent) {
        // All-in-one bar: physical keys 1 to 5 (top row or numeric keypad,
        // whatever the layout: on AZERTY, no Shift needed).
        let digitKeys: [UInt16: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 83: 1, 84: 2, 85: 3, 86: 4, 87: 5]
        if let modeBar, let digit = digitKeys[event.keyCode], let mode = AllInOneMode(rawValue: digit), modeBar.modes.contains(mode) {
            modeBar.select(mode)
            return
        }
        // Recording: Tab switches between video and GIF; A, M and C (as typed, whatever the
        // layout) toggle computer audio, the microphone and the camera for videos.
        if let modeBar, modeBar.format != nil, event.keyCode == 48 {
            modeBar.toggleFormat()
            return
        }
        if let modeBar, modeBar.format == .mp4, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "a": return modeBar.toggleSystemAudio()
            case "m": return modeBar.toggleMicrophone()
            case "c": return modeBar.toggleCamera()
            default: break
            }
        }
        // "C": copies the color of the pixel targeted by the loupe, in the colour picker's format.
        if event.charactersIgnoringModifiers?.lowercased() == "c", event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty,
           !loupe.isHidden, let color = loupe.currentColor {
            let text = color.formatted(Preferences.shared.colorFormat)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            HUD.shared.show(symbol: "eyedropper", title: "Colour copied", detail: text, swatch: color.cgColor, duration: 1.4)
            return
        }
        if nudge(event) { return }
        // F: cycles through fixed sizes (then back to free selection).
        if event.keyCode == 3, mode == .area, dragStart == nil {
            let count = Preferences.shared.areaPresetSizes.count
            if count > 0 {
                presetIndex = presetIndex.map { $0 + 1 < count ? $0 + 1 : nil } ?? 0
                pendingRect = nil
                refresh()
            }
            return
        }
        switch Int(event.keyCode) {
        case 53: // escape
            if presetIndex != nil { presetIndex = nil; refresh(); return }
            onCancel?()
        case 49: // space
            if dragStart != nil {
                if !isMovingSelection {
                    isMovingSelection = true
                    lastMovePoint = dragCurrent
                }
            } else if purpose.allowsWindowMode, !event.isARepeat {
                let next: Mode = mode == .area ? .window : .area
                setMode(next)
                onModeChange?(next)
                updateCursor()
            }
        case 36, 76: // return: captures the hovered window, or confirms the pending area
            if let pending = pendingRect {
                capturedFromPreset = pendingFromPreset
                onArea?(pending)
            } else if mode == .window, let hovered = hoveredWindow {
                onWindow?(hovered.info)
            }
        default:
            super.keyDown(with: event)
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { isMovingSelection = false }
    }

    override func flagsChanged(with event: NSEvent) {
        isShiftDown = event.modifierFlags.contains(.shift)
        refresh()
    }

    // MARK: - Geometry

    private var selectionRect: CGRect? {
        guard let start = dragStart else { return nil }
        var dx = dragCurrent.x - start.x
        var dy = dragCurrent.y - start.y
        if isShiftDown && !isMovingSelection {
            let side = min(abs(dx), abs(dy))
            dx = side * (dx < 0 ? -1 : 1)
            dy = side * (dy < 0 ? -1 : 1)
        }
        let rect = CGRect(x: start.x, y: start.y, width: dx, height: dy).standardized
        return alignedToPixels(rect).intersection(bounds)
    }

    /// Aligned to the physical pixel grid for a crisp crop.
    private func alignedToPixels(_ rect: CGRect) -> CGRect {
        let scale = snapshot.scale
        return CGRect(
            x: (rect.minX * scale).rounded() / scale,
            y: (rect.minY * scale).rounded() / scale,
            width: (rect.width * scale).rounded() / scale,
            height: (rect.height * scale).rounded() / scale
        )
    }

    private func clamp(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(point.x, 0), bounds.maxX), y: min(max(point.y, 0), bounds.maxY))
    }

    /// Frontmost window under the cursor, in view coordinates.
    private func window(at point: CGPoint) -> (info: WindowInfo, rect: CGRect)? {
        let origin = snapshot.screen.frame.origin
        for info in windows {
            let rect = info.frame.offsetBy(dx: -origin.x, dy: -origin.y)
            if rect.contains(point) { return (info, rect.intersection(bounds)) }
        }
        return nil
    }

    // MARK: - Rendering

    private func refresh() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let dimPath = CGMutablePath()
        dimPath.addRect(bounds)

        var focus: CGRect?
        if mode == .window {
            hoveredWindow = mouse.flatMap { window(at: $0) }
            focus = hoveredWindow?.rect
        } else if let pending = pendingRect {
            focus = pending
        } else if let preset = presetRect {
            focus = preset
        } else if dragStart != nil {
            focus = selectionRect
        }

        if let rect = focus {
            dimPath.addRect(rect)
            borderLayer.path = CGPath(rect: rect.insetBy(dx: -0.5, dy: -0.5), transform: nil)
            cornersLayer.path = cornersPath(for: rect, showCenter: mode == .area, showEdges: mode == .area && pendingRect != nil)
            borderLayer.isHidden = false
            cornersLayer.isHidden = false
            crosshairLayer.isHidden = true
            if mode == .window, let hovered = hoveredWindow {
                layoutPill(sizePill, below: rect, text: windowLabel(hovered))
            } else {
                layoutPill(sizePill, below: rect, text: sizeLabel(rect))
            }
        } else {
            borderLayer.isHidden = true
            cornersLayer.isHidden = true
            sizePill.isHidden = true
            if mode == .area, let mouse {
                let path = CGMutablePath()
                let x = (mouse.x * snapshot.scale).rounded() / snapshot.scale
                let y = (mouse.y * snapshot.scale).rounded() / snapshot.scale
                path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: bounds.maxY))
                path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: bounds.maxX, y: y))
                crosshairLayer.path = path
                crosshairLayer.isHidden = false
            } else {
                crosshairLayer.isHidden = true
            }
        }
        dimLayer.path = dimPath

        if mode == .area, Preferences.shared.showMagnifier, let mouse {
            loupe.isHidden = false
            updateLoupe(at: mouse)
        } else {
            loupe.isHidden = true
        }

        layoutHint()
    }

    private func cornersPath(for rect: CGRect, showCenter: Bool, showEdges: Bool = false) -> CGPath {
        // AF brackets offset 4 pt from the frame, + AF point in the center.
        let length = min(16, rect.width / 3 + 4, rect.height / 3 + 4)
        let r = rect.insetBy(dx: -4, dy: -4)
        let path = CGMutablePath()
        if showCenter, rect.width > 48, rect.height > 48 {
            let c = CGPoint(x: rect.midX.rounded(), y: rect.midY.rounded())
            path.move(to: CGPoint(x: c.x - 5, y: c.y)); path.addLine(to: CGPoint(x: c.x + 5, y: c.y))
            path.move(to: CGPoint(x: c.x, y: c.y - 5)); path.addLine(to: CGPoint(x: c.x, y: c.y + 5))
        }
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
        // Adjustable area: a tick in the middle of each edge says it can be grabbed too.
        if showEdges {
            let tick = min(12, rect.width / 4, rect.height / 4)
            if tick >= 4 {
                let c = CGPoint(x: rect.midX.rounded(), y: rect.midY.rounded())
                for (a, b) in [
                    (CGPoint(x: c.x - tick / 2, y: r.minY), CGPoint(x: c.x + tick / 2, y: r.minY)),
                    (CGPoint(x: c.x - tick / 2, y: r.maxY), CGPoint(x: c.x + tick / 2, y: r.maxY)),
                    (CGPoint(x: r.minX, y: c.y - tick / 2), CGPoint(x: r.minX, y: c.y + tick / 2)),
                    (CGPoint(x: r.maxX, y: c.y - tick / 2), CGPoint(x: r.maxX, y: c.y + tick / 2)),
                ] {
                    path.move(to: a); path.addLine(to: b)
                }
            }
        }
        return path
    }

    private func sizeLabel(_ rect: CGRect) -> NSAttributedString {
        // Active fixed size: show the file's exact pixels.
        if (presetIndex != nil && pendingRect == nil) || (pendingRect != nil && pendingFromPreset) {
            return sizeText(Int((rect.width * snapshot.scale).rounded()), Int((rect.height * snapshot.scale).rounded()), unit: "px")
        }
        return sizeText(Int(rect.width.rounded()), Int(rect.height.rounded()), unit: nil)
    }

    private func sizeText(_ width: Int, _ height: Int, unit: String?) -> NSAttributedString {
        let number = Theme.readoutNS(14)
        let dim = NSColor.white.withAlphaComponent(0.45)
        let text = NSMutableAttributedString()
        text.append(NSAttributedString(string: "\(width)", attributes: [.font: number, .foregroundColor: NSColor.white]))
        text.append(NSAttributedString(string: " × ", attributes: [.font: Theme.readoutNS(12, .regular), .foregroundColor: dim]))
        text.append(NSAttributedString(string: "\(height)", attributes: [.font: number, .foregroundColor: NSColor.white]))
        if let unit {
            text.append(NSAttributedString(string: " " + unit, attributes: [.font: Theme.readoutNS(11, .medium), .foregroundColor: dim]))
        }
        return text
    }

    private func windowLabel(_ hovered: (info: WindowInfo, rect: CGRect)) -> NSAttributedString {
        let text = NSMutableAttributedString()
        let name = hovered.info.appName.isEmpty ? String(localized: "Window") : hovered.info.appName
        text.append(NSAttributedString(string: name, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]))
        return text
    }

    private func layoutPill(_ pill: PillLayer, below rect: CGRect, text: NSAttributedString) {
        pill.isHidden = false
        pill.update(text)
        let size = pill.bounds.size
        let gap: CGFloat = 12
        // Below the area, centered; inside if there isn't enough room below.
        var origin = CGPoint(x: rect.midX - size.width / 2, y: rect.minY - gap - size.height)
        if origin.y < 8 { origin.y = rect.minY + gap }
        origin.x = min(max(origin.x, 8), bounds.maxX - size.width - 8)
        pill.frame.origin = origin
    }

    /// Help at the bottom of the hovered screen: lists the useful keys.
    private func layoutHint() {
        // The all-in-one bar replaces the help at the bottom.
        guard modeBarHost == nil, mouse != nil, dragStart == nil else {
            hintPill.isHidden = true
            return
        }
        let key: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white]
        let label: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.white.withAlphaComponent(0.55)]
        let text = NSMutableAttributedString()
        if let title = purpose.title {
            text.append(NSAttributedString(string: title + "      ", attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: Theme.signalNS,
            ]))
        }
        if purpose.allowsWindowMode {
            text.append(NSAttributedString(string: String(localized: "Space") + "  ", attributes: key))
            text.append(NSAttributedString(
                string: (mode == .area ? String(localized: "Window") : String(localized: "Area")) + "      ",
                attributes: label
            ))
        }
        text.append(NSAttributedString(string: "⇧  ", attributes: key))
        text.append(NSAttributedString(string: String(localized: "Square") + "      ", attributes: label))
        text.append(NSAttributedString(string: String(localized: "Esc") + "  ", attributes: key))
        text.append(NSAttributedString(string: String(localized: "Cancel"), attributes: label))
        if mode == .window {
            // In window mode, ⇧ does nothing: remove the hint.
            let plain = text.string
            if let range = plain.range(of: "⇧  " + String(localized: "Square") + "      ") {
                text.deleteCharacters(in: NSRange(range, in: plain))
            }
        }
        hintPill.isHidden = false
        hintPill.update(text, height: 30, padding: 14)
        let size = hintPill.bounds.size
        hintPill.frame.origin = CGPoint(x: (bounds.midX - size.width / 2).rounded(), y: 28)
    }

    private func updateLoupe(at point: CGPoint) {
        let scale = snapshot.scale
        let pixelX = Int(point.x * scale)
        let pixelY = Int((bounds.height - point.y) * scale)
        loupe.update(
            image: snapshot.image,
            pixelX: pixelX,
            pixelY: pixelY,
            pointLabel: (Int(point.x), Int(bounds.height - point.y))
        )

        // Bottom-right of the cursor, flipped near the edges.
        let size = loupe.bounds.size
        let offset: CGFloat = 22
        var origin = CGPoint(x: point.x + offset, y: point.y - offset - size.height)
        if origin.x + size.width > bounds.maxX - 8 { origin.x = point.x - offset - size.width }
        if origin.y < 8 { origin.y = point.y + offset }
        loupe.frame.origin = origin
    }
}

// MARK: - Badge

/// Graphite badge for measurements and hints.
nonisolated final class PillLayer: CALayer {
    private let textLayer = CATextLayer()
    private var lastText: NSAttributedString?

    override init() {
        super.init()
        backgroundColor = Theme.panelNS.cgColor
        borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
        borderWidth = 0.5
        cornerRadius = 6
        cornerCurve = .continuous
        shadowColor = NSColor.black.cgColor
        shadowOpacity = 0.3
        shadowRadius = 6
        shadowOffset = CGSize(width: 0, height: -2)
        textLayer.alignmentMode = .center
        addSublayer(textLayer)
    }

    override init(layer: Any) { super.init(layer: layer) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var contentsScale: CGFloat {
        didSet { textLayer.contentsScale = contentsScale }
    }

    func update(_ text: NSAttributedString, height: CGFloat = 24, padding: CGFloat = 8) {
        guard text != lastText else { return }
        lastText = text
        let textSize = text.size()
        let size = CGSize(width: ceil(textSize.width) + padding * 2, height: height)
        bounds = CGRect(origin: .zero, size: size)
        textLayer.string = text
        textLayer.frame = CGRect(x: 0, y: (size.height - ceil(textSize.height)) / 2, width: size.width, height: ceil(textSize.height))
    }
}
