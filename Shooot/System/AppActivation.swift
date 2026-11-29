import AppKit

/// Menu bar app: it becomes a "regular" app (⌘Tab, Edit menu)
/// while a working window (editor, history) is open.
enum AppActivation {
    private static var openWindows = 0

    static func windowOpened() {
        openWindows += 1
        if openWindows == 1 { NSApp.setActivationPolicy(.regular) }
    }

    static func windowClosed() {
        openWindows = max(0, openWindows - 1)
        if openWindows == 0 { NSApp.setActivationPolicy(.accessory) }
    }
}
