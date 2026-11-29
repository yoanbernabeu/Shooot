import AppKit
import ApplicationServices
import Carbon.HIToolbox
import ScreenCaptureKit
import SwiftUI

/// Scrolling capture: the user scrolls the content, Shooot stitches the frames.
final class ScrollingCaptureSession {
    private let rect: CGRect          // area, in global Cocoa coordinates
    private let screen: NSScreen
    private let completion: (CaptureResult?) -> Void

    private let model = ScrollingModel()
    private let stitcher = Stitcher()
    private var frameWindow: NSPanel?
    private var controlPanel: NSPanel?
    private var loop: Task<Void, Never>?
    /// Escape and Return, active for the duration of the session (no permission required).
    private let keys = HotkeyCenter()

    init(rect: CGRect, screen: NSScreen, completion: @escaping (CaptureResult?) -> Void) {
        self.rect = rect
        self.screen = screen
        self.completion = completion
    }

    func start() {
        showFrame()
        showControls()
        keys.register(keyCode: UInt32(kVK_Escape), modifiers: 0) { [weak self] in self?.finish(keep: false) }
        keys.register(keyCode: UInt32(kVK_Return), modifiers: 0) { [weak self] in self?.finish(keep: true) }
        loop = Task { [weak self] in await self?.captureLoop() }
    }

    // MARK: - Capture loop

    private func captureLoop() async {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let displayID = screen.displayID,
              let display = content.displays.first(where: { $0.displayID == displayID })
        else { return finish(keep: false) }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let filter = SCContentFilter(
            display: display,
            excludingApplications: content.applications.filter { $0.processID == ownPID },
            exceptingWindows: []
        )
        let scale = screen.backingScaleFactor
        let config = SCStreamConfiguration()
        // sourceRect: screen points, origin at top-left.
        let local = rect.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
        config.sourceRect = CGRect(x: local.minX, y: screen.frame.height - local.maxY, width: local.width, height: local.height)
        config.width = Int(local.width * scale)
        config.height = Int(local.height * scale)
        config.showsCursor = false
        config.captureResolution = .best

        var lastHeight = 0
        var stillFrames = 0
        var stalledFrames = 0
        var wasAutoScrolling = false
        while !Task.isCancelled {
            if let frame = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) {
                let state = await stitcher.append(frame)
                if let thumbnail = PNGFile.downscaled(frame, maxPixels: 160) {
                    model.preview = NSImage(cgImage: thumbnail, size: .zero)
                }
                // Auto-scroll: nothing has moved for a while = bottom of page reached.
                if model.isAutoScrolling && !wasAutoScrolling { stillFrames = 0; stalledFrames = 0 }
                wasAutoScrolling = model.isAutoScrolling
                if model.isAutoScrolling {
                    stillFrames = state.height == lastHeight && !state.lostTrack ? stillFrames + 1 : 0
                    stalledFrames = state.height == lastHeight ? stalledFrames + 1 : 0
                    if stillFrames >= 8 || stalledFrames >= 24 {
                        finish(keep: true)
                        return
                    }
                }
                lastHeight = state.height
                // Synchronized auto-scroll: only scroll after the frame has been stitched.
                if model.isAutoScrolling { postScroll() }
                model.pointHeight = Int(CGFloat(state.height) / scale)
                model.lostTrack = state.lostTrack
                if state.height >= Stitcher.maxHeight {
                    finish(keep: true)
                    return
                }
            }
            try? await Task.sleep(for: .milliseconds(110))
        }
    }

    // MARK: - Auto-scroll

    /// Cursor position before auto-scroll, restored at the end.
    private var savedCursor: CGPoint?

    private func toggleAutoScroll() {
        if model.isAutoScrolling {
            model.isAutoScrolling = false
            restoreCursor()
            return
        }
        // Simulating the scroll wheel requires the Accessibility permission.
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary  // = kAXTrustedCheckOptionPrompt
        guard AXIsProcessTrustedWithOptions(options) else {
            HUD.shared.show(
                symbol: "hand.raised",
                title: "Allow Shooot to scroll for you",
                detail: String(localized: "System Settings › Privacy & Security › Accessibility"),
                duration: 5
            )
            return
        }
        model.isAutoScrolling = true
        // The scroll wheel acts under the cursor: move it to the center of the area (and restore it later).
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let mouse = NSEvent.mouseLocation
        savedCursor = CGPoint(x: mouse.x, y: primaryHeight - mouse.y)
        CGWarpMouseCursorPosition(CGPoint(x: rect.midX, y: primaryHeight - rect.midY))
    }

    private func restoreCursor() {
        if let savedCursor { CGWarpMouseCursorPosition(savedCursor) }
        savedCursor = nil
    }

    /// One scroll-wheel step at the center of the area (a quarter of its height: comfortable overlap).
    private func postScroll() {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let step = Int32(max(40, rect.height * 0.25))
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -step, wheel2: 0, wheel3: 0) else { return }
        event.location = CGPoint(x: rect.midX, y: primaryHeight - rect.midY)
        event.post(tap: .cghidEventTap)
    }

    // MARK: - End

    private func finish(keep: Bool) {
        guard loop != nil else { return }
        loop?.cancel()
        loop = nil
        if model.isAutoScrolling { restoreCursor() }
        model.isAutoScrolling = false
        keys.unregisterAll()
        frameWindow?.orderOut(nil)
        controlPanel?.orderOut(nil)

        guard keep else { return completion(nil) }
        let scale = screen.backingScaleFactor
        let screen = self.screen
        Task {
            let image = await stitcher.makeImage()
            if await stitcher.hadGap {
                HUD.shared.show(symbol: "exclamationmark.triangle", title: "Some content may be missing", detail: String(localized: "Scroll more slowly for a complete capture."))
            }
            completion(image.map { CaptureResult(image: $0, scale: scale, screen: screen, kind: .scrolling) })
        }
    }

    // MARK: - Interface

    /// AF frame around the area; lets the mouse through so scrolling works.
    private func showFrame() {
        let inset: CGFloat = 8
        let frame = rect.insetBy(dx: -inset, dy: -inset)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: ScrollingFrame(inset: inset))
        panel.orderFrontRegardless()
        frameWindow = panel
    }

    private func showControls() {
        let view = ScrollingControls(
            model: model,
            onAutoScroll: { [weak self] in self?.toggleAutoScroll() },
            onDone: { [weak self] in self?.finish(keep: true) },
            onCancel: { [weak self] in self?.finish(keep: false) }
        )
        let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
        host.sizingOptions = []
        let size = host.fittingSize
        host.frame = CGRect(origin: .zero, size: size)

        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = host

        // Below the area if possible, otherwise above, otherwise inside at the bottom.
        let visible = screen.visibleFrame
        var origin = CGPoint(x: rect.midX - size.width / 2, y: rect.minY - size.height - 4)
        if origin.y < visible.minY { origin.y = rect.maxY + 4 }
        if origin.y + size.height > visible.maxY { origin.y = rect.minY + 12 }
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
        panel.setFrameOrigin(origin)
        panel.orderFrontRegardless()
        controlPanel = panel
    }
}

// MARK: - Model and views

@Observable
private final class ScrollingModel {
    var pointHeight = 0
    var lostTrack = false
    var isAutoScrolling = false
    /// Last frame seen: preview of what is being captured.
    var preview: NSImage?
}

private struct ScrollingFrame: View {
    let inset: CGFloat

    var body: some View {
        ZStack {
            Rectangle()
                .strokeBorder(.white.opacity(0.6), lineWidth: 1)
                .padding(inset - 1)
            AFBrackets(length: 18)
                .stroke(Theme.signal, style: StrokeStyle(lineWidth: 2, lineCap: .square))
                .padding(inset - 5)
        }
        .shadow(color: .black.opacity(0.5), radius: 1.5)
    }
}

private struct ScrollingControls: View {
    let model: ScrollingModel
    let onAutoScroll: () -> Void
    let onDone: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 4, style: .continuous).fill(.white.opacity(0.06))
                if let preview = model.preview {
                    Image(nsImage: preview)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                } else {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Theme.signal)
                        .symbolEffect(.bounce, options: .repeating, isActive: true)
                }
            }
            .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.lostTrack ? "Scroll more slowly" : "Scroll to capture")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(model.lostTrack ? Theme.signal : .white)
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(verbatim: "\(model.pointHeight)")
                        .font(Theme.readout(12))
                        .contentTransition(.numericText())
                    Text(verbatim: "pt")
                        .font(Theme.readout(10, .medium))
                        .foregroundStyle(.tertiary)
                }
                .foregroundStyle(.secondary)
            }
            .frame(minWidth: 120, alignment: .leading)

            Button(action: onAutoScroll) {
                Label(model.isAutoScrolling ? "Stop" : "Auto-scroll", systemImage: model.isAutoScrolling ? "pause.fill" : "arrow.down.circle")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(model.isAutoScrolling ? Theme.signal : .white.opacity(0.85))
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.white.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .help(Text("Scrolls the content for you and stops at the end of the page."))

            Button(action: onCancel) {
                HStack(spacing: 5) {
                    Text("Cancel")
                    Text(verbatim: "esc").font(Theme.readout(10, .medium)).foregroundStyle(.white.opacity(0.4))
                }
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white.opacity(0.75))

            Button(action: onDone) {
                HStack(spacing: 5) {
                    Text("Done")
                    Text(verbatim: "↩").font(.system(size: 11, weight: .bold)).opacity(0.55)
                }
                .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(white: 0.08))
                    .padding(.horizontal, 14)
                    .frame(height: 26)
                    .background(Theme.signal, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
        .padding(16)
        .fixedSize()
    }
}
