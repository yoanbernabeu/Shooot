import AppKit

enum ScreenPermission {
    static var isGranted: Bool { CGPreflightScreenCaptureAccess() }

    static func requestIfNeeded() {
        if !isGranted { CGRequestScreenCaptureAccess() }
    }

    /// Checks the permission and, if missing, explains how to enable it.
    static func ensureGranted() -> Bool {
        if isGranted { return true }

        let alert = NSAlert()
        alert.messageText = String(localized: "Shooot needs access to your screen")
        alert.informativeText = String(localized: "Allow Shooot in System Settings › Privacy & Security › Screen Recording, then relaunch the app.")
        alert.addButton(withTitle: String(localized: "Open System Settings"))
        alert.addButton(withTitle: String(localized: "Later"))
        NSApp.activate()

        if alert.runModal() == .alertFirstButtonReturn {
            openSettings()
        }
        return false
    }

    static func openSettings() {
        CGRequestScreenCaptureAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}
