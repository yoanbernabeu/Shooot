import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Opens annotation windows and keeps them alive (one per project).
final class EditorController {
    private var sessions: [EditorSession] = []

    /// Opens a library project, annotations included.
    /// `discardIfUnfinished`: “annotate before sharing” capture, deleted if closed without “Done”.
    func open(projectID: UUID, on screen: NSScreen? = nil, discardIfUnfinished: Bool = false) {
        if let existing = sessions.first(where: { $0.projectID == projectID }) {
            existing.show()
            return
        }
        guard let image = CaptureStore.shared.base(projectID),
              let project = CaptureStore.shared.project(projectID)
        else { return }
        let session = EditorSession(image: image, project: project, screen: screen)
        session.discardIfUnfinished = discardIfUnfinished
        present(session)
    }

    /// Opens a standalone image (outside the library).
    func open(image: CGImage, scale: CGFloat, fileURL: URL?, on screen: NSScreen?) {
        present(EditorSession(image: image, scale: scale, fileURL: fileURL, screen: screen))
    }

    private func present(_ session: EditorSession) {
        session.onClose = { [weak self, weak session] in
            self?.sessions.removeAll { $0 === session }
        }
        sessions.append(session)
        session.show()
    }
}

final class EditorSession: NSObject, NSWindowDelegate {
    var onClose: (() -> Void)?
    let projectID: UUID?
    var discardIfUnfinished = false

    private let document: AnnotationDocument
    private var fileURL: URL?
    private let canvas: EditorCanvasView
    private let window: NSWindow
    private var didFinish = false
    private var autoRedactTask: Task<Void, Never>?
    private var isOpen = false
    private var closeAfterRetouch = false

    convenience init(image: CGImage, project: CaptureProject, screen: NSScreen?) {
        self.init(
            document: AnnotationDocument(image: image, scale: project.scale, project: project),
            projectID: project.id,
            fileURL: CaptureStore.resolveExport(project),
            screen: screen
        )
    }

    convenience init(image: CGImage, scale: CGFloat, fileURL: URL?, screen: NSScreen?) {
        self.init(document: AnnotationDocument(image: image, scale: scale), projectID: nil, fileURL: fileURL, screen: screen)
    }

    private init(document: AnnotationDocument, projectID: UUID?, fileURL: URL?, screen: NSScreen?) {
        self.document = document
        self.projectID = projectID
        self.fileURL = fileURL
        canvas = EditorCanvasView(document: document)

        let visible = (screen ?? NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        // Large enough for the image at 100% plus the chrome, without exceeding 88% of the screen.
        let wanted = CGSize(width: document.size.width + 96, height: document.size.height + 208)
        let size = CGSize(
            width: min(max(wanted.width, 920), visible.width * 0.92),
            height: min(max(wanted.height, 560), visible.height * 0.88)
        )

        window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init()

        window.title = String(localized: "Annotate")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(srgbRed: 0.075, green: 0.075, blue: 0.08, alpha: 1)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.delegate = self
        window.setFrame(CGRect(
            x: visible.midX - size.width / 2,
            y: visible.midY - size.height / 2,
            width: size.width,
            height: size.height
        ), display: false)

        canvas.onCommand = { [weak self] command in
            switch command {
            case .copy: self?.copy()
            case .save: self?.saveAs()
            case .done: self?.done()
            case .close: self?.window.performClose(nil)
            case .share: self?.share()
            }
        }

        window.contentView = NSHostingView(rootView: EditorView(
            document: document,
            canvas: canvas,
            onCopy: { [weak self] in self?.copy() },
            onSaveAs: { [weak self] in self?.saveAs() },
            onShare: { [weak self] in self?.share() },
            onDone: { [weak self] in self?.done() }
        ))
    }

    func show() {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["SHOOOT_EDITOR_TOOL"], let tool = Tool(rawValue: raw) {
            document.tool = tool
        }
        // `SHOOOT_EDITOR_REDACT=1` runs "Hide personal info" as soon as the editor opens.
        if ProcessInfo.processInfo.environment["SHOOOT_EDITOR_REDACT"] == "1", !isOpen {
            Task { [document] in _ = await document.redactSensitiveText() }
        }
        if let raw = ProcessInfo.processInfo.environment["SHOOOT_EDITOR_BG"], let preset = BackgroundPreset(rawValue: raw) {
            var style = BackgroundStyle()
            style.preset = preset
            document.setBackground(style, recordUndo: false)
        }
        #endif
        if !isOpen {
            isOpen = true
            AppActivation.windowOpened(self)
            // “Annotate before sharing”: personal info is redacted up front (to be checked).
            if discardIfUnfinished, Preferences.shared.autoRedact {
                document.isRedacting = true
                autoRedactTask = Task { [document] in
                    let count = await document.redactSensitiveText()
                    document.isRedacting = false
                    if count > 0, !Task.isCancelled {
                        HUD.shared.show(symbol: "eye.slash", title: "\(count) areas hidden", detail: String(localized: "Check the result before sharing."))
                    }
                }
            }
        }
        NSApp.activate()
        window.orderFrontRegardless()
        window.makeKey()
        window.makeFirstResponder(canvas)
    }

    // MARK: - Actions

    private func render() -> CaptureResult? {
        // Commits the text being typed: clicking a button doesn't.
        canvas.commitText()
        document.draft = nil
        // Auto-redaction isn't finished: don't export an image that is still readable.
        guard !document.isRedacting else {
            HUD.shared.show(symbol: "eye.slash", title: "Hiding personal info…")
            return nil
        }
        // A pixel edit is still being computed: export once it lands.
        if let activity = document.retouchActivity {
            HUD.shared.show(symbol: activity.symbol, title: activity.title)
            return nil
        }
        guard let image = document.finalImage() else { return nil }
        return CaptureResult(image: image, scale: document.outputScale, screen: nil, exactSize: document.background?.exportPixelSize != nil)
    }

    private func copy() {
        guard let result = render() else { return }
        CaptureOutput.copyToPasteboard(result)
        withAnimation(.snappy) { document.didCopy = true }
        Task { [document] in
            try? await Task.sleep(for: .seconds(1.4))
            withAnimation(.snappy) { document.didCopy = false }
        }
    }

    private func saveAs() {
        guard let result = render() else { return }
        let panel = NSSavePanel()
        let jpeg = Preferences.shared.exportFormat == .jpeg
        panel.allowedContentTypes = jpeg ? [.jpeg, .png] : [.png, .jpeg]
        let base = fileURL?.deletingPathExtension().lastPathComponent ?? CaptureOutput.newFileName()
        panel.nameFieldStringValue = (base as NSString).deletingPathExtension + (jpeg ? ".jpg" : ".png")
        panel.directoryURL = fileURL?.deletingLastPathComponent() ?? Preferences.shared.saveFolder
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated {
                // The file exists before writing (for the bookmark), then we write.
                if !FileManager.default.fileExists(atPath: url.path) {
                    FileManager.default.createFile(atPath: url.path, contents: nil)
                }
                if let self, let projectID = self.projectID {
                    CaptureStore.shared.saveEdits(projectID, from: self.document, rendered: result.image, exportURL: url)
                }
                CaptureOutput.write(result, to: url, onError: Self.reportWriteError)
                // This file becomes the one “Done” will update; the capture is kept.
                self?.fileURL = url
                self?.discardIfUnfinished = false
            }
        }
    }

    /// Shares via the system menu (Messages, Mail, AirDrop…).
    private func share() {
        guard let result = render() else { return }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Shooot", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(fileURL?.deletingPathExtension().lastPathComponent ?? "Shooot")
            .appendingPathExtension("png")
        try? PNGFile.write(result.image, scale: result.scale, to: url)
        let picker = NSSharingServicePicker(items: [url])
        let anchor = CGRect(x: canvas.bounds.maxX - 260, y: canvas.bounds.maxY - 48, width: 1, height: 1)
        picker.show(relativeTo: anchor, of: canvas, preferredEdge: .minY)
    }

    /// Done: copies the final image, updates the exported file and the project.
    private func done() {
        guard let result = render() else { return }
        CaptureOutput.copyToPasteboard(result)
        // If the file was moved or deleted in the meantime, create a new one.
        if let existing = fileURL, !FileManager.default.fileExists(atPath: existing.path) {
            fileURL = nil
        }
        var saved = false
        if let fileURL {
            CaptureOutput.write(result, to: fileURL, onError: Self.reportWriteError)
            saved = true
        } else if Preferences.shared.saveToFolder {
            fileURL = CaptureOutput.save(result)
            saved = true
        }
        if let projectID {
            CaptureStore.shared.saveEdits(projectID, from: document, rendered: result.image, exportURL: fileURL)
        }
        if saved, let fileURL {
            let folder = CaptureOutput.friendlyPath(fileURL.deletingLastPathComponent())
            HUD.shared.show(
                symbol: "checkmark",
                title: "Copied and saved",
                detail: String(localized: "In \(folder)"),
                action: HUD.Action(title: "Show") { NSWorkspace.shared.activateFileViewerSelecting([fileURL]) },
                duration: 4
            )
        } else {
            HUD.shared.show(symbol: "checkmark", title: "Copied to clipboard")
        }
        didFinish = true
        window.close()
    }

    private static let reportWriteError: @MainActor @Sendable (Error) -> Void = { error in
        HUD.shared.show(symbol: "exclamationmark.triangle", title: "Couldn't save the capture", detail: error.localizedDescription)
    }

    /// A pixel edit is being computed: the window closes once it has landed, so it is saved.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard document.retouchActivity != nil else { return true }
        guard !closeAfterRetouch else { return false }
        closeAfterRetouch = true
        document.whenRetouchFinishes { [weak self] in
            guard let self else { return }
            self.closeAfterRetouch = false
            self.window.performClose(nil)
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        autoRedactTask?.cancel()
        canvas.commitText()
        ColorPanelBridge.shared.reset(owner: ObjectIdentifier(document))
        // “Annotate before sharing” closed without confirming: the capture is not kept.
        if !didFinish, discardIfUnfinished, let projectID {
            CaptureStore.shared.discard(projectID)
        } else if !didFinish, let projectID, document.hasChanges {
            // Closing without “Done” still keeps the annotations in the project.
            CaptureStore.shared.saveEdits(projectID, from: document, rendered: document.renderImage(), exportURL: nil)
        }
        if isOpen {
            isOpen = false
            AppActivation.windowClosed(self)
        }
        onClose?()
    }
}
