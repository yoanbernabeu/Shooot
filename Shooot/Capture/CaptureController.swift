import AppKit

/// Orchestrates captures: screen grab, selection, then output according to settings.
final class CaptureController {
    static let shared = CaptureController()

    private var selectionSession: AreaSelectionSession?
    private var scrollingSession: ScrollingCaptureSession?
    private var colorSession: ColorPickerSession?
    private var isBusy = false

    private let overlay = QuickAccessOverlay()
    private let pins = PinController()
    let editor = EditorController()

    private init() {
        overlay.onPin = { [pins] image, pointSize, frame in
            pins.pin(image: image, pointSize: pointSize, from: frame)
        }
        overlay.onAnnotate = { [editor] projectID, screen in
            editor.open(projectID: projectID, on: screen)
        }
    }

    // MARK: - Modes

    func captureArea() { select(purpose: .capture, mode: .area) }
    func captureWindow() { select(purpose: .capture, mode: .window) }
    func captureText() { select(purpose: .text, mode: .area) }
    func captureScrolling() { select(purpose: .scrolling, mode: .area) }
    /// All-in-one: a bar at the top of the screen to pick the mode during selection.
    func captureAllInOne() { select(purpose: .capture, mode: .area, allInOne: true) }

    func captureScreen() {
        run { snapshot in
            let mouse = NSEvent.mouseLocation
            guard let display = snapshot.displays.first(where: { NSMouseInRect(mouse, $0.screen.frame, false) })
                    ?? snapshot.displays.first
            else { return }
            self.deliver(CaptureResult(image: display.image, scale: display.scale, screen: display.screen, kind: .screen))
        }
    }

    /// Recaptures the last area, without selection.
    func retakeArea() {
        guard let area = Preferences.shared.lastArea else {
            HUD.shared.show(symbol: "rectangle.dashed", title: "No previous area yet", detail: String(localized: "Capture an area first."))
            return
        }
        run { snapshot in
            guard let display = snapshot.displays.first(where: { $0.screen.frame.intersects(area) }) else { return }
            let local = area.offsetBy(dx: -display.screen.frame.minX, dy: -display.screen.frame.minY)
                .intersection(CGRect(origin: .zero, size: display.screen.frame.size))
            if let result = AreaSelectionSession.crop(display, to: local) { self.deliver(result) }
        }
    }

    /// Self-timer: countdown, then capture.
    func captureAfterDelay(_ seconds: Int, screen: Bool) {
        guard !isBusy else { return }
        guard ScreenPermission.ensureGranted() else { return }
        HUD.shared.countdown(from: seconds) { [weak self] completed in
            guard completed, let self else { return }
            screen ? captureScreen() : captureArea()
        }
    }

    // MARK: - Flow

    /// Freezes the screens then runs `body` (guarded against multiple triggers).
    private func run(_ body: @escaping (CaptureSnapshot) -> Void) {
        guard !isBusy, selectionSession == nil, scrollingSession == nil, colorSession == nil else { return }
        guard ScreenPermission.ensureGranted() else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                let snapshot = try await ScreenCaptureService.snapshotWithFallback { windows in
                    self.selectionSession?.updateWindows(windows)
                }
                guard !snapshot.displays.isEmpty else { return }
                body(snapshot)
            } catch {
                present(error)
            }
        }
    }

    private func select(purpose: SelectionPurpose, mode: SelectionView.Mode, allInOne: Bool = false) {
        run { snapshot in
            // The controller is a singleton: the strong capture is safe.
            let session = AreaSelectionSession(snapshot: snapshot, purpose: purpose, mode: mode, allInOne: allInOne) { outcome, finalPurpose in
                self.selectionSession = nil
                self.handle(outcome, purpose: finalPurpose)
            }
            self.selectionSession = session
            session.begin()
        }
    }

    private func handle(_ outcome: SelectionOutcome, purpose: SelectionPurpose) {
        if let format = purpose.recordingFormat { return record(outcome, format: format) }
        switch outcome {
        case .cancelled:
            break

        case let .screen(display):
            deliver(CaptureResult(image: display.image, scale: display.scale, screen: display.screen, kind: .screen))

        case let .area(result, globalRect):
            switch purpose {
            case .capture:
                Preferences.shared.lastArea = globalRect
                deliver(result)
            case .text:
                recognize(result.image)
            case .scrolling:
                startScrolling(in: globalRect, screen: result.screen)
            case .recordVideo, .recordGIF:
                break // Handled by `record(_:format:)`.
            }

        case let .window(info, screen):
            Task {
                do {
                    let (image, scale) = try await ScreenCaptureService.capture(info, withShadow: Preferences.shared.windowShadow)
                    if purpose == .text {
                        recognize(image)
                    } else {
                        deliver(CaptureResult(image: image, scale: scale, screen: screen, kind: .window,
                                              appName: info.appName, windowTitle: info.window.title))
                    }
                } catch {
                    present(error)
                }
            }
        }
    }

    // MARK: - Colour picker

    /// Picks a pixel on screen and copies its colour (sRGB) in the chosen format.
    func pickColor() {
        run { snapshot in
            let session = ColorPickerSession(snapshot: snapshot, format: Preferences.shared.colorFormat) { picked in
                self.colorSession = nil
                guard let picked else { return }
                self.copyText(picked.text)
                HUD.shared.show(symbol: "eyedropper", title: "Colour copied", detail: picked.text, swatch: picked.color.cgColor, duration: 1.6)
            }
            self.colorSession = session
            session.begin()
        }
    }

    // MARK: - Recording

    /// Recording selection: same viewfinder, with area / window / screen and the format in the bar.
    func selectForRecording(_ format: RecordingFormat) {
        select(purpose: format == .gif ? .recordGIF : .recordVideo, mode: .area)
    }

    private func record(_ outcome: SelectionOutcome, format: RecordingFormat) {
        let recorder = RecordingController.shared
        switch outcome {
        case .cancelled: break
        case let .screen(display): recorder.begin(.screen(display.screen), format: format)
        case let .area(result, globalRect):
            guard let screen = result.screen else { return CameraBubble.shared.hide() }
            recorder.begin(.area(globalRect, screen: screen), format: format)
        case let .window(info, screen): recorder.begin(.window(info, screen: screen), format: format)
        }
    }

    /// Thumbnail of a finished recording.
    func showRecording(_ result: CaptureResult, fileURL: URL?, projectID: UUID, recording: RecordingInfo) {
        overlay.show(result, fileURL: fileURL, projectID: projectID, recording: recording)
    }

    // MARK: - Scrolling capture

    private func startScrolling(in rect: CGRect, screen: NSScreen?) {
        guard let screen else { return }
        guard rect.height * screen.backingScaleFactor >= CGFloat(Stitcher.minimumRows) else {
            HUD.shared.show(symbol: "arrow.down.to.line", title: "Select a taller area", detail: String(localized: "Scrolling capture needs room to follow the content."))
            return
        }
        let session = ScrollingCaptureSession(rect: rect, screen: screen) { [weak self] result in
            self?.scrollingSession = nil
            if let result { self?.deliver(result) }
        }
        scrollingSession = session
        session.start()
    }

    // MARK: - Text

    private func recognize(_ image: CGImage) {
        Task {
            let result = await TextRecognizer.recognize(in: image)
            let codeCoversArea = result.text.count < 12
            if let code = result.codes.first, codeCoversArea || result.text.isEmpty {
                copyText(code)
                let url = URL(string: code).flatMap { $0.scheme?.hasPrefix("http") == true ? $0 : nil }
                HUD.shared.show(
                    symbol: "qrcode",
                    title: "QR code copied",
                    detail: code,
                    action: url.map { url in HUD.Action(title: "Open") { NSWorkspace.shared.open(url) } },
                    duration: url == nil ? 2.4 : 5
                )
            } else if !result.text.isEmpty {
                copyText(result.text)
                let lines = result.text.split(separator: "\n").count
                let code = result.codes.first
                HUD.shared.show(
                    symbol: "text.viewfinder",
                    title: "\(lines) lines copied",
                    detail: String(result.text.prefix(120)).replacingOccurrences(of: "\n", with: " "),
                    action: code.map { code in HUD.Action(title: "Copy QR Code") { self.copyText(code) } },
                    duration: code == nil ? 2.4 : 5
                )
            } else {
                HUD.shared.show(symbol: "text.viewfinder", title: "No text found", detail: String(localized: "Try a larger area or a sharper image."))
            }
        }
    }

    private func copyText(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    // MARK: - Other actions

    /// Opens the editor on an existing PNG (density read from the file).
    func openEditor(withImageAt url: URL) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let dpi = properties?[kCGImagePropertyDPIWidth] as? CGFloat ?? 72
        editor.open(image: image, scale: max(1, dpi / 72), fileURL: url, on: NSScreen.main)
    }

    func pin(image: NSImage, pointSize: CGSize) {
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let start = CGRect(x: screen.visibleFrame.midX - 50, y: screen.visibleFrame.midY - 50, width: 100, height: 100)
        pins.pin(image: image, pointSize: pointSize, from: start)
    }

    /// Opens the last capture in the editor, bypassing the thumbnail.
    func annotateLatest() {
        guard let latest = CaptureStore.shared.items.first(where: { $0.recording == nil }) else {
            HUD.shared.show(symbol: "pencil.tip", title: "No capture yet")
            return
        }
        editor.open(projectID: latest.id)
    }

    func restoreLastThumbnail() {
        guard overlay.canRestore else {
            HUD.shared.show(symbol: "rectangle.on.rectangle", title: "No recently closed preview")
            return
        }
        overlay.restoreLast()
    }

    func revealCapturesFolder() {
        NSWorkspace.shared.open(CaptureOutput.folder)
    }

    // MARK: - Output

    /// Default style applied automatically (setting from the editor's Styles menu).
    private var autoBackground: BackgroundStyle? {
        Preferences.shared.applyDefaultStyle ? Preferences.shared.defaultStyle?.style : nil
    }

    /// Delivered image: with the default style if requested, otherwise the raw capture.
    private func styled(_ result: CaptureResult) -> CaptureResult {
        guard let background = autoBackground else { return result }
        var project = CaptureProject(id: UUID(), createdAt: .now, kind: result.kind, scale: result.scale)
        project.background = background
        let document = AnnotationDocument(image: result.image, scale: result.scale, project: project)
        guard let image = document.finalImage() else { return result }
        return CaptureResult(image: image, scale: document.outputScale, screen: result.screen, kind: result.kind,
                             appName: result.appName, windowTitle: result.windowTitle,
                             exactSize: background.exportPixelSize != nil)
    }

    private func deliver(_ result: CaptureResult) {
        var result = result
        if result.appName == nil {
            // Selection panels don't activate Shooot: the frontmost app is the user's.
            let front = NSWorkspace.shared.frontmostApplication
            if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier { result.appName = front?.localizedName }
        }
        let preferences = Preferences.shared
        if preferences.playSound { CaptureFeedback.playShutter() }

        // "Annotate before sharing" mode: nothing goes out before "Done".
        if preferences.annotateBeforeSharing {
            let projectID = CaptureStore.shared.add(result, kind: result.kind, exportURL: nil, indexText: false, background: autoBackground, pending: true)
            editor.open(projectID: projectID, on: result.screen, discardIfUnfinished: true)
            return
        }
        let output = styled(result)
        if preferences.copyToClipboard { CaptureOutput.copyToPasteboard(output) }

        let fileURL = preferences.saveToFolder ? CaptureOutput.save(output) : nil
        let projectID = CaptureStore.shared.add(result, kind: result.kind, exportURL: fileURL, background: autoBackground)

        if preferences.showOverlay {
            overlay.show(output, fileURL: fileURL, projectID: projectID)
        } else if !preferences.copyToClipboard && !preferences.saveToFolder {
            HUD.shared.show(symbol: "clock.arrow.circlepath", title: "Saved to history")
        }
    }

    private func present(_ error: Error) {
        let alert = NSAlert(error: error)
        alert.messageText = String(localized: "Capture failed")
        NSApp.activate()
        alert.runModal()
    }
}
