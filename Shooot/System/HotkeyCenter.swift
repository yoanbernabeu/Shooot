import AppKit
import Carbon.HIToolbox

/// Global keyboard shortcuts via the Carbon `RegisterEventHotKey` API.
/// Unlike an event tap, it requires no Accessibility permission.
final class HotkeyCenter {
    private static let signature: OSType = 0x5348_4F54 // 'SHOT'

    /// Suspended while a shortcut is being recorded in Settings.
    static var isPaused = false

    private var handlers: [UInt32: () -> Void] = [:]
    private var hotKeyRefs: [EventHotKeyRef] = []
    private var eventHandler: EventHandlerRef?
    /// Identifiers unique across all instances (several centers can coexist).
    private static var nextID: UInt32 = 1

    init() {
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), hotkeyCallback, 1, &spec, context, &eventHandler)
    }

    @discardableResult
    func register(keyCode: UInt32, modifiers: UInt32, action: @escaping () -> Void) -> Bool {
        let id = Self.nextID
        Self.nextID += 1

        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        let status = RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else {
            NSLog("Shooot: failed to register hotkey \(keyCode) (\(status))")
            return false
        }
        hotKeyRefs.append(ref)
        handlers[id] = action
        return true
    }

    isolated deinit {
        unregisterAll()
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }

    func unregisterAll() {
        hotKeyRefs.forEach { UnregisterEventHotKey($0) }
        hotKeyRefs.removeAll()
        handlers.removeAll()
    }

    /// Returns `false` if this shortcut belongs to another instance.
    fileprivate func fire(_ id: UInt32) -> Bool {
        guard let handler = handlers[id] else { return false }
        if !Self.isPaused { handler() }
        return true
    }
}

nonisolated private func hotkeyCallback(
    _ next: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }

    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )
    guard status == noErr else { return status }

    let center = Unmanaged<HotkeyCenter>.fromOpaque(userData).takeUnretainedValue()
    let id = hotKeyID.id
    let handled = MainActor.assumeIsolated { center.fire(id) }
    return handled ? noErr : OSStatus(eventNotHandledErr)
}
