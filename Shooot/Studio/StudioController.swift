import AppKit
import Observation
import AVFoundation
import SwiftUI

/// Opens Video studio windows, one per project (re-focused when already open).
final class StudioController {
    static let shared = StudioController()

    private var sessions: [UUID: StudioSession] = [:]
    private var loading: Set<UUID> = []

    /// "Open the Video studio after each recording" (Settings › Recording).
    static let openAfterRecordingKey = "studioOpenAfterRecording"
    static var opensAfterRecording: Bool { UserDefaults.standard.bool(forKey: openAfterRecordingKey) }

    /// Whether a recording can be opened in the studio.
    static func canOpen(_ projectID: UUID) -> Bool {
        CaptureStore.shared.studioBundle(projectID) != nil
    }

    /// Opens the studio on a recording of the library. Recordings without studio data
    /// (GIFs, older versions) report it with a HUD.
    func open(projectID: UUID) {
        if let session = sessions[projectID] {
            session.show()
            return
        }
        guard !loading.contains(projectID) else { return }
        guard let bundle = CaptureStore.shared.studioBundle(projectID), let project = CaptureStore.shared.project(projectID) else {
            HUD.shared.show(symbol: "film", title: "This recording can't be edited", detail: String(localized: "Only videos recorded with this version of Shooot open in the Video studio."))
            return
        }
        loading.insert(projectID)
        Task { [weak self] in
            guard let self else { return }
            defer { loading.remove(projectID) }
            do {
                let document = try await Self.load(projectID: projectID, project: project, bundle: bundle)
                // Removed from the history while loading: nothing to edit any more.
                guard CaptureStore.shared.items.contains(where: { $0.id == projectID }) else { return document.close() }
                let session = StudioSession(document: document)
                session.onClose = { [weak self] in self?.sessions[projectID] = nil }
                sessions[projectID] = session
                session.show()
                watchLibrary()
            } catch {
                HUD.shared.show(symbol: "exclamationmark.triangle", title: "Couldn't open the Video studio", detail: error.localizedDescription)
            }
        }
    }

    /// Brings every open studio back to the front (Dock icon clicked while they were hidden
    /// or minimised). Returns `false` when none is open.
    func showOpenStudios() -> Bool {
        guard !sessions.isEmpty else { return false }
        for session in sessions.values { session.show() }
        return true
    }

    /// Closes the studio of a project (removed from the history).
    func close(projectID: UUID) {
        sessions[projectID]?.close()
    }

    /// Quit requested: every studio saves its pending edits now and stops its export and
    /// transcription; `done` is called once the exports have removed their temporary files
    /// and the library is written. Returns `false` when there is nothing to wait for.
    func prepareForQuit(_ done: @escaping () -> Void) -> Bool {
        guard !sessions.isEmpty else { return false }
        let exports = sessions.values.compactMap { $0.document.prepareForQuit() }
        Task {
            for export in exports { await export.value }
            // The "edited in the studio" flag must be on disk before the app goes.
            await CaptureStore.shared.waitForPendingWrites()
            done()
        }
        return true
    }

    private var isWatchingLibrary = false

    /// Closes a studio whose recording is removed from the history (its edits are saved
    /// first, while the files still exist: removal can be undone for a few seconds).
    private func watchLibrary() {
        guard !isWatchingLibrary, !sessions.isEmpty else { return }
        isWatchingLibrary = true
        withObservationTracking {
            _ = CaptureStore.shared.items
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.isWatchingLibrary = false
                self?.libraryChanged()
            }
        }
    }

    private func libraryChanged() {
        let ids = Set(CaptureStore.shared.items.map(\.id))
        for projectID in sessions.keys where !ids.contains(projectID) { close(projectID: projectID) }
        watchLibrary()
    }

    /// Reads the project's files off the main thread.
    private static func load(projectID: UUID, project: CaptureProject, bundle: StudioBundle) async throws -> StudioDocument {
        let loaded = try await Task.detached(priority: .userInitiated) { () throws -> (RecordingEvents, StudioEdit?, StudioSources, CGImage?) in
            let events = try JSONDecoder().decode(RecordingEvents.self, from: Data(contentsOf: bundle.events))
            let edit = try? StudioEdit.load(from: bundle.edit)
            let sources = try await StudioSources.load(bundle)
            let generator = AVAssetImageGenerator(asset: sources.screenAsset)
            generator.maximumSize = CGSize(width: 1280, height: 1280)
            let frame = try? await generator.image(at: CMTime(seconds: min(0.5, sources.duration / 2), preferredTimescale: 600)).image
            return (events, edit, sources, frame)
        }.value
        let (events, edit, sources, frame) = loaded
        return StudioDocument(projectID: projectID, project: project, bundle: bundle, events: events, edit: edit, sources: sources, firstFrame: frame)
    }
}

/// One studio window.
final class StudioSession: NSObject, NSWindowDelegate {
    var onClose: (() -> Void)?
    let document: StudioDocument
    private let window: NSWindow
    private var keyMonitor: Any?
    private var isOpen = false

    init(document: StudioDocument) {
        self.document = document
        let visible = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        let size = CGSize(width: min(1440, visible.width * 0.94), height: min(900, visible.height * 0.92))
        window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init()
        window.title = String(localized: "Video studio")
        window.subtitle = document.name
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(srgbRed: 0.078, green: 0.078, blue: 0.082, alpha: 1)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.minSize = CGSize(width: 980, height: 640)
        window.delegate = self
        // Empty unified toolbar: a 52 pt title bar, window buttons aligned with the header.
        window.toolbar = NSToolbar(identifier: "ShoootStudioToolbar")
        window.toolbarStyle = .unified
        window.contentView = NSHostingView(rootView: StudioView(document: document).ignoresSafeArea())
        window.setFrame(CGRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2, width: size.width, height: size.height), display: false)
    }

    func show() {
        if !isOpen {
            isOpen = true
            AppActivation.windowOpened(self)
            installKeyMonitor()
        }
        NSApp.activate()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.orderFrontRegardless()
        window.makeKey()
    }

    /// Closes the window whatever its state: an open sheet (export settings) would make
    /// `performClose` refuse.
    func close() {
        document.cancelExport()
        document.isExportSheetPresented = false
        if let sheet = window.attachedSheet { window.endSheet(sheet) }
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        document.close()
        if isOpen {
            isOpen = false
            AppActivation.windowClosed(self)
        }
        onClose?()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // An export in flight is cancelled with the window rather than left orphaned.
        document.cancelExport()
        return true
    }

    // MARK: - Keyboard

    /// Window shortcuts: Space, arrows, S, R, Z, ⌫, ⌘Z, ⇧⌘Z, ⌘+ / ⌘−, J / K / L.
    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, event.window === self.window, self.window.attachedSheet == nil,
                      !(self.window.firstResponder is NSText)
                else { return false }
                return self.handle(event)
            }
            return handled ? nil : event
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        let document = document
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let command = flags.contains(.command), shift = flags.contains(.shift)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if command {
            switch key {
            case "z": shift ? document.redo() : document.undo()
            case "=", "+": document.zoomTimeline(by: 1.5)
            case "-": document.zoomTimeline(by: 1 / 1.5)
            case "0": document.timelineZoom = 1
            case "e": document.isExportSheetPresented = true
            default: return false
            }
            return true
        }
        guard flags.subtracting([.shift, .function, .numericPad]).isEmpty else { return false }
        switch event.keyCode {
        case 49: document.togglePlay()                                       // Space
        case 123: shift ? document.skip(seconds: -1) : document.step(frames: -1) // ←
        case 124: shift ? document.skip(seconds: 1) : document.step(frames: 1)   // →
        case 51, 117: document.deleteSelection()                             // ⌫, ⌦
        case 53: document.selection = .none                                  // Esc
        default:
            switch key {
            case "s": document.splitAtPlayhead()
            case "r": document.cycleSpeed()
            case "z": document.addZoom(at: document.sourceTime)
            case "j": document.shuttle(forward: false)
            case "k": document.pause()
            case "l": document.shuttle(forward: true)
            default: return false
            }
        }
        return true
    }
}
