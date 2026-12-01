import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let hotkeys = HotkeyCenter()

    func applicationDidFinishLaunching(_ notification: Notification) {
        CaptureOutput.clearDraggedFiles()
        registerShortcuts()
        NotificationCenter.default.addObserver(forName: .shortcutsDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.registerShortcuts() }
        }
        // While a shortcut is being recorded, release the global hotkeys
        // so the key combination reaches the recorder.
        NotificationCenter.default.addObserver(forName: .shortcutRecordingDidChange, object: nil, queue: .main) { [weak self] note in
            let recording = note.object as? Bool ?? false
            MainActor.assumeIsolated {
                if recording { self?.hotkeys.unregisterAll() } else { self?.registerShortcuts() }
            }
        }

        // Loads the library (and purges expired captures) right at launch.
        _ = CaptureStore.shared
        ScreenCaptureService.warmUp()
        RecordingController.removeStaleTemporaryFiles()

        if WelcomeWindowController.shared.shouldShowOnLaunch || !ScreenPermission.isGranted {
            WelcomeWindowController.shared.show()
        }

        #if DEBUG
        // Development: `SHOOOT_OPEN_EDITOR=/path/image.png` opens the editor at launch,
        // `SHOOOT_OPEN=history` opens the history.
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["SHOOOT_OPEN_EDITOR"] {
            CaptureController.shared.openEditor(withImageAt: URL(fileURLWithPath: path))
        }
        // `SHOOOT_OPEN_PROJECT=<uuid>` opens a library capture in the editor, annotations included.
        if let raw = environment["SHOOOT_OPEN_PROJECT"], let id = UUID(uuidString: raw) {
            CaptureController.shared.editor.open(projectID: id)
        }
        // `SHOOOT_OPEN_STUDIO=<uuid>` opens a library recording in the Video studio.
        if let raw = environment["SHOOOT_OPEN_STUDIO"], let id = UUID(uuidString: raw) {
            StudioController.shared.open(projectID: id)
        }
        if environment["SHOOOT_OPEN"] == "history" {
            HistoryWindowController.shared.show()
        }
        #endif
    }

    private func registerShortcuts() {
        hotkeys.unregisterAll()
        let controller = CaptureController.shared
        var unavailable: Set<ShortcutAction> = []
        for (action, shortcut) in Preferences.shared.shortcuts {
            let registered = hotkeys.register(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers) {
                switch action {
                case .allInOne: controller.captureAllInOne()
                case .captureArea: controller.captureArea()
                case .captureScreen: controller.captureScreen()
                case .captureWindow: controller.captureWindow()
                case .captureScrolling: controller.captureScrolling()
                case .captureText: controller.captureText()
                case .pickColor: controller.pickColor()
                case .retakeArea: controller.retakeArea()
                case .annotateLatest: controller.annotateLatest()
                case .openHistory: HistoryWindowController.shared.show()
                case .recordVideo: RecordingController.shared.toggle(.mp4)
                case .recordGIF: RecordingController.shared.toggle(.gif)
                }
            }
            if !registered { unavailable.insert(action) }
        }
        Preferences.shared.unavailableShortcuts = unavailable
    }

    /// Quitting during a recording: finish and save it first. Open Video studios save their
    /// edits and drop their exports (windows aren't closed by `terminate`).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        var pending = 0
        var deferred = false
        let finished = {
            pending -= 1
            if pending == 0, deferred { NSApp.reply(toApplicationShouldTerminate: true) }
        }
        if RecordingController.shared.finishBeforeQuit(finished) { pending += 1 }
        if StudioController.shared.prepareForQuit(finished) { pending += 1 }
        guard pending > 0 else { return .terminateNow }
        deferred = true
        return .terminateLater
    }

    /// Relaunching the app while it is already running (double-click in Finder, `open`…)
    /// reopens the welcome window: useful when the icon is hidden by the notch. With a
    /// Video studio open but out of sight (app hidden, window minimised), the Dock
    /// icon brings the studio back instead.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag, StudioController.shared.showOpenStudios() { return false }
        WelcomeWindowController.shared.show()
        return false
    }
}
