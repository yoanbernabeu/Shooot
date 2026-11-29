import Foundation
import Testing

@Suite struct KeystrokesTests {
    private typealias Key = RecordingEvents.Keystroke

    // MARK: - Classification

    @Test func plainTypingNeverAsksForTheCharacter() {
        var asked = false
        let letter = KeystrokeClassifier.classify(keyCode: 0, modifiers: []) { asked = true; return "a" }
        let capital = KeystrokeClassifier.classify(keyCode: 0, modifiers: .shift) { asked = true; return "a" }
        let space = KeystrokeClassifier.classify(keyCode: 49, modifiers: []) { asked = true; return " " }
        #expect(letter == .typing)
        #expect(capital == .typing)
        #expect(space == .typing)
        #expect(!asked)
    }

    @Test func shortcutsUseMacOSModifierOrder() {
        let screenshot = KeystrokeClassifier.classify(keyCode: 21, modifiers: [.command, .shift]) { "4" }
        #expect(screenshot == .shortcut("⇧⌘4"))
        let all = KeystrokeClassifier.classify(keyCode: 40, modifiers: [.command, .shift, .option, .control]) { "k" }
        #expect(all == .shortcut("⌃⌥⇧⌘K"))
        let palette = KeystrokeClassifier.classify(keyCode: 40, modifiers: .command) { "k" }
        #expect(palette == .shortcut("⌘K"))
        let spotlight = KeystrokeClassifier.classify(keyCode: 49, modifiers: .command) { " " }
        #expect(spotlight == .shortcut("⌘␣"))
    }

    @Test func specialKeysAreNamed() {
        #expect(KeystrokeClassifier.classify(keyCode: 36, modifiers: []) { nil } == .special("↩"))
        #expect(KeystrokeClassifier.classify(keyCode: 53, modifiers: []) { nil } == .special("⎋"))
        #expect(KeystrokeClassifier.classify(keyCode: 48, modifiers: .shift) { nil } == .special("⇧⇥"))
        #expect(KeystrokeClassifier.classify(keyCode: 96, modifiers: []) { nil } == .special("F5"))
        #expect(KeystrokeClassifier.classify(keyCode: 123, modifiers: .command) { nil } == .shortcut("⌘←"))
        #expect(KeystrokeClassifier.classify(keyCode: 116, modifiers: []) { nil } == .special("⇞"))
    }

    @Test func unnamedShortcutKeysAreIgnored() {
        #expect(KeystrokeClassifier.classify(keyCode: 10, modifiers: .command) { nil } == .ignored)
        #expect(KeystrokeClassifier.classify(keyCode: 10, modifiers: .command) { "\u{10}" } == .ignored)
    }

    // MARK: - Track

    @Test func typingMergesIntoSpans() {
        var track = KeystrokeTrack()
        for t in [1.0, 1.3, 1.9, 2.8] { track.add(.typing, at: t, isRepeat: false) }
        track.add(.typing, at: 5, isRepeat: false)
        #expect(track.keys == [
            Key(t: 1, kind: .typing, end: 2.8),
            Key(t: 5, kind: .typing, end: 5),
        ])
    }

    @Test func correctionsStayInTypingButShowAlone() {
        var track = KeystrokeTrack()
        track.add(.typing, at: 1, isRepeat: false)
        track.add(.special("⌫"), at: 1.5, isRepeat: false)
        track.add(.special("⌫"), at: 4, isRepeat: false)
        #expect(track.keys == [
            Key(t: 1, kind: .typing, end: 1.5),
            Key(t: 4, kind: .special, label: "⌫"),
        ])
    }

    @Test func keyRepeatIsDropped() {
        var track = KeystrokeTrack()
        track.add(.special("→"), at: 1, isRepeat: false)
        track.add(.special("→"), at: 1.1, isRepeat: true)
        track.add(.shortcut("⌘Z"), at: 2, isRepeat: false)
        track.add(.shortcut("⌘Z"), at: 2.1, isRepeat: true)
        track.add(.ignored, at: 3, isRepeat: false)
        #expect(track.keys.map(\.label) == ["→", "⌘Z"])
    }

    @Test func rebaseShiftsAndClampsTypingUnderWay() {
        let keys = [
            Key(t: 9, kind: .shortcut, label: "⌘K"),
            Key(t: 9.5, kind: .typing, end: 10.5),
            Key(t: 8, kind: .typing, end: 9.2),
            Key(t: 12, kind: .special, label: "↩"),
        ]
        let rebased = KeystrokeTrack.rebase(keys, origin: 10)
        #expect(rebased == [
            Key(t: 0, kind: .typing, end: 0.5),
            Key(t: 2, kind: .special, label: "↩"),
        ])
    }

    // MARK: - Display

    @Test func shortcutsReplaceEachOther() {
        let keys = [
            Key(t: 1, kind: .shortcut, label: "⌘K"),
            Key(t: 1.5, kind: .special, label: "↩"),
            Key(t: 5, kind: .shortcut, label: "⌘S"),
        ]
        let items = KeystrokeDisplay.items(keys, showTyping: false)
        #expect(items.count == 3)
        #expect(items[0].end == 1.5)
        #expect(!items[0].fadesOut && !items[1].fadesIn)
        #expect(items[1].end == 1.5 + KeystrokeDisplay.hold)
        #expect(items[2].fadesIn)

        #expect(KeystrokeDisplay.state(at: 1.2, in: items)?.item.label == "⌘K")
        #expect(KeystrokeDisplay.state(at: 1.6, in: items)?.item.label == "↩")
        #expect(KeystrokeDisplay.state(at: 4, in: items) == nil)
        #expect(KeystrokeDisplay.state(at: 0.5, in: items) == nil)
        let fadingIn = KeystrokeDisplay.state(at: 5.06, in: items)?.opacity ?? 0
        #expect(fadingIn > 0.4 && fadingIn < 0.6)
    }

    @Test func repeatedShortcutStaysOnScreen() {
        let keys = [
            Key(t: 1, kind: .shortcut, label: "⌘Z"),
            Key(t: 1.4, kind: .shortcut, label: "⌘Z"),
            Key(t: 1.8, kind: .shortcut, label: "⌘Z"),
        ]
        let items = KeystrokeDisplay.items(keys, showTyping: false)
        #expect(items.count == 1)
        #expect(abs(items[0].end - (1.8 + KeystrokeDisplay.hold)) < 1e-9)
    }

    @Test func typingShowsOnlyWhenAskedAndHiddenKeysNever() {
        let keys = [
            Key(t: 1, kind: .typing, end: 3),
            Key(t: 4, kind: .shortcut, label: "⌘S"),
        ]
        #expect(KeystrokeDisplay.items(keys, showTyping: false).map(\.label) == ["⌘S"])
        let withTyping = KeystrokeDisplay.items(keys, showTyping: true)
        #expect(withTyping.count == 2 && withTyping[0].isTyping)
        #expect(KeystrokeDisplay.items(keys, hidden: [1], showTyping: false).isEmpty)
    }

    @Test func labelsSplitIntoKeycaps() {
        #expect(KeystrokeDisplay.caps("⇧⌘4") == ["⇧", "⌘", "4"])
        #expect(KeystrokeDisplay.caps("⌘F12") == ["⌘", "F12"])
        #expect(KeystrokeDisplay.caps("↩") == ["↩"])
        #expect(KeystrokeDisplay.caps("⇧") == ["⇧"])
    }
}
