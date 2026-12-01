import AppKit
import SwiftUI

/// Manages the stack of thumbnails shown after each capture, at the bottom left of the relevant screen.
final class QuickAccessOverlay {
    private static let maxCards = 5
    /// Visible gap between two cards.
    private static let stackGap: CGFloat = 10
    /// Distance between the card and the screen edges.
    private static let edgeInset: CGFloat = 16

    var onPin: ((NSImage, CGSize, CGRect) -> Void)?
    var onAnnotate: ((UUID, NSScreen) -> Void)?

    private var cards: [OverlayCard] = []
    /// Recently closed thumbnails, for "Reopen Last Thumbnail".
    private var recentlyClosed: [(result: CaptureResult, fileURL: URL?, projectID: UUID, recording: RecordingInfo?)] = []

    var canRestore: Bool {
        let existing = Set(CaptureStore.shared.items.map(\.id))
        return recentlyClosed.contains { existing.contains($0.projectID) }
    }

    func restoreLast() {
        let existing = Set(CaptureStore.shared.items.map(\.id))
        recentlyClosed.removeAll { !existing.contains($0.projectID) }
        guard let last = recentlyClosed.popLast() else { return }
        show(last.result, fileURL: last.fileURL, projectID: last.projectID, recording: last.recording)
    }

    func show(_ capture: CaptureResult, fileURL: URL?, projectID: UUID, recording: RecordingInfo? = nil) {
        let screen = capture.screen ?? NSScreen.main ?? NSScreen.screens[0]
        let model = OverlayCardModel(capture: capture, fileURL: fileURL, projectID: projectID, recording: recording)
        // Hint for the first three captures, and again after a week without a capture.
        let defaults = UserDefaults.standard
        let shown = defaults.integer(forKey: "overlayHintCount")
        let last = defaults.object(forKey: "lastCaptureDate") as? Date ?? .distantPast
        if recording == nil, shown < 3 || Date.now.timeIntervalSince(last) > 7 * 86_400 {
            model.showsHint = true
            defaults.set(shown + 1, forKey: "overlayHintCount")
        }
        defaults.set(Date.now, forKey: "lastCaptureDate")
        let card = OverlayCard(model: model, screen: screen)

        card.hostingView.rootView = OverlayCardView(
            model: model,
            thumbnailSize: card.thumbnailSize,
            actions: makeActions(for: card)
        )
        card.hostingView.onSwipe = { [weak self, weak card] delta, phase in
            guard let self, let card else { return }
            handleSwipe(card, delta: delta, phase: phase)
        }
        let actions = makeActions(for: card)
        card.hostingView.onKey = { event in
            let command = event.modifierFlags.contains(.command)
            switch (Int(event.keyCode), event.charactersIgnoringModifiers?.lowercased()) {
            case (36, _), (76, _):                               // Return: annotate (recordings: play)
                recording == nil ? actions.annotate() : actions.open()
            case (_, "c") where command: actions.copy()          // ⌘C
            case (_, "s") where command: actions.saveAs()        // ⌘S: save as
            case (53, _): actions.close()                        // Escape
            case (51, _), (117, _): actions.delete()             // Delete
            case (_, "p") where command: actions.pin()           // ⌘P: pin
            case (_, "f") where command: actions.reveal()        // ⌘F: show in Finder
            default: return false
            }
            return true
        }

        cards.append(card)
        if cards.count > Self.maxCards, let oldest = cards.first {
            dismiss(oldest)
        }

        // Entrance: slides in from the left edge.
        let target = targetFrames(on: screen)[card.id] ?? card.panel.frame
        // Entrance: slides in from the edge (plain fade with "Reduce motion").
        card.panel.setFrame(Motion.reduced ? target : target.offsetBy(dx: edgeSign * target.width, dy: 0), display: false)
        Motion.announce(recording == nil ? String(localized: "Capture ready. Copied to clipboard.") : String(localized: "Recording ready."))
        card.panel.alphaValue = 0
        card.panel.orderFrontRegardless()
        layout(on: screen)
        scheduleAutoDismiss(card)
    }

    // MARK: - Actions

    private func makeActions(for card: OverlayCard) -> OverlayActions {
        card.model.recording == nil ? makeImageActions(for: card) : makeRecordingActions(for: card)
    }

    private func makeImageActions(for card: OverlayCard) -> OverlayActions {
        let model = card.model
        return OverlayActions(
            saveAs: {
                let panel = NSSavePanel()
                panel.allowedContentTypes = [Preferences.shared.exportFormat == .jpeg ? .jpeg : .png]
                panel.nameFieldStringValue = model.fileURL?.lastPathComponent ?? CaptureOutput.newFileName()
                NSApp.activate()
                guard panel.runModal() == .OK, let url = panel.url else { return }
                CaptureOutput.write(CaptureResult(image: model.cgImage, scale: model.scale, screen: nil), to: url)
            },
            annotate: { [weak self, weak card] in
                guard let self, let card else { return }
                onAnnotate?(model.projectID, card.screen)
                dismiss(card)
            },
            copy: { [weak self] in
                self?.copy(model)
            },
            reveal: {
                if let url = model.fileURL {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            },
            pin: { [weak self, weak card] in
                guard let self, let card else { return }
                let frame = card.panel.frame.insetBy(dx: OverlayMetrics.margin, dy: OverlayMetrics.margin)
                onPin?(model.image, model.pointSize, frame)
                dismiss(card)
            },
            delete: { [weak self, weak card] in
                CaptureStore.shared.deleteWithUndo(model.projectID, alsoTrashing: model.fileURL)
                if let card { self?.dismiss(card) }
            },
            close: { [weak self, weak card] in
                if let card { self?.dismiss(card) }
            },
            hoverChanged: { [weak self, weak card] hovering in
                guard let self, let card else { return }
                if hovering {
                    pauseAutoDismiss(card)
                } else {
                    // When leaving the thumbnail, keyboard focus really returns to the user's app.
                    if card.panel.isKeyWindow { card.hostingView.returnFocus() }
                    scheduleAutoDismiss(card)
                }
            },
            dragProvider: {
                // The file may still be being written: in that case, drag the image.
                let size = model.fileURL.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? Int } ?? 0
                if size > 0, let url = model.fileURL, let provider = CaptureOutput.dragProvider(for: url) {
                    return provider
                }
                // No saved file (saving off, or not written yet): a copy named like one.
                let date = CaptureStore.shared.project(model.projectID)?.createdAt ?? .now
                if let url = CaptureOutput.draggedFile(model.capture, id: model.projectID, date: date),
                   let provider = CaptureOutput.dragProvider(for: url) {
                    return provider
                }
                return NSItemProvider(object: model.image)
            }
        )
    }

    /// Recordings are files: copy, drag and save carry the video or GIF itself.
    private func makeRecordingActions(for card: OverlayCard) -> OverlayActions {
        let model = card.model
        let image = makeImageActions(for: card)
        return OverlayActions(
            saveAs: {
                guard let source = model.mediaURL, let recording = model.recording else { return }
                let panel = NSSavePanel()
                panel.allowedContentTypes = [recording.format == .gif ? .gif : .mpeg4Movie]
                panel.nameFieldStringValue = model.fileURL?.lastPathComponent ?? "Shooot.\(recording.format.fileExtension)"
                NSApp.activate()
                guard panel.runModal() == .OK, let url = panel.url else { return }
                do {
                    if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
                    try FileManager.default.copyItem(at: source, to: url)
                } catch {
                    HUD.shared.show(symbol: "exclamationmark.triangle", title: "Couldn't save the recording", detail: error.localizedDescription)
                }
            },
            annotate: {},
            copy: {
                guard let url = model.mediaURL else { return }
                RecordingFiles.copy(url)
                withAnimation(.snappy) { model.didCopy = true }
                Task {
                    try? await Task.sleep(for: .seconds(1.4))
                    withAnimation(.snappy) { model.didCopy = false }
                }
            },
            reveal: {
                if let url = model.mediaURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            },
            pin: {},
            delete: image.delete,
            close: image.close,
            hoverChanged: image.hoverChanged,
            dragProvider: {
                CaptureActions.recordingDragURL(projectID: model.projectID, savedURL: model.fileURL)
                    .flatMap { CaptureOutput.dragProvider(for: $0) } ?? NSItemProvider()
            },
            open: {
                if let url = model.mediaURL { NSWorkspace.shared.open(url) }
            },
            edit: StudioController.canOpen(model.projectID) ? { [weak self, weak card] in
                StudioController.shared.open(projectID: model.projectID)
                if let card { self?.dismiss(card) }
            } : nil
        )
    }

    private func copy(_ model: OverlayCardModel) {
        // Same path as everywhere else: honors the 1x / Retina setting.
        CaptureOutput.copyToPasteboard(CaptureResult(image: model.cgImage, scale: model.scale, screen: nil))

        withAnimation(.snappy) { model.didCopy = true }
        Task {
            try? await Task.sleep(for: .seconds(1.4))
            withAnimation(.snappy) { model.didCopy = false }
        }
    }

    // MARK: - Closing

    /// -1 if thumbnails are on the left, +1 on the right: direction of entrance and exit.
    private var edgeSign: CGFloat { Preferences.shared.overlayPosition == .bottomLeft ? -1 : 1 }

    func dismiss(_ card: OverlayCard) {
        guard let index = cards.firstIndex(where: { $0.id == card.id }) else { return }
        if card.panel.isKeyWindow { card.hostingView.returnFocus() }
        cards.remove(at: index)
        let model = card.model
        recentlyClosed.append((model.capture, model.fileURL, model.projectID, model.recording))
        if recentlyClosed.count > 5 { recentlyClosed.removeFirst() }
        card.autoDismissTask?.cancel()

        let panel = card.panel
        let frame = panel.frame
        let offscreenX = Motion.reduced ? frame.minX : (edgeSign < 0
            ? card.screen.visibleFrame.minX - frame.width
            : card.screen.visibleFrame.maxX)

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.24
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().setFrame(CGRect(x: offscreenX, y: frame.minY, width: frame.width, height: frame.height), display: true)
            panel.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated { panel.orderOut(nil) }
        }
        layout(on: card.screen)
    }

    private func pauseAutoDismiss(_ card: OverlayCard) {
        card.autoDismissTask?.cancel()
        card.model.countdown = nil
    }

    private func scheduleAutoDismiss(_ card: OverlayCard) {
        card.autoDismissTask?.cancel()
        guard let delay = Preferences.shared.overlayAutoClose.seconds else {
            card.model.countdown = nil
            return
        }
        card.model.countdown = Countdown(duration: delay)
        card.autoDismissTask = Task { [weak self, weak card] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, let card, !card.model.isHovering else { return }
            dismiss(card)
        }
    }

    // MARK: - Two-finger swipe

    private func handleSwipe(_ card: OverlayCard, delta: CGFloat, phase: NSEvent.Phase) {
        guard let base = targetFrames(on: card.screen)[card.id] else { return }

        if phase.contains(.began) {
            card.swipeOffset = 0
            pauseAutoDismiss(card)
        }
        if phase.contains(.changed) || phase.contains(.began) {
            card.swipeOffset += delta
            // Free toward the screen edge, rubber-banded the other way.
            let towardEdge = card.swipeOffset * edgeSign
            let offset = towardEdge > 0 ? card.swipeOffset : card.swipeOffset * 0.25
            card.panel.setFrameOrigin(CGPoint(x: base.minX + offset, y: base.minY))
            card.panel.alphaValue = max(0.3, 1 - max(0, towardEdge) / base.width)
        }
        if phase.contains(.ended) || phase.contains(.cancelled) {
            if card.swipeOffset * edgeSign > 70 {
                dismiss(card)
            } else {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.3
                    context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
                    card.panel.animator().setFrame(base, display: true)
                    card.panel.animator().alphaValue = 1
                }
                if !card.model.isHovering { scheduleAutoDismiss(card) }
            }
            card.swipeOffset = 0
        }
    }

    // MARK: - Layout

    /// Newest at the bottom, earlier ones stacked above.
    private func targetFrames(on screen: NSScreen) -> [UUID: CGRect] {
        // Panels extend `margin` beyond the visible card (transparent area for the shadow).
        let visible = screen.visibleFrame
        let margin = OverlayMetrics.margin
        var y = visible.minY + Self.edgeInset - margin
        var frames: [UUID: CGRect] = [:]
        for card in cards.reversed() where card.screen == screen {
            let size = card.panelSize
            let x = edgeSign < 0
                ? visible.minX + Self.edgeInset - margin
                : visible.maxX - Self.edgeInset + margin - size.width
            frames[card.id] = CGRect(x: x, y: y, width: size.width, height: size.height)
            y += size.height - 2 * margin + Self.stackGap
        }
        return frames
    }

    private func layout(on screen: NSScreen) {
        let frames = targetFrames(on: screen)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.42
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
            for card in cards where card.screen == screen {
                guard let frame = frames[card.id] else { continue }
                card.panel.animator().setFrame(frame, display: true)
                card.panel.animator().alphaValue = 1
            }
        }
    }
}

// MARK: - Card

final class OverlayCard {
    let id = UUID()
    let model: OverlayCardModel
    let screen: NSScreen
    let thumbnailSize: CGSize
    let panelSize: CGSize
    let panel: OverlayPanel
    let hostingView: OverlayHostingView<OverlayCardView>
    var autoDismissTask: Task<Void, Never>?
    var swipeOffset: CGFloat = 0

    init(model: OverlayCardModel, screen: NSScreen) {
        self.model = model
        self.screen = screen
        thumbnailSize = OverlayMetrics.thumbnailSize(for: model.pointSize)
        panelSize = OverlayMetrics.panelSize(for: thumbnailSize)

        let placeholder = OverlayActions(
            saveAs: {}, annotate: {}, copy: {}, reveal: {}, pin: {}, delete: {}, close: {},
            hoverChanged: { _ in }, dragProvider: { NSItemProvider() }
        )
        hostingView = OverlayHostingView(rootView: OverlayCardView(model: model, thumbnailSize: thumbnailSize, actions: placeholder))
        hostingView.sizingOptions = []
        hostingView.frame = CGRect(origin: .zero, size: panelSize)

        panel = OverlayPanel(contentRect: CGRect(origin: .zero, size: panelSize))
        panel.contentView = hostingView
    }
}

final class OverlayPanel: NSPanel {
    init(contentRect: CGRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
}

/// SwiftUI host that accepts the first click and forwards horizontal trackpad swipes.
final class OverlayHostingView<Content: View>: NSHostingView<Content> {
    var onSwipe: ((CGFloat, NSEvent.Phase) -> Void)?
    /// Thumbnail shortcuts; returns `true` if the key was handled.
    var onKey: ((NSEvent) -> Bool)?
    private var isSwiping = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { true }

    /// App that had keyboard focus before the thumbnail was clicked.
    private var previousApp: NSRunningApplication?

    /// A click gives keyboard focus to the thumbnail (never a mere hover).
    override func mouseDown(with event: NSEvent) {
        if window?.isKeyWindow != true {
            let front = NSWorkspace.shared.frontmostApplication
            previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        }
        window?.makeKey()
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }

    /// Returns keyboard focus to the user's app (its window becomes active again).
    func returnFocus() {
        window?.makeFirstResponder(nil)
        previousApp?.activate()
        // Removing and re-adding the thumbnail strips its key window status, no matter what.
        window?.orderOut(nil)
        window?.orderFrontRegardless()
        previousApp = nil
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), onKey?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        guard event.hasPreciseScrollingDeltas, !event.phase.isEmpty else {
            super.scrollWheel(with: event)
            return
        }
        if event.phase.contains(.began) {
            isSwiping = abs(event.scrollingDeltaX) >= abs(event.scrollingDeltaY)
        }
        guard isSwiping else { return }

        // Actual finger movement, regardless of the "natural scrolling" setting.
        let fingerDelta = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
        onSwipe?(fingerDelta, event.phase)

        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            isSwiping = false
        }
    }
}
