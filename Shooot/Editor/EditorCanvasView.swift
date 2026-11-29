import AppKit
import Observation

enum EditorCommand {
    case copy, save, done, close, share
}

/// Editor canvas: shows the image fitted to the window and handles mouse, keyboard and text.
final class EditorCanvasView: NSView, NSTextFieldDelegate {
    let document: AnnotationDocument
    var onCommand: ((EditorCommand) -> Void)?

    /// Space reserved for the chrome: toolbar + settings at the top (always reserved,
    /// so the image doesn't jump when the settings appear), actions at the bottom.
    private var chromeInsets: NSEdgeInsets {
        NSEdgeInsets(top: Preferences.shared.showToolLabels ? 146 : 132, left: 48, bottom: 76, right: 48)
    }

    private var dragStart: CGPoint?
    private var lastPoint: CGPoint = .zero
    private var movingID: UUID?
    private var didCheckpointMove = false
    private var textField: NSTextField?
    /// Mouse position in the view, for the eraser's brush circle.
    private var hoverPoint: CGPoint?

    init(document: AnnotationDocument) {
        self.document = document
        super.init(frame: .zero)
        observeDocument()
        document.commitPendingEdits = { [weak self] in self?.commitText() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func observeDocument() {
        withObservationTracking {
            _ = document.annotations
            _ = document.draft
            _ = document.cropRect
            _ = document.draftCrop
            _ = document.selectedID
            _ = document.tool
            _ = document.editingTextID
            _ = document.background
            _ = document.zoom
            _ = document.pan
            _ = document.image
            _ = document.eraseStroke
            _ = document.eraseBrushSize
            _ = document.retouchActivity
            _ = document.subjectIsolated
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.needsDisplay = true
                self.window?.invalidateCursorRects(for: self)
                self.observeDocument()
            }
        }
    }

    // MARK: - Geometry

    /// Display coordinate space: `rect` is the on-screen canvas, `scale` its factor,
    /// `origin` the image point located at the canvas corner.
    private struct Geometry {
        let rect: CGRect
        let scale: CGFloat
        let origin: CGPoint
    }

    /// While cropping, show the whole image; otherwise the final composition.
    private var showsComposition: Bool { document.tool != .crop }

    private var geometry: Geometry {
        let content = document.contentRect
        let canvasSize: CGSize
        let origin: CGPoint
        if showsComposition {
            if let background = document.background {
                let layout = background.layout(for: content.size)
                canvasSize = layout.canvas
                origin = CGPoint(x: content.minX - layout.contentOrigin.x, y: content.minY - layout.contentOrigin.y)
            } else {
                canvasSize = content.size
                origin = content.origin
            }
        } else {
            canvasSize = document.size
            origin = .zero
        }

        let available = CGRect(
            x: chromeInsets.left,
            y: chromeInsets.top,
            width: max(1, bounds.width - chromeInsets.left - chromeInsets.right),
            height: max(1, bounds.height - chromeInsets.top - chromeInsets.bottom)
        )
        let fit = min(available.width / canvasSize.width, available.height / canvasSize.height, 1)
        let scale = fit * document.zoom
        let size = CGSize(width: canvasSize.width * scale, height: canvasSize.height * scale)
        let rect = CGRect(
            x: (available.midX - size.width / 2 + document.pan.x).rounded(),
            y: (available.midY - size.height / 2 + document.pan.y).rounded(),
            width: size.width,
            height: size.height
        )
        return Geometry(rect: rect, scale: scale, origin: origin)
    }

    // MARK: - Zoom

    /// Zooms around a point in the view (the point under the cursor stays put).
    func setZoom(_ newZoom: CGFloat, around anchor: CGPoint? = nil) {
        commitText()
        let clamped = min(max(newZoom, 0.25), 8)
        let point = anchor ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let before = geometry
        let imageAnchor = CGPoint(x: (point.x - before.rect.minX) / before.scale, y: (point.y - before.rect.minY) / before.scale)
        document.zoom = clamped
        if clamped == 1 { document.pan = .zero; return }
        let after = geometry
        let moved = CGPoint(x: after.rect.minX + imageAnchor.x * after.scale, y: after.rect.minY + imageAnchor.y * after.scale)
        document.pan.x += point.x - moved.x
        document.pan.y += point.y - moved.y
    }

    override func magnify(with event: NSEvent) {
        setZoom(document.zoom * (1 + event.magnification), around: convert(event.locationInWindow, from: nil))
    }

    override func scrollWheel(with event: NSEvent) {
        guard document.zoom > 1 || event.modifierFlags.contains(.command) else { return super.scrollWheel(with: event) }
        if event.modifierFlags.contains(.command) {
            // ⌘ + scroll wheel: zoom.
            setZoom(document.zoom * (1 + event.scrollingDeltaY / 200), around: convert(event.locationInWindow, from: nil))
        } else {
            // Two fingers: pan the zoomed image.
            document.pan.x += event.scrollingDeltaX
            document.pan.y += event.scrollingDeltaY  // flipped view: y goes down, like natural scrolling
        }
    }

    private var displayScale: CGFloat { geometry.scale }

    private func imagePoint(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        let g = geometry
        return CGPoint(x: (p.x - g.rect.minX) / g.scale + g.origin.x, y: (p.y - g.rect.minY) / g.scale + g.origin.y)
    }

    private func viewPoint(_ p: CGPoint) -> CGPoint {
        let g = geometry
        return CGPoint(x: g.rect.minX + (p.x - g.origin.x) * g.scale, y: g.rect.minY + (p.y - g.origin.y) * g.scale)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        commitText()
    }

    // MARK: - Eraser cursor

    /// Area where the canvas, not the chrome, is under the mouse.
    private var editableArea: CGRect {
        let available = CGRect(
            x: chromeInsets.left, y: chromeInsets.top,
            width: max(1, bounds.width - chromeInsets.left - chromeInsets.right),
            height: max(1, bounds.height - chromeInsets.top - chromeInsets.bottom)
        )
        return geometry.rect.intersection(available)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func resetCursorRects() {
        guard document.tool == .erase else { return }
        let area = editableArea
        if !area.isEmpty { addCursorRect(area, cursor: .crosshair) }
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(event)
    }

    override func mouseExited(with event: NSEvent) {
        setHoverPoint(nil)
    }

    private func updateHover(_ event: NSEvent) {
        setHoverPoint(document.tool == .erase ? convert(event.locationInWindow, from: nil) : nil)
    }

    /// Moves the brush circle, redrawing only where it was and where it goes.
    private func setHoverPoint(_ point: CGPoint?) {
        guard point != hoverPoint else { return }
        if let old = hoverPoint { setNeedsDisplay(brushRect(at: old)) }
        hoverPoint = point
        if let point { setNeedsDisplay(brushRect(at: point)) }
    }

    private func brushRect(at point: CGPoint) -> CGRect {
        let radius = max(2, document.eraseBrushSize * geometry.scale / 2) + 3
        return CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2).integral
    }

    // MARK: - Rendering

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        context.setFillColor(NSColor(srgbRed: 0.075, green: 0.075, blue: 0.08, alpha: 1).cgColor)
        context.fill(bounds)

        let g = geometry
        let rect = g.rect
        let s = g.scale
        if abs(document.displayedScale - s) > 0.001 {
            let value = s
            Task { @MainActor [document] in document.displayedScale = value }
        }

        // Two-layer shadow, like the thumbnail.
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -1), blur: 2, color: NSColor.black.withAlphaComponent(0.5).cgColor)
        context.setFillColor(NSColor.black.cgColor)
        context.fill(rect)
        context.setShadow(offset: CGSize(width: 0, height: -14), blur: 36, color: NSColor.black.withAlphaComponent(0.45).cgColor)
        context.fill(rect)
        context.restoreGState()

        // Cut-out subject without a background: transparency shown as a subtle graphite checkerboard.
        if document.subjectIsolated, document.background == nil || !showsComposition {
            drawCheckerboard(in: rect.intersection(dirtyRect), origin: rect.origin, context: context)
        }

        context.saveGState()
        context.clip(to: rect)
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: s, y: s)
        if showsComposition {
            document.drawComposition(in: context, includeDraft: true, hiding: document.editingTextID)
            context.translateBy(x: -g.origin.x, y: -g.origin.y)
            drawSelection(in: context, scale: s)
        } else {
            AnnotationRenderer.draw(document, in: context, includeDraft: true, hiding: document.editingTextID)
            drawSelection(in: context, scale: s)
            drawCrop(in: context, scale: s)
        }
        if showsComposition { drawEraseStroke(in: context) }
        context.restoreGState()
        drawBrushCursor(in: context, scale: s)

        // Light hairline: separates the canvas from the background, even for a dark capture.
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.1).cgColor)
        context.setLineWidth(1)
        context.stroke(rect.insetBy(dx: -0.5, dy: -0.5))
    }

    /// Squares aligned on `origin` (the canvas corner), drawn only over the visible, dirty `rect`.
    private func drawCheckerboard(in rect: CGRect, origin: CGPoint, context: CGContext) {
        let area = rect.intersection(bounds)
        guard !area.isEmpty else { return }
        let square: CGFloat = 8
        context.saveGState()
        context.clip(to: area)
        context.setFillColor(NSColor(white: 0.17, alpha: 1).cgColor)
        context.fill(area)
        context.setFillColor(NSColor(white: 0.22, alpha: 1).cgColor)
        let firstColumn = Int(((area.minX - origin.x) / square).rounded(.down))
        let lastColumn = Int(((area.maxX - origin.x) / square).rounded(.up))
        let firstRow = Int(((area.minY - origin.y) / square).rounded(.down))
        let lastRow = Int(((area.maxY - origin.y) / square).rounded(.up))
        for row in firstRow..<max(firstRow, lastRow) {
            for column in firstColumn..<max(firstColumn, lastColumn) where (row + column) & 1 == 0 {
                context.fill(CGRect(x: origin.x + CGFloat(column) * square, y: origin.y + CGFloat(row) * square, width: square, height: square))
            }
        }
        context.restoreGState()
    }

    /// Area being erased: a translucent signal-yellow mask, flat (overlaps don't darken).
    /// The context is in image points, origin at the canvas corner.
    private func drawEraseStroke(in context: CGContext) {
        guard let stroke = document.eraseStroke, let first = stroke.first else { return }
        let diameter = document.eraseBrushSize
        context.saveGState()
        context.setAlpha(document.retouchActivity == .erasing ? 0.28 : 0.42)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.setFillColor(Theme.signalNS.cgColor)
        context.setStrokeColor(Theme.signalNS.cgColor)
        context.setLineWidth(diameter)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        if stroke.count == 1 {
            context.fillEllipse(in: CGRect(x: first.x - diameter / 2, y: first.y - diameter / 2, width: diameter, height: diameter))
        } else {
            context.move(to: first)
            for point in stroke.dropFirst() { context.addLine(to: point) }
            context.strokePath()
        }
        context.endTransparencyLayer()
        context.restoreGState()
    }

    /// Brush outline under the mouse, sized like the stroke it will paint.
    private func drawBrushCursor(in context: CGContext, scale s: CGFloat) {
        guard document.tool == .erase, let p = hoverPoint, editableArea.contains(p) else { return }
        let radius = max(2, document.eraseBrushSize * s / 2)
        let circle = CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)
        context.saveGState()
        context.setLineWidth(2.5)
        context.setStrokeColor(NSColor.black.withAlphaComponent(0.45).cgColor)
        context.strokeEllipse(in: circle)
        context.setLineWidth(1)
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.95).cgColor)
        context.strokeEllipse(in: circle)
        context.restoreGState()
    }

    private func drawSelection(in context: CGContext, scale s: CGFloat) {
        guard let selected = document.selected else { return }
        context.saveGState()
        let handles = Self.handles(for: selected)
        if handles.isEmpty || handles.count == 4 {
            // Dotted frame for shapes and elements without handles.
            let r = selected.bounds.insetBy(dx: -4 / s, dy: -4 / s)
            context.setStrokeColor(Theme.signalNS.cgColor)
            context.setLineWidth(1 / s)
            context.setLineDash(phase: 0, lengths: [4 / s, 3 / s])
            context.stroke(r)
            context.setLineDash(phase: 0, lengths: [])
        }
        // Handles: white disc ringed in signal yellow.
        for (_, point) in handles {
            let radius = 4.5 / s
            let rect = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
            context.setShadow(offset: .zero, blur: 2 / s, color: NSColor.black.withAlphaComponent(0.5).cgColor)
            context.setFillColor(NSColor.white.cgColor)
            context.fillEllipse(in: rect)
            context.setShadow(offset: .zero, blur: 0, color: nil)
            context.setStrokeColor(Theme.signalNS.cgColor)
            context.setLineWidth(1.5 / s)
            context.strokeEllipse(in: rect)
        }
        context.restoreGState()
    }

    private func drawCrop(in context: CGContext, scale s: CGFloat) {
        let crop = document.draftCrop ?? document.cropRect
        guard let crop = crop?.standardized, crop.width > 0, crop.height > 0 else { return }

        let path = CGMutablePath()
        path.addRect(document.bounds)
        path.addRect(crop)
        context.saveGState()
        context.addPath(path)
        context.setFillColor(NSColor.black.withAlphaComponent(document.tool == .crop ? 0.6 : 0.82).cgColor)
        context.fillPath(using: .evenOdd)

        // AF brackets: the app's signature, also in cropping.
        context.setStrokeColor(Theme.signalNS.cgColor)
        context.setLineWidth(2 / s)
        context.setLineCap(.square)
        let l = min(16 / s, crop.width / 3, crop.height / 3)
        for (corner, dx, dy) in [
            (CGPoint(x: crop.minX, y: crop.minY), l, l),
            (CGPoint(x: crop.maxX, y: crop.minY), -l, l),
            (CGPoint(x: crop.minX, y: crop.maxY), l, -l),
            (CGPoint(x: crop.maxX, y: crop.maxY), -l, -l),
        ] {
            context.move(to: CGPoint(x: corner.x + dx, y: corner.y))
            context.addLine(to: corner)
            context.addLine(to: CGPoint(x: corner.x, y: corner.y + dy))
        }
        context.strokePath()
        context.restoreGState()
    }

    // MARK: - Handles

    private enum Handle: Equatable {
        case start, end
        case corner(Int) // 0 top-left, 1 top-right, 2 bottom-left, 3 bottom-right
    }

    private static func handles(for annotation: Annotation) -> [(Handle, CGPoint)] {
        switch annotation.kind {
        case let .arrow(a, b), let .line(a, b):
            return [(.start, a), (.end, b)]
        case let .rectangle(r), let .ellipse(r), let .redaction(r, _), let .spotlight(r):
            let r = r.standardized
            return [
                (.corner(0), CGPoint(x: r.minX, y: r.minY)), (.corner(1), CGPoint(x: r.maxX, y: r.minY)),
                (.corner(2), CGPoint(x: r.minX, y: r.maxY)), (.corner(3), CGPoint(x: r.maxX, y: r.maxY)),
            ]
        default:
            return []
        }
    }

    private func handle(at point: CGPoint) -> (UUID, Handle)? {
        guard let selected = document.selected else { return nil }
        let tolerance = 8 / displayScale
        for (handle, location) in Self.handles(for: selected) where hypot(point.x - location.x, point.y - location.y) <= tolerance {
            return (selected.id, handle)
        }
        return nil
    }

    private static func resize(_ annotation: inout Annotation, handle: Handle, to p: CGPoint, constrained: Bool) {
        func opposite(_ r: CGRect, _ index: Int) -> CGPoint {
            switch index {
            case 0: CGPoint(x: r.maxX, y: r.maxY)
            case 1: CGPoint(x: r.minX, y: r.maxY)
            case 2: CGPoint(x: r.maxX, y: r.minY)
            default: CGPoint(x: r.minX, y: r.minY)
            }
        }
        switch (annotation.kind, handle) {
        case let (.arrow(_, b), .start): annotation.kind = .arrow(constrained ? p.snapped45(from: b) : p, b)
        case let (.arrow(a, _), .end): annotation.kind = .arrow(a, constrained ? p.snapped45(from: a) : p)
        case let (.line(_, b), .start): annotation.kind = .line(constrained ? p.snapped45(from: b) : p, b)
        case let (.line(a, _), .end): annotation.kind = .line(a, constrained ? p.snapped45(from: a) : p)
        case let (.rectangle(r), .corner(i)): annotation.kind = .rectangle(CGRect(from: opposite(r.standardized, i), to: p, square: constrained))
        case let (.ellipse(r), .corner(i)): annotation.kind = .ellipse(CGRect(from: opposite(r.standardized, i), to: p, square: constrained))
        case let (.redaction(r, mode), .corner(i)): annotation.kind = .redaction(CGRect(from: opposite(r.standardized, i), to: p, square: constrained), mode)
        case let (.spotlight(r), .corner(i)): annotation.kind = .spotlight(CGRect(from: opposite(r.standardized, i), to: p, square: constrained))
        default: break
        }
    }

    // MARK: - Mouse

    private var resizing: (id: UUID, handle: Handle)?

    override func mouseDown(with event: NSEvent) {
        if textField != nil { commitText() }
        window?.makeFirstResponder(self)

        let p = imagePoint(event)
        dragStart = p
        lastPoint = p
        didCheckpointMove = false
        let style = document.style

        // 1. Handle of the selected annotation.
        if let (id, handle) = handle(at: p) {
            resizing = (id, handle)
            return
        }

        switch document.tool {
        case .select:
            if let hit = document.hitTest(p) {
                document.selectedID = hit.id
                movingID = hit.id
                if event.clickCount == 2, case .text = hit.kind { beginEditing(hit.id) }
            } else {
                document.selectedID = nil
            }
        case .crop:
            document.draftCrop = CGRect(origin: p, size: .zero)
        case .background:
            break
        case .erase:
            // One fill at a time: the next stroke starts once the previous one has landed.
            guard document.retouchActivity == nil else { dragStart = nil; return }
            document.selectedID = nil
            document.eraseStroke = [p]
        default:
            // Clicking an existing annotation selects and moves it,
            // whatever the tool: no need to go back to selection.
            if let hit = document.hitTest(p, strict: true) {
                document.selectedID = hit.id
                movingID = hit.id
                if event.clickCount == 2, case .text = hit.kind { beginEditing(hit.id) }
                return
            }
            document.selectedID = nil
            switch document.tool {
            case .counter:
                let annotation = Annotation(kind: .counter(p, document.nextCounter), style: style)
                document.add(annotation)
            case .text:
                let annotation = Annotation(kind: .text(p, ""), style: style)
                document.add(annotation)
                beginEditing(annotation.id)
            case .pen:
                document.draft = Annotation(kind: .pen([p]), style: style)
            case .highlighter:
                document.draft = Annotation(kind: .highlighter([p]), style: style)
            default:
                document.draft = shape(from: p, to: p, constrained: false)
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let p = imagePoint(event)
        let constrained = event.modifierFlags.contains(.shift)
        defer { lastPoint = p }
        updateHover(event)

        if let resizing {
            if !didCheckpointMove { document.checkpoint(); didCheckpointMove = true }
            document.update(resizing.id) { Self.resize(&$0, handle: resizing.handle, to: p, constrained: constrained) }
            return
        }
        if let id = movingID {
            if !didCheckpointMove { document.checkpoint(); didCheckpointMove = true }
            let dx = p.x - lastPoint.x, dy = p.y - lastPoint.y
            document.update(id) { $0.translate(dx: dx, dy: dy) }
            return
        }

        switch document.tool {
        case .pen, .highlighter:
            guard var draft = document.draft, hypot(p.x - lastPoint.x, p.y - lastPoint.y) > 1 else { return }
            switch draft.kind {
            case let .pen(points): draft.kind = .pen(points + [p])
            case let .highlighter(points):
                // Highlighter: ⇧ draws a straight horizontal line.
                if constrained, let first = points.first {
                    draft.kind = .highlighter([first, CGPoint(x: p.x, y: first.y)])
                } else {
                    draft.kind = .highlighter(points + [p])
                }
            default: break
            }
            document.draft = draft
        case .crop:
            document.draftCrop = CGRect(from: start, to: p, square: constrained).intersection(document.bounds)
        case .erase:
            guard var stroke = document.eraseStroke, let last = stroke.last else { return }
            // Shift: straight line from the start of the stroke.
            if constrained { stroke = [stroke[0], p] } else if hypot(p.x - last.x, p.y - last.y) > 0.5 { stroke.append(p) }
            document.eraseStroke = stroke
        case .select, .counter, .text, .background:
            break
        default:
            if document.draft != nil {
                document.draft = shape(from: start, to: p, constrained: constrained)
            }
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            movingID = nil
            resizing = nil
            dragStart = nil
        }
        if resizing != nil || movingID != nil { return }

        switch document.tool {
        case .crop:
            if let crop = document.draftCrop?.standardized, crop.width > 8, crop.height > 8 {
                document.checkpoint()
                document.cropRect = crop
            }
            document.draftCrop = nil
        case .erase:
            guard dragStart != nil, let stroke = document.eraseStroke, document.retouchActivity == nil else { return }
            let diameter = document.eraseBrushSize
            Task { [document] in await document.erase(stroke: stroke, diameter: diameter) }
        default:
            if let draft = document.draft, isMeaningful(draft) {
                document.add(draft)
                // Selected right away: handles and style adjustable without switching tools.
                document.selectedID = draft.id
            }
            document.draft = nil
        }
    }

    private func shape(from a: CGPoint, to b: CGPoint, constrained: Bool) -> Annotation {
        let style = document.style
        switch document.tool {
        case .arrow:
            return Annotation(kind: .arrow(a, constrained ? b.snapped45(from: a) : b), style: style)
        case .line:
            return Annotation(kind: .line(a, constrained ? b.snapped45(from: a) : b), style: style)
        case .ellipse:
            return Annotation(kind: .ellipse(CGRect(from: a, to: b, square: constrained)), style: style)
        case .redact:
            return Annotation(kind: .redaction(CGRect(from: a, to: b, square: constrained), document.redactionMode), style: style)
        case .spotlight:
            return Annotation(kind: .spotlight(CGRect(from: a, to: b, square: constrained)), style: style)
        default:
            return Annotation(kind: .rectangle(CGRect(from: a, to: b, square: constrained)), style: style)
        }
    }

    private func isMeaningful(_ annotation: Annotation) -> Bool {
        switch annotation.kind {
        case let .pen(points), let .highlighter(points):
            return points.count > 1
        default:
            let b = annotation.bounds
            return b.width > 3 || b.height > 3
        }
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if flags.contains(.command) {
            switch key {
            case "z" where flags.contains(.shift): document.redo()
            case "z": document.undo()
            case "c": onCommand?(.copy)
            case "s" where flags.contains(.shift): onCommand?(.share)
            case "s": onCommand?(.save)
            case "w": onCommand?(.close)
            case "=", "+": setZoom(document.zoom * 1.25)
            case "-": setZoom(document.zoom / 1.25)
            case "0": setZoom(1)
            case "d": duplicateSelection()
            case "b" where flags.contains(.shift): document.performAutoBalance()
            case "r" where flags.contains(.shift): document.apply(.rotateCounterclockwise)
            case "r": document.apply(.rotateClockwise)
            default: super.keyDown(with: event)
            }
            return
        }

        switch Int(event.keyCode) {
        case 51, 117: // backspace, delete
            document.deleteSelected()
            return
        case 53: // escape: cancels a stroke, deselects, then closes
            if document.eraseStroke != nil, document.retouchActivity == nil {
                document.eraseStroke = nil
                dragStart = nil
            } else if document.selectedID != nil {
                document.selectedID = nil
            } else if document.retouchActivity == nil {
                // Never closes while a pixel edit is computed (it would be lost).
                onCommand?(.close)
            }
            return
        case 36, 76: // return
            onCommand?(.done)
            return
        default:
            break
        }

        // Fine nudging of the selection with arrow keys (⇧: by 10).
        if let id = document.selectedID, let arrow = arrowDelta(event, big: flags.contains(.shift)) {
            document.checkpoint()
            document.update(id) { $0.translate(dx: arrow.x, dy: arrow.y) }
            return
        }

        // 1 to 6: color; [ and ]: width (physical keys, independent of keyboard layout).
        let colorKeys: [UInt16: Int] = [18: 0, 19: 1, 20: 2, 21: 3, 23: 4, 22: 5]
        if flags.isEmpty, let index = colorKeys[event.keyCode], index < AnnotationColor.allCases.count {
            document.setColor(AnnotationColor.allCases[index])
            return
        }
        if flags.isEmpty, event.keyCode == 33 || event.keyCode == 30, document.tool == .erase {
            let range = AnnotationDocument.eraseBrushRange
            let size = document.eraseBrushSize * (event.keyCode == 33 ? 0.8 : 1.25)
            document.eraseBrushSize = min(max(size.rounded(), range.lowerBound), range.upperBound)
            return
        }
        if flags.isEmpty, event.keyCode == 33 || event.keyCode == 30 {
            let widths = StrokeWidth.allCases
            let current = widths.firstIndex(of: document.activeStyle.width) ?? 1
            let next = event.keyCode == 33 ? max(0, current - 1) : min(widths.count - 1, current + 1)
            document.setWidth(widths[next])
            return
        }
        if flags.isEmpty, let character = key.first, let tool = Tool.allCases.first(where: { $0.key == character }) {
            document.tool = tool
            return
        }
        // ⇧E: removes the background (one click, undoable).
        if flags == .shift, key == "e" {
            document.tool = .erase
            Task { [document] in await EditorView.removeBackground(document) }
            return
        }
        // ⇧B: switches to the next redaction mode.
        if flags == .shift, key == "b" {
            let modes = RedactionMode.allCases
            let index = modes.firstIndex(of: document.redactionMode) ?? 0
            document.redactionMode = modes[(index + 1) % modes.count]
            document.tool = .redact
            return
        }
        super.keyDown(with: event)
    }

    private func duplicateSelection() {
        guard var copy = document.selected else { return }
        copy = Annotation(kind: copy.kind, style: copy.style)
        copy.translate(dx: 12, dy: 12)
        document.add(copy)
        document.selectedID = copy.id
    }

    private func arrowDelta(_ event: NSEvent, big: Bool) -> CGPoint? {
        let step: CGFloat = big ? 10 : 1
        switch Int(event.keyCode) {
        case 123: return CGPoint(x: -step, y: 0)
        case 124: return CGPoint(x: step, y: 0)
        case 125: return CGPoint(x: 0, y: step)
        case 126: return CGPoint(x: 0, y: -step)
        default: return nil
        }
    }

    // MARK: - Text

    private func beginEditing(_ id: UUID) {
        guard let annotation = document.annotation(id), case let .text(origin, string) = annotation.kind else { return }
        commitText()
        document.selectedID = nil
        document.editingTextID = id

        let field = NSTextField(string: string)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = AnnotationRenderer.textFont(annotation.style, scale: displayScale)
        field.textColor = annotation.style.textPill == true ? annotation.style.contrastingColor : annotation.style.resolvedColor
        if annotation.style.textPill == true {
            field.drawsBackground = true
            field.backgroundColor = annotation.style.resolvedColor
        }
        field.delegate = self
        field.cell?.isScrollable = true
        field.cell?.wraps = false

        let p = viewPoint(origin)
        let insets = AnnotationRenderer.pillInsets(annotation.style)
        field.frame.origin = CGPoint(x: p.x - 2 + insets.width * displayScale, y: p.y + insets.height * displayScale)
        resize(field)
        addSubview(field)
        window?.makeFirstResponder(field)
        textField = field
    }

    private func resize(_ field: NSTextField) {
        field.sizeToFit()
        field.frame.size.width = max(field.frame.width + 12, 40)
    }

    func controlTextDidChange(_ notification: Notification) {
        if let field = textField { resize(field) }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        commitText()
    }

    /// Commits the text being typed (also called before any render or close).
    func commitText() {
        guard let field = textField, let id = document.editingTextID else { return }
        textField = nil
        document.editingTextID = nil
        let string = field.stringValue
        field.removeFromSuperview()

        // An edited existing text counts as a full undo step.
        if case let .text(_, previous) = document.annotation(id)?.kind, !previous.isEmpty, previous != string {
            document.checkpoint()
        }
        if string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            document.remove(id)
        } else {
            document.update(id) { annotation in
                if case let .text(origin, _) = annotation.kind {
                    annotation.kind = .text(origin, string)
                }
            }
            document.selectedID = id
        }
        window?.makeFirstResponder(self)
    }
}
