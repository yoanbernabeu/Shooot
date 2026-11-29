import AppKit
import AVFoundation
import SwiftUI

/// The live camera bubble: a floating panel showing the camera, masked as a circle or a
/// rounded square, with a thin white border and the window's soft shadow.
///
/// It never activates Shooot nor becomes key, so the viewfinder keeps the keyboard and
/// the recorded app keeps the focus. It sits above the viewfinder's frozen screen and
/// the click rings, and can be dragged anywhere.
final class CameraBubblePanel: NSPanel {
    private let bubble: CameraBubbleView
    private let hint: NSPanel
    /// The user dropped the bubble somewhere: its new frame.
    var onMoved: ((CGRect) -> Void)?

    init(session: AVCaptureSession) {
        bubble = CameraBubbleView(session: session)
        hint = Self.makeHint()
        super.init(contentRect: CGRect(x: 0, y: 0, width: 170, height: 170), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // Above the viewfinder (`.screenSaver`) and the click rings.
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        isOpaque = false
        backgroundColor = .clear
        // The window server draws the shadow from the masked content: soft, and never clipped.
        hasShadow = true
        isReleasedWhenClosed = false
        animationBehavior = .none
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = bubble
        bubble.onDragEnded = { [weak self] in
            guard let self else { return }
            onMoved?(frame)
        }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    var previewLayer: AVCaptureVideoPreviewLayer { bubble.preview }

    /// Shape, size and mirroring, from the preferences.
    func apply(shape: CameraBubbleShape, side: CGFloat, mirrored: Bool) {
        if frame.width != side {
            // Grows or shrinks around its centre.
            let center = CGPoint(x: frame.midX, y: frame.midY)
            setFrame(CGRect(x: (center.x - side / 2).rounded(), y: (center.y - side / 2).rounded(), width: side, height: side), display: true)
        }
        bubble.apply(cornerRadius: shape.cornerRadius(side: side), mirrored: mirrored)
        invalidateShadow()
    }

    /// Moves the bubble (and its hint).
    func place(_ frame: CGRect) {
        setFrame(frame, display: true)
        layoutHint()
    }

    /// "Drag to move" under the bubble, in the viewfinder only: during a recording it
    /// would be filmed.
    func setHint(_ text: String?) {
        guard let text else {
            if let parent = hint.parent { parent.removeChildWindow(hint) }
            hint.orderOut(nil)
            return
        }
        (hint.contentView as? NSHostingView<CameraBubbleHint>)?.rootView = CameraBubbleHint(text: text)
        layoutHint()
        if hint.parent == nil, isVisible { addChildWindow(hint, ordered: .above) }
    }

    override func orderOut(_ sender: Any?) {
        if let parent = hint.parent { parent.removeChildWindow(hint) }
        hint.orderOut(nil)
        super.orderOut(sender)
    }

    private func layoutHint() {
        guard let host = hint.contentView else { return }
        let size = host.fittingSize
        hint.setFrame(CGRect(x: (frame.midX - size.width / 2).rounded(), y: frame.minY - size.height - 8, width: size.width, height: size.height), display: true)
    }

    private static func makeHint() -> NSPanel {
        let host = NSHostingView(rootView: CameraBubbleHint(text: ""))
        host.sizingOptions = [.intrinsicContentSize]
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = host
        return panel
    }
}

/// Short caption under the bubble, in the instrument style.
struct CameraBubbleHint: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 11))
            .foregroundStyle(.white.opacity(0.8))
            .multilineTextAlignment(.center)
            .lineSpacing(2)
            .frame(maxWidth: 190)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Theme.panel.opacity(0.92), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .environment(\.colorScheme, .dark)
    }
}

/// The camera preview inside its mask; dragging it moves the panel.
private final class CameraBubbleView: NSView {
    let preview: AVCaptureVideoPreviewLayer
    var onDragEnded: (() -> Void)?
    private var dragStart: (mouse: CGPoint, origin: CGPoint)?

    init(session: AVCaptureSession) {
        preview = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: CGRect(x: 0, y: 0, width: 170, height: 170))
        wantsLayer = true
        guard let root = layer else { return }
        root.masksToBounds = true
        // Graphite until the first frame arrives.
        root.backgroundColor = NSColor(srgbRed: 0.23, green: 0.23, blue: 0.245, alpha: 1).cgColor
        root.borderColor = NSColor.white.cgColor
        root.borderWidth = 2.5
        preview.videoGravity = .resizeAspectFill
        preview.frame = bounds
        preview.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        root.insertSublayer(preview, at: 0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func apply(cornerRadius: CGFloat, mirrored: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        // The connection mirrors when it can; otherwise the layer is flipped.
        if let connection = preview.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = mirrored
            preview.setAffineTransform(.identity)
        } else {
            preview.setAffineTransform(mirrored ? CGAffineTransform(scaleX: -1, y: 1) : .identity)
        }
        CATransaction.commit()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeAlways, .inVisibleRect], owner: self))
    }

    override func cursorUpdate(with event: NSEvent) {
        (dragStart == nil ? NSCursor.openHand : NSCursor.closedHand).set()
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        dragStart = (NSEvent.mouseLocation, window.frame.origin)
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let dragStart else { return }
        let mouse = NSEvent.mouseLocation
        var frame = window.frame
        frame.origin = CGPoint(x: dragStart.origin.x + mouse.x - dragStart.mouse.x, y: dragStart.origin.y + mouse.y - dragStart.mouse.y)
        // Stays whole on the display under the pointer.
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) {
            frame = CameraMath.clamp(frame, to: screen.frame)
        }
        // Round the origin only: `integral` rounds outwards, so on Retina (half-point mouse
        // moves) it grew the bubble by a point on every drag event.
        frame.origin = CGPoint(x: frame.origin.x.rounded(), y: frame.origin.y.rounded())
        (window as? CameraBubblePanel)?.place(frame)
    }

    override func mouseUp(with event: NSEvent) {
        guard dragStart != nil else { return }
        dragStart = nil
        NSCursor.openHand.set()
        onDragEnded?()
    }
}
