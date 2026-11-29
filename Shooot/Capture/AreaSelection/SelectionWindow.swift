import AppKit

/// Borderless window that covers a screen and shows its frozen image.
final class SelectionWindow: NSPanel {
    let selectionView: SelectionView

    init(display: DisplaySnapshot, windows: [WindowInfo], purpose: SelectionPurpose, mode: SelectionView.Mode) {
        let frame = display.screen.frame
        selectionView = SelectionView(
            snapshot: display,
            windows: windows,
            purpose: purpose,
            mode: mode,
            frame: CGRect(origin: .zero, size: frame.size)
        )

        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        level = .screenSaver
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = selectionView
        setFrame(frame, display: false)
    }

    override var canBecomeKey: Bool { true }
}
