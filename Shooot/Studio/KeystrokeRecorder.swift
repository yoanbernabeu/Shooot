import AppKit
import Carbon.HIToolbox
import CoreGraphics

/// Records shortcuts and special keys during a video ("Show keystrokes"), for the studio's
/// keystroke overlay. Never what is typed: plain typing only becomes a span of time, and a
/// shortcut's key is named only because a modifier is held.
///
/// A listen-only event tap (it can't alter or block anything), which needs the Input
/// Monitoring permission. Password fields turn on secure input, whose keystrokes never
/// reach a listen-only tap: nothing typed there can be recorded, even by mistake.
final class KeystrokeRecorder {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var track = KeystrokeTrack()
    /// Shooot's own recording shortcuts (pressed to stop): left out of the video.
    private let ignored: Set<Shortcut>

    init() {
        let shortcuts = Preferences.shared.shortcuts
        ignored = Set([shortcuts[.recordVideo], shortcuts[.recordGIF]].compactMap { $0 })
    }

    isolated deinit {
        stop()
    }

    /// Input Monitoring granted?
    static var isAllowed: Bool { CGPreflightListenEventAccess() }

    /// Asks for Input Monitoring: the first time, macOS shows its prompt; afterwards it
    /// only lists Shooot in System Settings. Returns whether access is granted now.
    @discardableResult
    static func requestAccess() -> Bool {
        CGPreflightListenEventAccess() || CGRequestListenEventAccess()
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Starts listening. Returns false when the tap can't be created (permission missing).
    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.flagsChanged.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .tailAppendEventTap,
            options: .listenOnly,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, info in
                if let info {
                    let recorder = Unmanaged<KeystrokeRecorder>.fromOpaque(info).takeUnretainedValue()
                    // The tap's source runs on the main run loop.
                    MainActor.assumeIsolated { recorder.handle(type, event) }
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        return true
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        source = nil
    }

    /// Keystrokes in source time (`origin` = host time of the studio video's first frame).
    func keys(origin: Double) -> [RecordingEvents.Keystroke] {
        KeystrokeTrack.rebase(track.keys, origin: origin)
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS turns a slow tap off; listen-only taps are cheap, so turn it back on.
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        case .keyDown:
            let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
            let modifiers = Self.modifiers(event.flags)
            if ignored.contains(Shortcut(keyCode: UInt32(keyCode), modifiers: Self.carbon(modifiers))) { return }
            let result = KeystrokeClassifier.classify(keyCode: keyCode, modifiers: modifiers) {
                let name = Shortcut.keyName(for: UInt32(keyCode))
                return name == "?" ? nil : name
            }
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            track.add(result, at: RecordingEventRecorder.now(), isRepeat: isRepeat)
        default:
            // Modifiers alone (flagsChanged) show nothing.
            break
        }
    }

    private static func modifiers(_ flags: CGEventFlags) -> KeyModifiers {
        var modifiers: KeyModifiers = []
        if flags.contains(.maskControl) { modifiers.insert(.control) }
        if flags.contains(.maskAlternate) { modifiers.insert(.option) }
        if flags.contains(.maskShift) { modifiers.insert(.shift) }
        if flags.contains(.maskCommand) { modifiers.insert(.command) }
        return modifiers
    }

    private static func carbon(_ modifiers: KeyModifiers) -> UInt32 {
        var carbon: UInt32 = 0
        if modifiers.contains(.command) { carbon |= UInt32(cmdKey) }
        if modifiers.contains(.shift) { carbon |= UInt32(shiftKey) }
        if modifiers.contains(.option) { carbon |= UInt32(optionKey) }
        if modifiers.contains(.control) { carbon |= UInt32(controlKey) }
        return carbon
    }
}
