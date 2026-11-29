import AppKit
import Carbon.HIToolbox
import SwiftUI

/// App settings, persisted in UserDefaults.
@Observable
final class Preferences {
    static let shared = Preferences()

    @ObservationIgnored private let defaults = UserDefaults.standard

    // MARK: After a capture

    var copyToClipboard: Bool { didSet { defaults.set(copyToClipboard, forKey: "copyToClipboard") } }
    var saveToFolder: Bool { didSet { defaults.set(saveToFolder, forKey: "saveToFolder") } }
    var showOverlay: Bool { didSet { defaults.set(showOverlay, forKey: "showOverlay") } }
    var playSound: Bool { didSet { defaults.set(playSound, forKey: "playSound") } }
    var saveFolder: URL { didSet { defaults.set(saveFolder.path, forKey: "saveFolder") } }

    // MARK: Thumbnail

    var overlayPosition: OverlayPosition { didSet { defaults.set(overlayPosition.rawValue, forKey: "overlayPosition") } }
    var overlayAutoClose: AutoClose { didSet { defaults.set(overlayAutoClose.rawValue, forKey: "overlayAutoClose") } }

    // MARK: Capture

    var showMagnifier: Bool { didSet { defaults.set(showMagnifier, forKey: "showMagnifier") } }
    var windowShadow: Bool { didSet { defaults.set(windowShadow, forKey: "windowShadow") } }

    var hideDesktopIcons: Bool { didSet { defaults.set(hideDesktopIcons, forKey: "hideDesktopIcons") } }
    var showToolLabels: Bool { didSet { defaults.set(showToolLabels, forKey: "showToolLabels") } }
    /// The area stays adjustable (arrows, drag) until Return.
    var confirmSelection: Bool { didSet { defaults.set(confirmSelection, forKey: "confirmSelection") } }
    /// Text format of the colour picker (Tab cycles through formats during a pick).
    var colorFormat: ColorFormat { didSet { defaults.set(colorFormat.rawValue, forKey: "colorFormat") } }
    /// Fixed area sizes, one per line ("1280×800"), cycled with the F key.
    var areaPresets: String { didSet { defaults.set(areaPresets, forKey: "areaPresets") } }

    var areaPresetSizes: [CGSize] {
        areaPresets.split(separator: "\n").compactMap { line in
            let numbers = line.split(whereSeparator: { !$0.isNumber }).compactMap { Double($0) }
            guard numbers.count >= 2, numbers[0] >= 8, numbers[1] >= 8 else { return nil }
            return CGSize(width: numbers[0], height: numbers[1])
        }
    }
    /// Opens the editor right after the capture; nothing is copied or saved before "Done".
    var annotateBeforeSharing: Bool { didSet { defaults.set(annotateBeforeSharing, forKey: "annotateBeforeSharing") } }
    /// In "annotate before sharing" mode, automatically redacts detected personal information.
    var autoRedact: Bool { didSet { defaults.set(autoRedact, forKey: "autoRedact") } }
    /// User-specific sensitive terms and patterns (one per line; "re:" for a regular expression).
    var customSensitiveTerms: String { didSet { defaults.set(customSensitiveTerms, forKey: "customSensitiveTerms") } }
    /// Permanently applies redactions to the image stored in the history.
    var bakeRedactions: Bool { didSet { defaults.set(bakeRedactions, forKey: "bakeRedactions") } }

    /// Last captured area (global coordinates), for "Capture Previous Area".
    var lastArea: CGRect? {
        didSet { defaults.set(lastArea.map { NSStringFromRect($0) }, forKey: "lastArea") }
    }

    // MARK: Export

    var exportFormat: ExportFormat { didSet { defaults.set(exportFormat.rawValue, forKey: "exportFormat") } }
    var exportScale: ExportScale { didSet { defaults.set(exportScale.rawValue, forKey: "exportScale") } }
    /// Name template: {date}, {time}, {n} (number within the day), {kind}.
    var fileNameTemplate: String { didSet { defaults.set(fileNameTemplate, forKey: "fileNameTemplate") } }

    // MARK: History

    var historyRetention: Retention { didSet { defaults.set(historyRetention.rawValue, forKey: "historyRetention") } }
    var recognizeText: Bool { didSet { defaults.set(recognizeText, forKey: "recognizeText") } }

    // MARK: Editor (last style used)

    var lastTool: Tool { didSet { defaults.set(lastTool.rawValue, forKey: "lastTool") } }
    var lastColor: AnnotationColor { didSet { defaults.set(lastColor.rawValue, forKey: "lastColor") } }
    var lastWidth: StrokeWidth { didSet { defaults.set(lastWidth.rawValue, forKey: "lastWidth") } }
    var lastRedaction: RedactionMode { didSet { defaults.set(lastRedaction.rawValue, forKey: "lastRedaction") } }
    /// Eraser brush diameter, in points.
    var eraseBrushSize: CGFloat { didSet { defaults.set(Double(eraseBrushSize), forKey: "eraseBrushSize") } }
    /// Last full annotation style (custom color, text size, badge…).
    var lastAnnotationStyle: AnnotationStyle? {
        didSet { defaults.set(try? JSONEncoder().encode(lastAnnotationStyle), forKey: "lastAnnotationStyle") }
    }
    var lastBackground: BackgroundStyle {
        didSet { defaults.set(try? JSONEncoder().encode(lastBackground), forKey: "lastBackground") }
    }

    /// Background styles saved under a name (consistency across a series of captures).
    var savedStyles: [NamedStyle] {
        didSet { defaults.set(try? JSONEncoder().encode(savedStyles), forKey: "savedStyles") }
    }

    var defaultStyleID: UUID? {
        didSet { defaults.set(defaultStyleID?.uuidString, forKey: "defaultStyleID") }
    }
    /// Applies the default style to every new capture (background editable afterwards).
    var applyDefaultStyle: Bool { didSet { defaults.set(applyDefaultStyle, forKey: "applyDefaultStyle") } }
    var defaultStyle: NamedStyle? { savedStyles.first { $0.id == defaultStyleID } }

    /// Fixed width of exported files, in pixels (0 = original size).
    var exportWidth: Int { didSet { defaults.set(exportWidth, forKey: "exportWidth") } }

    // MARK: Recording

    /// Video frame rate: 30 or 60.
    var recordFrameRate: Int { didSet { defaults.set(recordFrameRate, forKey: "recordFrameRate") } }
    var recordCodec: VideoCodec { didSet { defaults.set(recordCodec.rawValue, forKey: "recordCodec") } }
    var recordShowCursor: Bool { didSet { defaults.set(recordShowCursor, forKey: "recordShowCursor") } }
    var recordShowClicks: Bool { didSet { defaults.set(recordShowClicks, forKey: "recordShowClicks") } }
    /// 3-2-1 before the recording starts.
    var recordCountdown: Bool { didSet { defaults.set(recordCountdown, forKey: "recordCountdown") } }
    var recordSystemAudio: Bool { didSet { defaults.set(recordSystemAudio, forKey: "recordSystemAudio") } }
    var recordMicrophone: Bool { didSet { defaults.set(recordMicrophone, forKey: "recordMicrophone") } }
    /// Chosen microphone (`uniqueID`); `nil` = the system default.
    var recordMicrophoneID: String? { didSet { defaults.set(recordMicrophoneID, forKey: "recordMicrophoneID") } }
    var gifSize: GIFSize { didSet { defaults.set(gifSize.rawValue, forKey: "gifSize") } }
    /// Camera bubble in videos (off by default; the permission is asked when it is turned on).
    var recordCamera: Bool { didSet { defaults.set(recordCamera, forKey: "recordCamera") } }
    /// Chosen camera (`uniqueID`); `nil` = the system's preferred camera.
    var recordCameraID: String? { didSet { defaults.set(recordCameraID, forKey: "recordCameraID") } }
    var cameraShape: CameraBubbleShape { didSet { defaults.set(cameraShape.rawValue, forKey: "cameraShape") } }
    var cameraSize: CameraBubbleSize { didSet { defaults.set(cameraSize.rawValue, forKey: "cameraSize") } }
    /// The live bubble shows you as in a mirror; the camera file is never mirrored.
    var cameraMirror: Bool { didSet { defaults.set(cameraMirror, forKey: "cameraMirror") } }
    /// Videos also keep a clean copy (no pointer, clicks or bubble), the camera and the
    /// pointer events, so they can be opened in the Video studio.
    var recordStudioData: Bool { didSet { defaults.set(recordStudioData, forKey: "recordStudioData") } }
    /// Shortcuts and special keys are recorded for the studio's keystroke overlay (never
    /// what is typed). Needs Input Monitoring; off by default.
    var recordShowKeys: Bool { didSet { defaults.set(recordShowKeys, forKey: "recordShowKeys") } }

    /// Shortcuts macOS refused (already taken by another app or not allowed).
    var unavailableShortcuts: Set<ShortcutAction> = []

    // MARK: Shortcuts

    var shortcuts: [ShortcutAction: Shortcut] {
        didSet {
            let encoded = shortcuts.mapValues { [Int($0.keyCode), Int($0.modifiers)] }
            defaults.set(Dictionary(uniqueKeysWithValues: encoded.map { ($0.key.rawValue, $0.value) }), forKey: "shortcuts")
            defaults.set(ShortcutAction.allCases.map(\.rawValue), forKey: "shortcutsKnownActions")
            NotificationCenter.default.post(name: .shortcutsDidChange, object: nil)
        }
    }

    static var defaultFileNameTemplate: String {
        String(localized: "Shooot {date} at {time}", comment: "Default file name template; keep the {date} and {time} tokens")
    }

    private init() {
        defaults.register(defaults: [
            "copyToClipboard": true,
            "saveToFolder": true,
            "showOverlay": true,
            "playSound": true,
            "showMagnifier": true,
            "windowShadow": true,
            "recognizeText": true,
            "showToolLabels": true,
            "bakeRedactions": true,
            "autoRedact": true,
            "recordFrameRate": 30,
            "recordShowCursor": true,
            "recordCountdown": true,
            "cameraMirror": true,
            "recordStudioData": true,
        ])
        copyToClipboard = defaults.bool(forKey: "copyToClipboard")
        saveToFolder = defaults.bool(forKey: "saveToFolder")
        showOverlay = defaults.bool(forKey: "showOverlay")
        playSound = defaults.bool(forKey: "playSound")
        showMagnifier = defaults.bool(forKey: "showMagnifier")
        windowShadow = defaults.bool(forKey: "windowShadow")

        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Shooot", isDirectory: true)
        saveFolder = defaults.string(forKey: "saveFolder").map { URL(fileURLWithPath: $0, isDirectory: true) } ?? pictures

        overlayPosition = defaults.string(forKey: "overlayPosition").flatMap(OverlayPosition.init) ?? .bottomLeft
        overlayAutoClose = defaults.string(forKey: "overlayAutoClose").flatMap(AutoClose.init) ?? .tenSeconds
        historyRetention = defaults.string(forKey: "historyRetention").flatMap(Retention.init) ?? .month
        recognizeText = defaults.bool(forKey: "recognizeText")
        hideDesktopIcons = defaults.bool(forKey: "hideDesktopIcons")
        showToolLabels = defaults.bool(forKey: "showToolLabels")
        confirmSelection = defaults.bool(forKey: "confirmSelection")
        colorFormat = defaults.string(forKey: "colorFormat").flatMap(ColorFormat.init) ?? .hex
        areaPresets = defaults.string(forKey: "areaPresets") ?? "1280×800\n1440×900\n1920×1080\n800×600"
        annotateBeforeSharing = defaults.bool(forKey: "annotateBeforeSharing")
        bakeRedactions = defaults.bool(forKey: "bakeRedactions")
        autoRedact = defaults.bool(forKey: "autoRedact")
        customSensitiveTerms = defaults.string(forKey: "customSensitiveTerms") ?? ""
        lastArea = defaults.string(forKey: "lastArea").map { NSRectFromString($0) }
        exportFormat = defaults.string(forKey: "exportFormat").flatMap(ExportFormat.init) ?? .png
        exportScale = defaults.string(forKey: "exportScale").flatMap(ExportScale.init) ?? .native
        fileNameTemplate = defaults.string(forKey: "fileNameTemplate") ?? Preferences.defaultFileNameTemplate
        lastTool = defaults.string(forKey: "lastTool").flatMap(Tool.init) ?? .arrow
        lastColor = defaults.string(forKey: "lastColor").flatMap(AnnotationColor.init) ?? .red
        lastWidth = StrokeWidth(rawValue: defaults.integer(forKey: "lastWidth")) ?? .medium
        lastRedaction = defaults.string(forKey: "lastRedaction").flatMap(RedactionMode.init) ?? .solid
        eraseBrushSize = defaults.object(forKey: "eraseBrushSize") == nil ? 24 : CGFloat(defaults.double(forKey: "eraseBrushSize"))
        defaultStyleID = defaults.string(forKey: "defaultStyleID").flatMap(UUID.init)
        applyDefaultStyle = defaults.bool(forKey: "applyDefaultStyle")
        exportWidth = defaults.integer(forKey: "exportWidth")
        recordFrameRate = defaults.integer(forKey: "recordFrameRate") == 60 ? 60 : 30
        recordCodec = defaults.string(forKey: "recordCodec").flatMap(VideoCodec.init) ?? .h264
        recordShowCursor = defaults.bool(forKey: "recordShowCursor")
        recordShowClicks = defaults.bool(forKey: "recordShowClicks")
        recordCountdown = defaults.bool(forKey: "recordCountdown")
        recordSystemAudio = defaults.bool(forKey: "recordSystemAudio")
        recordMicrophone = defaults.bool(forKey: "recordMicrophone")
        recordMicrophoneID = defaults.string(forKey: "recordMicrophoneID")
        gifSize = GIFSize(rawValue: defaults.integer(forKey: "gifSize")) ?? .medium
        recordCamera = defaults.bool(forKey: "recordCamera")
        recordCameraID = defaults.string(forKey: "recordCameraID")
        cameraShape = defaults.string(forKey: "cameraShape").flatMap(CameraBubbleShape.init) ?? .circle
        cameraSize = defaults.string(forKey: "cameraSize").flatMap(CameraBubbleSize.init) ?? .medium
        cameraMirror = defaults.bool(forKey: "cameraMirror")
        recordStudioData = defaults.bool(forKey: "recordStudioData")
        recordShowKeys = defaults.bool(forKey: "recordShowKeys")
        lastAnnotationStyle = defaults.data(forKey: "lastAnnotationStyle").flatMap { try? JSONDecoder().decode(AnnotationStyle.self, from: $0) }
        savedStyles = defaults.data(forKey: "savedStyles").flatMap { try? JSONDecoder().decode([NamedStyle].self, from: $0) } ?? []
        lastBackground = defaults.data(forKey: "lastBackground").flatMap { try? JSONDecoder().decode(BackgroundStyle.self, from: $0) } ?? BackgroundStyle()

        if let stored = defaults.dictionary(forKey: "shortcuts") as? [String: [Int]] {
            var map: [ShortcutAction: Shortcut] = [:]
            for (key, value) in stored {
                if let action = ShortcutAction(rawValue: key), value.count == 2 {
                    map[action] = Shortcut(keyCode: UInt32(value[0]), modifiers: UInt32(value[1]))
                }
            }
            // Actions added since the last save get their default shortcut
            // (a shortcut removed on purpose stays removed).
            // Settings older than this list: every action existed except the all-in-one.
            let known = Set(defaults.stringArray(forKey: "shortcutsKnownActions")
                ?? ShortcutAction.allCases.filter { $0 != .allInOne }.map(\.rawValue))
            for action in ShortcutAction.allCases where !known.contains(action.rawValue) && map[action] == nil {
                if let shortcut = ShortcutAction.defaults[action], !map.values.contains(shortcut) { map[action] = shortcut }
            }
            shortcuts = map
            defaults.set(ShortcutAction.allCases.map(\.rawValue), forKey: "shortcutsKnownActions")
        } else {
            shortcuts = ShortcutAction.defaults
        }
    }
}

extension Notification.Name {
    static let shortcutsDidChange = Notification.Name("ShoootShortcutsDidChange")
    /// `object`: `true` when shortcut recording starts, `false` when it ends.
    static let shortcutRecordingDidChange = Notification.Name("ShoootShortcutRecordingDidChange")
}

enum OverlayPosition: String, CaseIterable, Identifiable {
    case bottomLeft, bottomRight
    var id: String { rawValue }
    var label: LocalizedStringKey {
        switch self {
        case .bottomLeft: "Bottom left"
        case .bottomRight: "Bottom right"
        }
    }
}

enum AutoClose: String, CaseIterable, Identifiable {
    case never, fiveSeconds, tenSeconds, twentySeconds
    var id: String { rawValue }
    var seconds: Double? {
        switch self {
        case .never: nil
        case .fiveSeconds: 5
        case .tenSeconds: 10
        case .twentySeconds: 20
        }
    }
    var label: LocalizedStringKey {
        switch self {
        case .never: "Never"
        case .fiveSeconds: "After 5 seconds"
        case .tenSeconds: "After 10 seconds"
        case .twentySeconds: "After 20 seconds"
        }
    }
}

nonisolated enum ExportFormat: String, CaseIterable, Identifiable {
    case png, jpeg
    var id: String { rawValue }
    var fileExtension: String { self == .png ? "png" : "jpg" }
    var label: String { self == .png ? "PNG" : "JPEG" }
}

enum ExportScale: String, CaseIterable, Identifiable {
    /// Screen resolution (2x on Retina).
    case native
    /// Size in points (1x): files 4 times smaller.
    case standard
    var id: String { rawValue }
    var label: LocalizedStringKey {
        switch self {
        case .native: "Full resolution (Retina)"
        case .standard: "Standard (1x)"
        }
    }
}

enum Retention: String, CaseIterable, Identifiable {
    case week, month, forever
    var id: String { rawValue }
    var days: Int? {
        switch self {
        case .week: 7
        case .month: 30
        case .forever: nil
        }
    }
    var label: LocalizedStringKey {
        switch self {
        case .week: "1 week"
        case .month: "1 month"
        case .forever: "Forever"
        }
    }
}

// MARK: - Shortcuts

enum ShortcutAction: String, CaseIterable, Identifiable {
    case allInOne, captureArea, captureScreen, captureWindow, captureScrolling, captureText, pickColor, retakeArea, annotateLatest, openHistory
    case recordVideo, recordGIF

    var id: String { rawValue }

    var label: LocalizedStringKey {
        switch self {
        case .allInOne: "All-in-one"
        case .captureArea: "Capture area"
        case .captureScreen: "Capture screen"
        case .captureWindow: "Capture window"
        case .captureScrolling: "Scrolling capture"
        case .captureText: "Capture text"
        case .pickColor: "Pick colour"
        case .retakeArea: "Capture previous area"
        case .annotateLatest: "Annotate latest capture"
        case .openHistory: "Open history"
        case .recordVideo: "Record video"
        case .recordGIF: "Record GIF"
        }
    }

    static var defaults: [ShortcutAction: Shortcut] {
        let commandShift = UInt32(cmdKey | shiftKey)
        return [
            .allInOne: Shortcut(keyCode: UInt32(kVK_ANSI_2), modifiers: commandShift | UInt32(controlKey)),
            .captureScreen: Shortcut(keyCode: UInt32(kVK_ANSI_1), modifiers: commandShift),
            .captureArea: Shortcut(keyCode: UInt32(kVK_ANSI_2), modifiers: commandShift),
            .captureWindow: Shortcut(keyCode: UInt32(kVK_ANSI_6), modifiers: commandShift),
            .captureScrolling: Shortcut(keyCode: UInt32(kVK_ANSI_7), modifiers: commandShift),
            .captureText: Shortcut(keyCode: UInt32(kVK_ANSI_8), modifiers: commandShift),
            // ⌃⇧⌘C: "C" for colour, in the ⌃⇧⌘ family of the all-in-one; ⇧⌘C belongs to apps.
            .pickColor: Shortcut(keyCode: UInt32(kVK_ANSI_C), modifiers: commandShift | UInt32(controlKey)),
            .retakeArea: Shortcut(keyCode: UInt32(kVK_ANSI_9), modifiers: commandShift),
            .openHistory: Shortcut(keyCode: UInt32(kVK_ANSI_0), modifiers: commandShift),
            // Next to macOS's own ⇧⌘5 recording toolbar; G for GIF.
            .recordVideo: Shortcut(keyCode: UInt32(kVK_ANSI_5), modifiers: commandShift | UInt32(controlKey)),
            .recordGIF: Shortcut(keyCode: UInt32(kVK_ANSI_G), modifiers: commandShift | UInt32(controlKey)),
        ]
    }
}

/// Global shortcut: physical key code + Carbon modifiers.
struct Shortcut: Equatable, Hashable {
    var keyCode: UInt32
    var modifiers: UInt32

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var carbon: UInt32 = 0
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
        if flags.contains(.option) { carbon |= UInt32(optionKey) }
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        // A global shortcut requires at least ⌘, ⌥ or ⌃, except function keys (F1–F20),
        // which type no character and can stand alone.
        let isFunctionKey = Self.functionKeys[Int(event.keyCode)] != nil
        guard isFunctionKey || carbon & UInt32(cmdKey | optionKey | controlKey) != 0 else { return nil }
        keyCode = UInt32(event.keyCode)
        modifiers = carbon
    }

    /// Symbols in macOS order: ⌃⌥⇧⌘ then the key, according to the keyboard layout.
    /// Shortcut spelled out ("Shift + Command + 2"), for those who don't read ⇧⌘.
    var spelled: String {
        var words: [String] = []
        if modifiers & UInt32(controlKey) != 0 { words.append(String(localized: "Control")) }
        if modifiers & UInt32(optionKey) != 0 { words.append(String(localized: "Option")) }
        if modifiers & UInt32(shiftKey) != 0 { words.append(String(localized: "Shift")) }
        if modifiers & UInt32(cmdKey) != 0 { words.append(String(localized: "Command")) }
        words.append(Self.keyName(for: keyCode))
        return words.joined(separator: " + ")
    }

    var display: String {
        var symbols = ""
        if modifiers & UInt32(controlKey) != 0 { symbols += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { symbols += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { symbols += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { symbols += "⌘" }
        return symbols + Self.keyName(for: keyCode)
    }

    static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17",
        kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    ]

    static func keyName(for keyCode: UInt32) -> String {
        let special: [Int: String] = [
            kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_Escape: "⎋",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        ]
        if let name = special[Int(keyCode)] ?? functionKeys[Int(keyCode)] { return name }

        // Top-row digits are shown as digits, whatever the layout.
        let digits: [Int: String] = [
            kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3", kVK_ANSI_4: "4",
            kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
        ]
        if let digit = digits[Int(keyCode)] { return digit }

        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return "?" }
        let layoutData = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var deadKeyState: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = layoutData.withUnsafeBytes { raw -> OSStatus in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return -1 }
            return UCKeyTranslate(
                layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeyState, characters.count, &length, &characters
            )
        }
        guard status == noErr, length > 0 else { return "?" }
        return String(utf16CodeUnits: characters, count: length).uppercased()
    }
}

extension Shortcut {
    /// SwiftUI equivalent, to show the shortcut in menus.
    var keyEquivalent: KeyEquivalent? {
        let name = Self.keyName(for: keyCode)
        guard name.count == 1, let character = name.lowercased().first else { return nil }
        return KeyEquivalent(character)
    }

    var eventModifiers: SwiftUI.EventModifiers {
        var result: SwiftUI.EventModifiers = []
        if modifiers & UInt32(cmdKey) != 0 { result.insert(.command) }
        if modifiers & UInt32(shiftKey) != 0 { result.insert(.shift) }
        if modifiers & UInt32(optionKey) != 0 { result.insert(.option) }
        if modifiers & UInt32(controlKey) != 0 { result.insert(.control) }
        return result
    }
}
