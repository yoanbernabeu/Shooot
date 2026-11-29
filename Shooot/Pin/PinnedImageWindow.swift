import AppKit
import SwiftUI

/// Keeps pinned captures alive.
final class PinController {
    private var windows: [PinnedImageWindow] = []

    func pin(image: NSImage, pointSize: CGSize, from startFrame: CGRect) {
        let screen = NSScreen.screens.first { $0.frame.intersects(startFrame) } ?? NSScreen.main ?? NSScreen.screens[0]
        let visible = screen.visibleFrame

        // Actual size, capped at 60% of the screen.
        let maxSize = CGSize(width: visible.width * 0.6, height: visible.height * 0.6)
        let factor = min(1, maxSize.width / pointSize.width, maxSize.height / pointSize.height)
        let size = CGSize(width: (pointSize.width * factor).rounded(), height: (pointSize.height * factor).rounded())
        let frame = CGRect(
            x: visible.midX - size.width / 2,
            y: visible.midY - size.height / 2,
            width: size.width,
            height: size.height
        )

        let window = PinnedImageWindow(image: image, frame: Motion.reduced ? frame : startFrame)
        window.onClose = { [weak self, weak window] in
            guard let window else { return }
            self?.windows.removeAll { $0 === window }
        }
        window.naturalSize = size
        windows.append(window)
        window.alphaValue = 0
        window.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.38
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
            window.animator().setFrame(frame, display: true)
            window.animator().alphaValue = 1
        }
    }
}

final class PinnedImageWindow: NSPanel {
    var onClose: (() -> Void)?

    init(image: NSImage, frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentAspectRatio = image.size

        let host = PinnedHostingView(rootView: PinnedImageView(image: image) { [weak self] in self?.dismiss() })
        host.sizingOptions = []
        host.onOpacityDelta = { [weak self] delta in
            guard let self else { return }
            alphaValue = min(1, max(0.2, alphaValue + delta))
        }
        contentView = host
    }

    override var canBecomeKey: Bool { true }

    /// Escape closes; arrows move (⇧: by 10); ⌘+ / ⌘− / ⌘0 for size.
    override func keyDown(with event: NSEvent) {
        let big = event.modifierFlags.contains(.shift)
        let step: CGFloat = big ? 10 : 1
        if event.modifierFlags.contains(.command) {
            switch event.charactersIgnoringModifiers {
            case "=", "+": return zoom(by: 1.1)
            case "-": return zoom(by: 1 / 1.1)
            case "0": return zoom(to: naturalSize)
            default: return super.keyDown(with: event)
            }
        }
        switch Int(event.keyCode) {
        case 53: dismiss()
        case 123: setFrameOrigin(CGPoint(x: frame.minX - step, y: frame.minY))
        case 124: setFrameOrigin(CGPoint(x: frame.minX + step, y: frame.minY))
        case 125: setFrameOrigin(CGPoint(x: frame.minX, y: frame.minY - step))
        case 126: setFrameOrigin(CGPoint(x: frame.minX, y: frame.minY + step))
        default: super.keyDown(with: event)
        }
    }

    var naturalSize: CGSize = .zero

    private func zoom(by factor: CGFloat) {
        zoom(to: CGSize(width: frame.width * factor, height: frame.height * factor))
    }

    private func zoom(to size: CGSize) {
        guard size.width >= 60, size.height >= 40 else { return }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        setFrame(CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height), display: true, animate: !Motion.reduced)
    }

    func dismiss() {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                self?.orderOut(nil)
                self?.onClose?()
            }
        }
    }
}

private struct PinnedImageView: View {
    let image: NSImage
    let onClose: () -> Void
    @State private var isHovering = false

    var body: some View {
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(.white.opacity(isHovering ? 0.35 : 0.12), lineWidth: 0.5)
            }
            .overlay(alignment: .topLeading) {
                if isHovering {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(width: 22, height: 22)
                            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(Theme.hairline, lineWidth: 0.5)
                            }
                    }
                    .buttonStyle(.plain)
                    .padding(6)
                    .transition(.opacity)
                    .help(Text("Unpin (Esc)"))
                }
            }
            .onHover { hovering in
                withAnimation(.smooth(duration: 0.18)) { isHovering = hovering }
            }
            .contextMenu {
                Button("Copy") {
                    if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                        let scale = CGFloat(cgImage.width) / max(image.size.width, 1)
                        CaptureOutput.copyToPasteboard(CaptureResult(image: cgImage, scale: scale, screen: nil))
                    }
                }
                Divider()
                Button("Close", action: onClose)
            }
    }
}

/// Drag to move, scroll wheel or vertical trackpad to adjust opacity.
private final class PinnedHostingView<Content: View>: NSHostingView<Content> {
    var onOpacityDelta: ((CGFloat) -> Void)?

    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.004 : event.scrollingDeltaY * 0.05
        onOpacityDelta?(delta)
    }
}
