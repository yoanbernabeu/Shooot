import AppKit

/// A window whose content draws its own header bar under a transparent title bar,
/// with the close / minimize / zoom buttons centred vertically in that bar.
///
/// An empty `NSToolbar` used to give the title bar its height, but on macOS 26 the
/// toolbar swallows clicks on the content beneath it (search fields, buttons) and
/// can hide it. A plain title bar lets those clicks through; this class only moves
/// the window buttons, every time AppKit lays the title bar out again.
final class HeaderBarWindow: NSWindow {
    /// Height of the content's header bar, in points.
    var barHeight: CGFloat = 52 { didSet { alignWindowButtons() } }
    /// Left edge of the close button, in points.
    var buttonsLeading: CGFloat = 19 { didSet { alignWindowButtons() } }

    private var observers: [NSObjectProtocol] = []

    init(contentRect: CGRect, styleMask: NSWindow.StyleMask) {
        super.init(contentRect: contentRect, styleMask: styleMask.union(.fullSizeContentView), backing: .buffered, defer: false)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        let center = NotificationCenter.default
        for name in [NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification,
                     NSWindow.didExitFullScreenNotification, NSWindow.didBecomeKeyNotification] {
            observers.append(center.addObserver(forName: name, object: self, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.alignWindowButtons() }
            })
        }
    }

    isolated deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    override func layoutIfNeeded() {
        super.layoutIfNeeded()
        alignWindowButtons()
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(frameRect, display: flag)
        alignWindowButtons()
    }

    /// Grows the title bar to the header's height and centres the three buttons in it.
    /// Left alone in full screen, where AppKit shows its own title bar on hover.
    private func alignWindowButtons() {
        guard !styleMask.contains(.fullScreen),
              let close = standardWindowButton(.closeButton),
              let titlebar = close.superview,
              let container = titlebar.superview
        else { return }
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap(standardWindowButton)
        if container.frame.height != barHeight, let frameView = container.superview {
            container.frame = CGRect(x: 0, y: frameView.bounds.height - barHeight, width: frameView.bounds.width, height: barHeight)
        }
        let spacing = buttons.count > 1 ? buttons[1].frame.minX - buttons[0].frame.minX : 20
        for (index, button) in buttons.enumerated() {
            let origin = CGPoint(x: buttonsLeading + CGFloat(index) * spacing,
                                 y: ((titlebar.bounds.height - button.frame.height) / 2).rounded())
            if button.frame.origin != origin { button.setFrameOrigin(origin) }
        }
    }
}
