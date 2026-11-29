import Foundation
import Testing

@Suite struct CaptionsTests {
    private typealias Caption = StudioEdit.Caption

    /// Words spoken one after the other, 0.3 s each.
    private func words(_ text: String, from start: Double = 0, gap: Double = 0) -> [TranscriptWord] {
        text.split(separator: " ").enumerated().map { index, word in
            let t = start + Double(index) * (0.3 + gap)
            return TranscriptWord(text: String(word), start: t, end: t + 0.3)
        }
    }

    // MARK: - Segmentation

    @Test func sentencesBecomeSeparateCaptions() {
        let captions = CaptionSegmenter.captions(from: words("Here is the revenue. The red bar is the outage."))
        #expect(captions.map(\.text) == ["Here is the revenue.", "The red bar is the outage."])
        #expect(captions[0].start == 0)
        #expect(abs(captions[1].start - 1.2) < 1e-9)
    }

    @Test func pausesSplitCaptions() {
        let first = words("let me open the settings")
        let second = words("and turn this on", from: 3)
        let captions = CaptionSegmenter.captions(from: first + second)
        #expect(captions.map(\.text) == ["let me open the settings", "and turn this on"])
    }

    @Test func longSpeechStaysWithinTwoLines() {
        let text = Array(repeating: "lorem ipsum dolor sit amet consectetur", count: 6).joined(separator: " ")
        let captions = CaptionSegmenter.captions(from: words(text))
        #expect(captions.count > 1)
        for caption in captions {
            #expect(caption.text.count <= 84)
            #expect(CaptionText.lines(caption.text).count <= 2)
        }
        // Nothing lost, nothing overlapping.
        #expect(captions.map(\.text).joined(separator: " ") == text)
        for (a, b) in zip(captions, captions.dropFirst()) { #expect(a.end <= b.start + 1e-9) }
    }

    @Test func commasSplitOnlyLongCaptions() {
        let short = CaptionSegmenter.captions(from: words("First, we open it"))
        #expect(short.count == 1)
        let long = CaptionSegmenter.captions(from: words("When the payment provider failed this morning, every checkout stopped"))
        #expect(long.map(\.text) == ["When the payment provider failed this morning,", "every checkout stopped"])
    }

    @Test func shortCaptionsLingerWithoutOverlapping() {
        let captions = CaptionSegmenter.captions(from: [
            TranscriptWord(text: "Okay.", start: 1, end: 1.2),
            TranscriptWord(text: "Next.", start: 1.6, end: 1.9),
            TranscriptWord(text: "Done.", start: 5, end: 5.3),
        ])
        #expect(captions.count == 3)
        #expect(captions[0].end == 1.6)
        #expect(captions[2].end == 6)
    }

    @Test func emptyWordsAreSkipped() {
        let captions = CaptionSegmenter.captions(from: [TranscriptWord(text: "  ", start: 0, end: 1)])
        #expect(captions.isEmpty)
    }

    // MARK: - Lines

    @Test func linesBalanceLongCaptions() {
        #expect(CaptionText.lines("A short one") == ["A short one"])
        let lines = CaptionText.lines("The red bar is the payment provider outage of this morning")
        #expect(lines.count == 2)
        #expect(lines.allSatisfy { $0.count <= 42 })
        #expect(abs(lines[0].count - lines[1].count) < 12)
        #expect(CaptionText.lines("   ").isEmpty)
    }

    // MARK: - Timing

    @Test func activeCaptionFadesAtItsEdges() {
        let captions = [
            Caption(start: 1, end: 2, text: "One"),
            Caption(start: 2, end: 3, text: "Two"),
            Caption(start: 5, end: 6, text: "Three"),
        ]
        #expect(CaptionTiming.state(at: 0.5, in: captions) == nil)
        #expect(CaptionTiming.state(at: 1.5, in: captions)?.caption.text == "One")
        // Back to back: no fade between them.
        #expect(CaptionTiming.state(at: 1.99, in: captions)?.opacity == 1)
        #expect(CaptionTiming.state(at: 2.01, in: captions)?.caption.text == "Two")
        #expect(CaptionTiming.state(at: 2.01, in: captions)?.opacity == 1)
        #expect(CaptionTiming.state(at: 4, in: captions) == nil)
        let fading = CaptionTiming.state(at: 5.06, in: captions)?.opacity ?? 0
        #expect(fading > 0.4 && fading < 0.6)
    }

    // MARK: - SRT

    @Test func srtUsesOutputTimeAcrossCutsAndSpeed() {
        // Keeps 0–4 at 1×, cuts 4–6, keeps 6–10 at 2×.
        let timeline = StudioTimeline(clips: [
            StudioEdit.Clip(start: 0, end: 4),
            StudioEdit.Clip(start: 6, end: 10, speed: 2),
        ], sourceDuration: 10)
        let captions = [
            Caption(start: 1, end: 2.5, text: "Before the cut"),
            Caption(start: 4.5, end: 5.5, text: "Inside the cut"),
            Caption(start: 3, end: 7, text: "Across the cut"),
            Caption(start: 8, end: 9, text: "Sped up, and long enough to need a second line of text"),
        ]
        let srt = SRTWriter.srt(captions, timeline: timeline)
        #expect(srt == """
        1
        00:00:01,000 --> 00:00:02,500
        Before the cut

        2
        00:00:03,000 --> 00:00:04,500
        Across the cut

        3
        00:00:05,000 --> 00:00:05,500
        Sped up, and long enough to
        need a second line of text

        """)
    }

    @Test func timestampsFormatHoursAndMilliseconds() {
        #expect(SRTWriter.timestamp(0) == "00:00:00,000")
        #expect(SRTWriter.timestamp(3725.0456) == "01:02:05,046")
        #expect(SRTWriter.timestamp(-1) == "00:00:00,000")
    }

    @Test func noCaptionsGiveAnEmptyFile() {
        let timeline = StudioTimeline(clips: [StudioEdit.Clip(start: 0, end: 2)], sourceDuration: 4)
        #expect(SRTWriter.srt([Caption(start: 3, end: 4, text: "Trimmed")], timeline: timeline).isEmpty)
    }

    // MARK: - Settings

    @Test func textSettingsRoundTripAndTolerateBadData() throws {
        var edit = StudioEdit(sourceDuration: 10)
        edit.keystrokes.position = .top
        edit.keystrokes.size = .large
        edit.keystrokes.showTyping = true
        edit.keystrokes.hidden = [2, 5]
        edit.captions.size = .small
        edit.captions.locale = "fr-FR"
        edit.captions.segments = [Caption(start: 1, end: 2, text: "Bonjour")]
        edit.motionBlur = false
        let decoded = try JSONDecoder().decode(StudioEdit.self, from: edit.encoded())
        #expect(decoded == edit)

        let json = #"{"captions": {"segments": [{"start": 3, "end": 2, "text": "bad"}, {"start": 1, "end": 2}], "size": "huge"}, "keystrokes": {"hidden": [3, 3, 1]}}"#
        let tolerant = try JSONDecoder().decode(StudioEdit.self, from: Data(json.utf8))
        #expect(tolerant.captions.segments.count == 1)
        #expect(tolerant.captions.segments[0].text.isEmpty)
        #expect(tolerant.captions.size == .medium)
        #expect(tolerant.keystrokes.hidden == [1, 3])
        #expect(tolerant.motionBlur)
    }

    @Test func exportSettingsDecodeOlderFiles() throws {
        let old = try JSONDecoder().decode(StudioExportSettings.self, from: Data(#"{"format": "gif", "resolution": 720, "fps": 30}"#.utf8))
        #expect(old.format == .gif && old.resolution == .p720 && old.fps == 30)
        #expect(old.captions == .burnedIn)
        var settings = StudioExportSettings()
        settings.captions = .srt
        let decoded = try JSONDecoder().decode(StudioExportSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded == settings)
    }
}
