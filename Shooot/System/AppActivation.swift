import AppKit

/// Menu bar app: it becomes a "regular" app (⌘Tab, Dock, Edit menu) while a working
/// window (editor, history, Video studio) is open.
///
/// Open windows are tracked by owner rather than counted: a close reported twice, or by
/// a window that never reported opening, can't turn the app back into an accessory while
/// another window is still open. As an accessory, a window that falls behind another app
/// can no longer be brought back from the Dock or ⌘Tab, as if it had disappeared.
enum AppActivation {
    private static var owners: Set<ObjectIdentifier> = []

    static func windowOpened(_ owner: AnyObject) {
        let (inserted, _) = owners.insert(ObjectIdentifier(owner))
        if inserted, owners.count == 1 { NSApp.setActivationPolicy(.regular) }
    }

    static func windowClosed(_ owner: AnyObject) {
        guard owners.remove(ObjectIdentifier(owner)) != nil, owners.isEmpty else { return }
        NSApp.setActivationPolicy(.accessory)
    }
}
