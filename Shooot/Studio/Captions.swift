import Foundation

/// A transcribed word with its timing, in source time.
nonisolated struct TranscriptWord: Equatable, Sendable {
    var text: String
    var start: Double
    var end: Double
}

/// Turns transcribed words into readable captions: at most two lines of about 42
/// characters, cut at sentence ends, pauses, or commas once the caption is long enough.
nonisolated enum CaptionSegmenter {
    struct Rules: Sendable {
        /// Characters per line (subtitle convention).
        var lineLength = 42
        var maxLines = 2
        /// A silence this long starts a new caption.
        var pause = 0.7
        /// A caption longer than this is cut at the next word.
        var maxDuration = 6.0
        /// Shortest time a caption stays on screen, when the next one leaves room.
        var minDuration = 1.0

        var maxCharacters: Int { lineLength * maxLines }
    }

    static func captions(from words: [TranscriptWord], rules: Rules = Rules()) -> [StudioEdit.Caption] {
        var groups: [[TranscriptWord]] = []
        var current: [TranscriptWord] = []
        var length = 0

        func flush() {
            if !current.isEmpty { groups.append(current) }
            current = []
            length = 0
        }

        for word in words.sorted(by: { $0.start < $1.start }) {
            let text = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let clean = TranscriptWord(text: text, start: word.start, end: max(word.end, word.start))
            if let last = current.last, let first = current.first {
                let tooLong = length + 1 + text.count > rules.maxCharacters
                let paused = clean.start - last.end >= rules.pause
                let lasting = clean.end - first.start > rules.maxDuration && length >= rules.lineLength / 2
                if tooLong || paused || lasting { flush() }
            }
            current.append(clean)
            length += (length == 0 ? 0 : 1) + text.count
            if endsSentence(text) || (endsClause(text) && length >= rules.lineLength) { flush() }
        }
        flush()

        var captions = groups.map { group in
            StudioEdit.Caption(
                start: group[0].start,
                end: group[group.count - 1].end,
                text: group.map(\.text).joined(separator: " ")
            )
        }
        // Short captions linger a little, without running into the next one.
        for index in captions.indices {
            let next = index + 1 < captions.count ? captions[index + 1].start : .infinity
            let wanted = captions[index].start + rules.minDuration
            if captions[index].end < wanted { captions[index].end = min(wanted, next) }
            captions[index].end = max(captions[index].end, captions[index].start + 0.05)
        }
        return captions
    }

    private static func endsSentence(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"'»”)")).last else { return false }
        return ".?!…。？！".contains(last)
    }

    private static func endsClause(_ text: String) -> Bool {
        guard let last = text.last else { return false }
        return ",;:—，；：".contains(last)
    }
}

/// How a caption's text is laid out on screen.
nonisolated enum CaptionText {
    /// One line when it fits, else two lines as balanced as the words allow.
    static func lines(_ text: String, lineLength: Int = 42) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > lineLength else { return trimmed.isEmpty ? [] : [trimmed] }
        let words = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        guard words.count > 1 else { return [trimmed] }
        var best: (index: Int, score: Int)?
        for index in 1..<words.count {
            let first = words[..<index].joined(separator: " ").count
            let second = words[index...].joined(separator: " ").count
            let score = max(first, second)
            if score < best?.score ?? .max { best = (index, score) }
        }
        let split = best?.index ?? 1
        return [words[..<split].joined(separator: " "), words[split...].joined(separator: " ")]
    }
}

/// Which caption shows at a given moment, and how opaque it is.
nonisolated enum CaptionTiming {
    static let fade = 0.12
    /// Captions closer than this follow each other without fading.
    static let joinGap = 0.05

    static func state(at time: Double, in captions: [StudioEdit.Caption]) -> (caption: StudioEdit.Caption, opacity: Double)? {
        var low = 0, high = captions.count
        while low < high {
            let mid = (low + high) / 2
            if captions[mid].start <= time { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return nil }
        let index = low - 1
        let caption = captions[index]
        guard time < caption.end, !caption.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let joinedBefore = index > 0 && caption.start - captions[index - 1].end < joinGap
        let joinedAfter = index + 1 < captions.count && captions[index + 1].start - caption.end < joinGap
        var opacity = 1.0
        if !joinedBefore { opacity = min(opacity, (time - caption.start) / fade) }
        if !joinedAfter { opacity = min(opacity, (caption.end - time) / fade) }
        return (caption, min(max(opacity, 0), 1))
    }
}

/// Writes captions as a SubRip (.srt) file in output time: cuts removed, speed applied.
nonisolated enum SRTWriter {
    static func srt(_ captions: [StudioEdit.Caption], timeline: StudioTimeline) -> String {
        var blocks: [String] = []
        for caption in captions {
            let lines = CaptionText.lines(caption.text)
            guard !lines.isEmpty, let range = outputRange(start: caption.start, end: caption.end, timeline: timeline) else { continue }
            let index = blocks.count + 1
            blocks.append("\(index)\n\(timestamp(range.start)) --> \(timestamp(range.end))\n" + lines.joined(separator: "\n"))
        }
        return blocks.isEmpty ? "" : blocks.joined(separator: "\n\n") + "\n"
    }

    /// Output range showing the kept part of source `start...end`; nil when it was all cut.
    static func outputRange(start: Double, end: Double, timeline: StudioTimeline) -> (start: Double, end: Double)? {
        var first: Double?
        var last: Double?
        for (clip, outputStart) in zip(timeline.clips, timeline.outputStarts) {
            let lower = max(start, clip.start), upper = min(end, clip.end)
            guard upper - lower > 1e-3 else { continue }
            if first == nil { first = outputStart + (lower - clip.start) / clip.speed }
            last = outputStart + (upper - clip.start) / clip.speed
        }
        guard let first, let last, last - first >= 0.05 else { return nil }
        return (first, last)
    }

    /// "00:01:02,345".
    static func timestamp(_ seconds: Double) -> String {
        let milliseconds = Int((max(0, seconds) * 1000).rounded())
        let hours = milliseconds / 3_600_000
        let minutes = milliseconds / 60_000 % 60
        let secs = milliseconds / 1000 % 60
        return String(format: "%02d:%02d:%02d,%03d", hours, minutes, secs, milliseconds % 1000)
    }
}
