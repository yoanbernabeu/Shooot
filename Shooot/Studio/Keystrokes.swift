import Foundation

/// Modifier keys held during a keystroke.
nonisolated struct KeyModifiers: OptionSet, Hashable, Sendable {
    let rawValue: Int
    static let control = KeyModifiers(rawValue: 1 << 0)
    static let option = KeyModifiers(rawValue: 1 << 1)
    static let shift = KeyModifiers(rawValue: 1 << 2)
    static let command = KeyModifiers(rawValue: 1 << 3)

    /// Modifiers that turn a key into a shortcut (⇧ alone only capitalises).
    static let shortcut: KeyModifiers = [.control, .option, .command]

    /// The symbols in macOS's order (⌃⌥⇧⌘), as menus show them.
    var symbols: String {
        var result = ""
        if contains(.control) { result += "⌃" }
        if contains(.option) { result += "⌥" }
        if contains(.shift) { result += "⇧" }
        if contains(.command) { result += "⌘" }
        return result
    }
}

/// Decides what a key press shows in the video, without ever keeping what was typed.
///
/// Plain typing (no ⌃⌥⌘, printable key, ⇧ allowed) is only "typing": the character is never
/// asked for. Shortcuts are named from the keyboard layout ("⇧⌘4"), special keys by their
/// symbol ("↩", "⎋", "←", "F5").
nonisolated enum KeystrokeClassifier {
    enum Result: Equatable, Sendable {
        case typing
        case shortcut(String)
        case special(String)
        /// Nothing worth showing (a key without a name).
        case ignored
    }

    /// `character`: the key's base character in the current layout, uppercased by the
    /// caller or not; only called for shortcuts.
    static func classify(keyCode: Int, modifiers: KeyModifiers, character: () -> String?) -> Result {
        let isShortcut = !modifiers.isDisjoint(with: .shortcut)
        if let name = specialName(keyCode: keyCode) {
            if isShortcut { return .shortcut(modifiers.symbols + name) }
            return .special(modifiers.symbols + name)
        }
        if keyCode == spaceKeyCode {
            return isShortcut ? .shortcut(modifiers.symbols + spaceName) : .typing
        }
        guard isShortcut else { return .typing }
        guard let name = keyName(character()) else { return .ignored }
        return .shortcut(modifiers.symbols + name)
    }

    /// The printable name of a layout character: uppercased, trimmed, nil when unprintable.
    static func keyName(_ character: String?) -> String? {
        guard let character else { return nil }
        let trimmed = character.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        guard !trimmed.isEmpty else { return nil }
        return trimmed.uppercased()
    }

    static let spaceKeyCode = 49
    /// "Space" in a keycap, language-neutral.
    static let spaceName = "␣"

    /// Keys named by a symbol rather than a character (virtual key codes, `kVK_*`).
    static func specialName(keyCode: Int) -> String? {
        switch keyCode {
        case 36: "↩"        // Return
        case 76: "⌤"        // Keypad Enter
        case 48: "⇥"        // Tab
        case 51: "⌫"        // Delete
        case 117: "⌦"       // Forward Delete
        case 53: "⎋"        // Escape
        case 71: "⌧"        // Keypad Clear
        case 123: "←"
        case 124: "→"
        case 125: "↓"
        case 126: "↑"
        case 115: "↖"       // Home
        case 119: "↘"       // End
        case 116: "⇞"       // Page Up
        case 121: "⇟"       // Page Down
        default: functionKeys[keyCode].map { "F\($0)" }
        }
    }

    /// Virtual key code → F-key number.
    private static let functionKeys: [Int: Int] = [
        122: 1, 120: 2, 99: 3, 118: 4, 96: 5, 97: 6, 98: 7, 100: 8, 101: 9, 109: 10,
        103: 11, 111: 12, 105: 13, 107: 14, 113: 15, 106: 16, 64: 17, 79: 18, 80: 19, 90: 20,
    ]

    /// Labels of the deletion keys, which count as typing in the middle of a sentence.
    static let deletionLabels: Set<String> = ["⌫", "⌦"]
}

/// Builds `RecordingEvents.keys` as keys are pressed: plain typing merges into spans,
/// shortcuts and special keys are kept one by one (key repeat is dropped).
nonisolated struct KeystrokeTrack: Sendable {
    private(set) var keys: [RecordingEvents.Keystroke] = []

    /// Keystrokes closer than this belong to the same typing span.
    static let typingGap = 1.2

    mutating func add(_ result: KeystrokeClassifier.Result, at time: Double, isRepeat: Bool) {
        switch result {
        case .ignored:
            return
        case .typing:
            if extendTyping(at: time) { return }
            keys.append(RecordingEvents.Keystroke(t: time, kind: .typing, end: time))
        case let .special(label):
            // Corrections while typing stay part of the typing.
            if KeystrokeClassifier.deletionLabels.contains(label), extendTyping(at: time) { return }
            guard !isRepeat else { return }
            keys.append(RecordingEvents.Keystroke(t: time, kind: .special, label: label))
        case let .shortcut(label):
            guard !isRepeat else { return }
            keys.append(RecordingEvents.Keystroke(t: time, kind: .shortcut, label: label))
        }
    }

    /// Extends the last typing span when `time` is close enough to it.
    private mutating func extendTyping(at time: Double) -> Bool {
        guard let last = keys.last, last.kind == .typing, time - (last.end ?? last.t) < Self.typingGap else { return false }
        keys[keys.count - 1].end = max(last.end ?? last.t, time)
        return true
    }

    /// Shifts keystrokes from host time to source time (`origin` = host time of the studio
    /// video's first frame). Keys before it are dropped; a typing span already under way
    /// starts at 0.
    static func rebase(_ keys: [RecordingEvents.Keystroke], origin: Double) -> [RecordingEvents.Keystroke] {
        keys.compactMap { key in
            var shifted = key
            shifted.t = key.t - origin
            shifted.end = key.end.map { $0 - origin }
            if shifted.kind == .typing, let end = shifted.end {
                guard end >= 0 else { return nil }
                shifted.t = max(0, shifted.t)
                return shifted
            }
            return shifted.t >= 0 ? shifted : nil
        }
    }
}

/// When each keystroke shows in the video, and how opaque it is.
nonisolated enum KeystrokeDisplay {
    struct Item: Equatable, Sendable {
        /// Index in `RecordingEvents.keys` (the first one, for merged presses).
        var index: Int
        var start: Double
        var end: Double
        /// Empty for typing.
        var label: String
        var isTyping: Bool
        /// False when it replaces the previous item (a hard swap, no fade).
        var fadesIn = true
        /// False when the next item replaces it.
        var fadesOut = true
    }

    /// How long a shortcut stays on screen.
    static let hold = 1.5
    /// How long the typing badge lingers after the last keystroke.
    static let typingLinger = 0.6
    static let fadeIn = 0.12
    static let fadeOut = 0.22

    /// Items to show, in order and never overlapping: a new key replaces the one on screen,
    /// and the same shortcut pressed again keeps it there.
    static func items(_ keys: [RecordingEvents.Keystroke], hidden: Set<Int> = [], showTyping: Bool) -> [Item] {
        var items: [Item] = []
        for (index, key) in keys.enumerated() where !hidden.contains(index) {
            var item: Item
            switch key.kind {
            case .typing:
                guard showTyping else { continue }
                item = Item(index: index, start: key.t, end: max(key.end ?? key.t, key.t) + typingLinger, label: "", isTyping: true)
            case .shortcut, .special:
                guard !key.label.isEmpty else { continue }
                item = Item(index: index, start: key.t, end: key.t + hold, label: key.label, isTyping: false)
            }
            if var last = items.last, item.start < last.end {
                if last.label == item.label, last.isTyping == item.isTyping {
                    last.end = max(last.end, item.end)
                    items[items.count - 1] = last
                    continue
                }
                last.end = max(item.start, last.start)
                last.fadesOut = false
                item.fadesIn = false
                if last.end - last.start < 1e-6 { items.removeLast() } else { items[items.count - 1] = last }
            }
            items.append(item)
        }
        return items
    }

    /// The item on screen at `time` and its opacity.
    static func state(at time: Double, in items: [Item]) -> (item: Item, opacity: Double)? {
        // Last item starting at or before `time` (items are ordered).
        var low = 0, high = items.count
        while low < high {
            let mid = (low + high) / 2
            if items[mid].start <= time { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return nil }
        let item = items[low - 1]
        guard time < item.end else { return nil }
        var opacity = 1.0
        if item.fadesIn { opacity = min(opacity, (time - item.start) / fadeIn) }
        if item.fadesOut { opacity = min(opacity, (item.end - time) / fadeOut) }
        return (item, min(max(opacity, 0), 1))
    }

    /// A label split into keycaps: one per leading modifier, then the key ("⇧⌘4" → ⇧ ⌘ 4).
    static func caps(_ label: String) -> [String] {
        let modifiers: Set<Character> = ["⌃", "⌥", "⇧", "⌘"]
        var caps: [String] = []
        var rest = Substring(label)
        while let first = rest.first, modifiers.contains(first), rest.count > 1 {
            caps.append(String(first))
            rest = rest.dropFirst()
        }
        if !rest.isEmpty { caps.append(String(rest)) }
        return caps
    }
}
