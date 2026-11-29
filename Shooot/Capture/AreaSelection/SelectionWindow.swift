import AppKit

/// Borderless panel that covers a screen and shows its frozen image (selection, colour picker).
class FrozenScreenPanel: NSPanel {
    init(screen: NSScreen, content: NSView) {
        let frame = screen.frame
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
        contentView = content
        setFrame(frame, display: false)
    }

    override var canBecomeKey: Bool { true }

    /// Fades the panels out, restores the arrow cursor, then calls `completion`.
    static func dismiss(_ panels: [NSWindow], completion: @escaping @MainActor () -> Void) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for panel in panels { panel.animator().alphaValue = 0 }
        } completionHandler: {
            MainActor.assumeIsolated {
                for panel in panels { panel.orderOut(nil) }
                NSCursor.arrow.set()
                completion()
            }
        }
    }
}

/// Frozen screen for area and window selection.
final class SelectionWindow: FrozenScreenPanel {
    let selectionView: SelectionView

    init(display: DisplaySnapshot, windows: [WindowInfo], purpose: SelectionPurpose, mode: SelectionView.Mode) {
        let view = SelectionView(
            snapshot: display,
            windows: windows,
            purpose: purpose,
            mode: mode,
            frame: CGRect(origin: .zero, size: display.screen.frame.size)
        )
        selectionView = view
        super.init(screen: display.screen, content: view)
    }
}
