import Foundation

/// Maps source time (the raw recording) to output time (the edited video) over the kept
/// clips, and edits them: split, delete a range, change speed, trim.
///
/// Clips are kept sorted and never overlap; everything between them is cut. Output time
/// runs clip after clip, each one lasting `sourceDuration / speed`.
nonisolated struct StudioTimeline: Equatable, Sendable {
    typealias Clip = StudioEdit.Clip

    /// Shortest clip an edit may leave behind, in source seconds.
    static let minimumClip = 0.1

    /// Identity of the whole-recording clip standing in for an edit without clips. Stable,
    /// so the timeline rebuilt on every access still finds the clip it selected or changed.
    static let wholeRecordingClipID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))

    private(set) var clips: [Clip]
    let sourceDuration: Double

    init(clips: [Clip], sourceDuration: Double) {
        let duration = max(0, sourceDuration)
        self.sourceDuration = duration
        let bounded = clips
            .map { Clip(id: $0.id, start: max(0, $0.start), end: min(duration, $0.end), speed: $0.speed) }
            .filter { $0.end - $0.start > 1e-6 }
            .sorted { $0.start < $1.start }
        // Overlaps (hand-edited or corrupt files) are resolved in favour of the earlier clip.
        var sanitized: [Clip] = []
        for var clip in bounded {
            if let last = sanitized.last, clip.start < last.end { clip.start = last.end }
            if clip.end - clip.start > 1e-6 { sanitized.append(clip) }
        }
        self.clips = sanitized.isEmpty && clips.isEmpty && duration > 0
            ? [Clip(id: Self.wholeRecordingClipID, start: 0, end: duration)]
            : sanitized
    }

    // MARK: - Mapping

    var outputDuration: Double { clips.reduce(0) { $0 + $1.outputDuration } }

    /// Output time at which each clip starts.
    var outputStarts: [Double] {
        var starts: [Double] = []
        var cursor = 0.0
        for clip in clips {
            starts.append(cursor)
            cursor += clip.outputDuration
        }
        return starts
    }

    /// Index of the clip containing `time` (source), if it isn't cut.
    func clipIndex(atSource time: Double) -> Int? {
        clips.firstIndex { time >= $0.start && time < $0.end }
            ?? (clips.last.map { abs(time - $0.end) < 1e-9 ? clips.count - 1 : nil } ?? nil)
    }

    /// Output time showing source `time`, or nil when that moment was cut.
    func outputTime(forSource time: Double) -> Double? {
        guard let index = clipIndex(atSource: time) else { return nil }
        let clip = clips[index]
        return outputStarts[index] + (time - clip.start) / clip.speed
    }

    /// Output time showing source `time`; a cut moment maps to the start of what follows it.
    func nearestOutputTime(forSource time: Double) -> Double {
        if let output = outputTime(forSource: time) { return output }
        let starts = outputStarts
        if let next = clips.firstIndex(where: { $0.start >= time }) { return starts[next] }
        return outputDuration
    }

    /// Source time shown at output `time` (clamped to the edited video).
    func sourceTime(forOutput time: Double) -> Double {
        guard let first = clips.first, let last = clips.last else { return 0 }
        guard time > 0 else { return first.start }
        var cursor = 0.0
        for clip in clips {
            let duration = clip.outputDuration
            if time < cursor + duration { return clip.start + (time - cursor) * clip.speed }
            cursor += duration
        }
        return last.end
    }

    /// Source ranges removed from the output (cuts between clips and trimmed head/tail).
    var removedRanges: [ClosedRange<Double>] {
        var ranges: [ClosedRange<Double>] = []
        var cursor = 0.0
        for clip in clips {
            if clip.start - cursor > 1e-6 { ranges.append(cursor...clip.start) }
            cursor = clip.end
        }
        if sourceDuration - cursor > 1e-6 { ranges.append(cursor...sourceDuration) }
        return ranges
    }

    // MARK: - Editing

    /// Splits the clip under `time` in two. Returns false when there is nothing to split
    /// (cut moment, or too close to a clip edge).
    @discardableResult
    mutating func split(atSource time: Double) -> Bool {
        guard let index = clipIndex(atSource: time) else { return false }
        let clip = clips[index]
        guard time - clip.start >= Self.minimumClip, clip.end - time >= Self.minimumClip else { return false }
        clips[index].end = time
        clips.insert(Clip(start: time, end: clip.end, speed: clip.speed), at: index + 1)
        return true
    }

    /// Removes a source range from the output; clips straddling it are shortened or split.
    mutating func delete(sourceRange range: ClosedRange<Double>) {
        var result: [Clip] = []
        for clip in clips {
            if clip.end <= range.lowerBound || clip.start >= range.upperBound {
                result.append(clip)
                continue
            }
            if clip.start < range.lowerBound, range.lowerBound - clip.start >= 1e-6 {
                result.append(Clip(id: clip.id, start: clip.start, end: range.lowerBound, speed: clip.speed))
            }
            if clip.end > range.upperBound, clip.end - range.upperBound >= 1e-6 {
                // The right part keeps the identity only when there is no left part.
                let keepsID = !(clip.start < range.lowerBound)
                result.append(Clip(id: keepsID ? clip.id : UUID(), start: range.upperBound, end: clip.end, speed: clip.speed))
            }
        }
        clips = result
    }

    /// Removes one clip entirely (its range becomes a cut).
    mutating func deleteClip(id: UUID) {
        clips.removeAll { $0.id == id }
    }

    mutating func setSpeed(_ speed: Double, clipID: UUID) {
        guard speed.isFinite, speed > 0, let index = clips.firstIndex(where: { $0.id == clipID }) else { return }
        clips[index].speed = speed
    }

    /// The next preset speed after the current one (1 → 1.5 → 2 → 4 → 1).
    static func nextSpeed(after speed: Double) -> Double {
        Clip.speeds.first { $0 > speed + 1e-6 } ?? Clip.speeds[0]
    }

    /// Keeps only `start...end` of the recording (head and tail trim), clipping every clip.
    mutating func trim(start: Double, end: Double) {
        let lower = max(0, min(start, end)), upper = min(sourceDuration, max(start, end))
        clips = clips.compactMap { clip in
            let s = max(clip.start, lower), e = min(clip.end, upper)
            return e - s > 1e-6 ? Clip(id: clip.id, start: s, end: e, speed: clip.speed) : nil
        }
    }

    /// Moves one edge of a clip, within the room left by its neighbours and the recording.
    /// Dragging an edge into a cut restores that part; the clip never gets shorter than
    /// `minimumClip`.
    mutating func moveEdge(clipID: UUID, leading: Bool, to time: Double) {
        guard let index = clips.firstIndex(where: { $0.id == clipID }) else { return }
        let clip = clips[index]
        if leading {
            let lowest = index > 0 ? clips[index - 1].end : 0
            clips[index].start = min(max(time, lowest), clip.end - Self.minimumClip)
        } else {
            let highest = index + 1 < clips.count ? clips[index + 1].start : sourceDuration
            clips[index].end = max(min(time, highest), clip.start + Self.minimumClip)
        }
    }
}

/// Timecodes of the studio readouts.
nonisolated enum StudioTimecode {
    /// "0:14.20": minutes, seconds and hundredths (hours when needed).
    static func precise(_ seconds: Double) -> String {
        let hundredths = Int((max(0, seconds.isFinite ? seconds : 0) * 100 + 1e-6).rounded(.down))
        return clock(hundredths / 100) + "." + String(format: "%02d", hundredths % 100)
    }

    /// "0:14.2": one decimal, for the playhead flag.
    static func short(_ seconds: Double) -> String {
        let tenths = Int((max(0, seconds.isFinite ? seconds : 0) * 10 + 1e-6).rounded(.down))
        return clock(tenths / 10) + "." + String(tenths % 10)
    }

    /// "0:10": whole seconds, for the ruler.
    static func ruler(_ seconds: Double) -> String {
        clock(Int(max(0, seconds.isFinite ? seconds : 0).rounded()))
    }

    private static func clock(_ total: Int) -> String {
        let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }

    /// Ruler step (seconds) keeping labels at least `minimumSpacing` points apart.
    static func rulerStep(pixelsPerSecond: Double, minimumSpacing: Double = 64) -> Double {
        let steps: [Double] = [0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600]
        return steps.first { $0 * pixelsPerSecond >= minimumSpacing } ?? 1200
    }
}
