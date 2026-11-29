import SwiftUI

@main
struct ShoootApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuContent()
        } label: {
            Image(nsImage: MenuBarIcon.image)
        }

        Settings {
            SettingsView()
        }
    }
}

private struct MenuContent: View {
    @Environment(\.openSettings) private var openSettings
    private let controller = CaptureController.shared
    private let preferences = Preferences.shared
    private let recording = RecordingController.shared

    var body: some View {
        if recording.isRecording {
            Button("Stop Recording — \(RecordingMath.formatElapsed(Double(recording.elapsedSeconds)))", systemImage: "stop.circle") {
                recording.stop()
            }
            Divider()
        }
        Button("All-in-One", systemImage: "square.grid.2x2") { controller.captureAllInOne() }
            .shortcut(preferences.shortcuts[.allInOne])
        Button("Capture Area", systemImage: "rectangle.dashed") { controller.captureArea() }
            .shortcut(preferences.shortcuts[.captureArea])
        Button("Capture Window", systemImage: "macwindow") { controller.captureWindow() }
            .shortcut(preferences.shortcuts[.captureWindow])
        Button("Capture Screen", systemImage: "display") { controller.captureScreen() }
            .shortcut(preferences.shortcuts[.captureScreen])
        Button("Scrolling Capture", systemImage: "arrow.down.to.line") { controller.captureScrolling() }
            .shortcut(preferences.shortcuts[.captureScrolling])
        Button("Capture Previous Area", systemImage: "arrow.counterclockwise") { controller.retakeArea() }
            .shortcut(preferences.shortcuts[.retakeArea])

        Divider()

        Button("Record Video", systemImage: "record.circle") { recording.toggle(.mp4) }
            .shortcut(preferences.shortcuts[.recordVideo])
            .disabled(recording.phase != .idle)
        Button("Record GIF", systemImage: "photo.stack") { recording.toggle(.gif) }
            .shortcut(preferences.shortcuts[.recordGIF])
            .disabled(recording.phase != .idle)

        Divider()

        Button("Capture Text", systemImage: "text.viewfinder") { controller.captureText() }
            .shortcut(preferences.shortcuts[.captureText])
        Button("Pick Colour", systemImage: "eyedropper") { controller.pickColor() }
            .shortcut(preferences.shortcuts[.pickColor])
        Button("Annotate Latest Capture", systemImage: "pencil.tip") { controller.annotateLatest() }
            .shortcut(preferences.shortcuts[.annotateLatest])

        Menu {
            ForEach([3, 5, 10], id: \.self) { seconds in
                Button("Area in \(seconds) s") { controller.captureAfterDelay(seconds, screen: false) }
            }
            Divider()
            ForEach([3, 5, 10], id: \.self) { seconds in
                Button("Screen in \(seconds) s") { controller.captureAfterDelay(seconds, screen: true) }
            }
        } label: {
            Label("Self-Timer", systemImage: "timer")
        }

        Divider()

        Button("History", systemImage: "clock.arrow.circlepath") { HistoryWindowController.shared.show() }
            .shortcut(preferences.shortcuts[.openHistory])
        Button("Restore Closed Preview", systemImage: "rectangle.on.rectangle") { controller.restoreLastThumbnail() }
        Button("Open Captures Folder", systemImage: "folder") { controller.revealCapturesFolder() }

        Divider()

        Button("Settings…") {
            NSApp.activate()
            openSettings()
            // Menu bar app: the Settings window would otherwise open behind the others.
            Task {
                try? await Task.sleep(for: .milliseconds(120))
                NSApp.windows
                    .first { $0.identifier?.rawValue.localizedCaseInsensitiveContains("settings") == true }?
                    .orderFrontRegardless()
            }
        }
        .keyboardShortcut(",")
        Button("Welcome Guide") { WelcomeWindowController.shared.show() }
        Button("Quit Shooot") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

private extension View {
    /// Shows in the menu the global shortcut chosen in Settings.
    @ViewBuilder
    func shortcut(_ shortcut: Shortcut?) -> some View {
        if let shortcut, let equivalent = shortcut.keyEquivalent {
            keyboardShortcut(equivalent, modifiers: shortcut.eventModifiers)
        } else {
            self
        }
    }
}
