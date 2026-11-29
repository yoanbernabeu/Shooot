import AppKit

enum ScreenPermission {
    static var isGranted: Bool { CGPreflightScreenCaptureAccess() }

    private static let requestedKey = "screenAccessRequested"

    /// Shooot already asked once (from the welcome window or a capture).
    /// macOS shows its own prompt only the first time: afterwards, System Settings is the way.
    static var hasRequested: Bool { UserDefaults.standard.bool(forKey: requestedKey) }

    static func requestIfNeeded() {
        if !isGranted { request() }
    }

    /// Shows the system prompt (the first time macOS asks for this app; silent afterwards).
    static func request() {
        UserDefaults.standard.set(true, forKey: requestedKey)
        CGRequestScreenCaptureAccess()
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
        request()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}
