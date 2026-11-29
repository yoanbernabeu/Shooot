import CoreGraphics
import Foundation

/// Places zooms where something happens: clicks and typing, grouped when they are close
/// in time and space, so the video frames each action instead of pumping on every click.
nonisolated enum AutoZoom {
    /// Rules for one sensitivity level.
    struct Tuning: Equatable, Sendable {
        /// Magnification of a zoom on a tight group of actions.
        var scale: Double
        /// Longest pause between two actions of the same zoom.
        var maxGap: Double
        /// Farthest an action may be from the group's centre (normalised).
        var maxDistance: Double
        /// A single isolated click is enough for a zoom.
        var zoomsOnSingleClick: Bool
        var minDuration: Double
        var maxDuration: Double

        static func `for`(_ sensitivity: StudioEdit.Sensitivity) -> Tuning {
            switch sensitivity {
            case .calm:
                Tuning(scale: 1.4, maxGap: 3.0, maxDistance: 0.32, zoomsOnSingleClick: false, minDuration: 2.4, maxDuration: 10)
            case .balanced:
                Tuning(scale: 1.8, maxGap: 2.2, maxDistance: 0.25, zoomsOnSingleClick: true, minDuration: 2.0, maxDuration: 8)
            case .lively:
                Tuning(scale: 2.2, maxGap: 1.5, maxDistance: 0.18, zoomsOnSingleClick: true, minDuration: 1.6, maxDuration: 6)
            }
        }
    }

    /// Time before the first action of a zoom, so the move is done when the click lands.
    static let leadIn = 0.8
    /// Time the zoom holds after the last action.
    static let hold = 1.4
    /// Edges of the recording that never zoom.
    static let edgeGuard = 0.5
    /// Two zooms closer than this are merged (or separated) rather than bouncing out and in.
    static let minimumGap = 0.4
    /// Scale never goes below this: a barely visible zoom only looks like a glitch.
    static let minimumScale = 1.25
    /// Margin kept around a group of actions in the zoomed view (normalised).
    static let framingMargin = 0.18
    /// How far outside the recorded content a position still counts as on it (normalised):
    /// a click on the very edge lands a hair outside after rounding.
    static let contentTolerance = 0.02

    /// The position is in the recorded content, not on another display or outside the
    /// recorded area or window.
    static func isOnContent(_ point: CGPoint) -> Bool {
        let range = -contentTolerance...(1 + contentTolerance)
        return range.contains(Double(point.x)) && range.contains(Double(point.y))
    }

    /// One thing the user did, at a normalised position.
    struct Action: Equatable, Sendable {
        var start: Double
        var end: Double
        var point: CGPoint
        var isTyping: Bool
    }

    /// Automatic zooms for a recording.
    static func segments(for events: RecordingEvents, duration: Double, sensitivity: StudioEdit.Sensitivity) -> [StudioEdit.ZoomSegment] {
        segments(for: actions(in: events), duration: duration, tuning: .for(sensitivity))
    }

    /// Clicks and typing spans, in time order. Typing is placed where the pointer (or the
    /// last click) was when it started: the text field being typed in. What happens outside
    /// the recorded content (another display, outside the area) isn't in the video: ignored.
    static func actions(in events: RecordingEvents) -> [Action] {
        let clicks = events.clicks.filter { isOnContent(CGPoint(x: $0.x, y: $0.y)) }
        var actions = clicks.map { click in
            Action(start: click.t, end: max(click.t, click.end ?? click.t), point: CGPoint(x: click.x, y: click.y), isTyping: false)
        }
        for key in events.keys where key.kind == .typing {
            let end = max(key.t, key.end ?? key.t)
            let lastClick = clicks.last { $0.t <= key.t }
            let point = lastClick.map { CGPoint(x: $0.x, y: $0.y) } ?? pointer(in: events, at: key.t)
            guard let point, isOnContent(point) else { continue }
            actions.append(Action(start: key.t, end: end, point: point, isTyping: true))
        }
        return actions.sorted { $0.start < $1.start }
    }

    /// Latest recorded pointer position at or before `time`.
    static func pointer(in events: RecordingEvents, at time: Double) -> CGPoint? {
        let samples = events.cursor
        guard !samples.isEmpty else { return nil }
        var low = 0, high = samples.count - 1
        guard samples[0].t <= time else { return CGPoint(x: samples[0].x, y: samples[0].y) }
        while low < high {
            let mid = (low + high + 1) / 2
            if samples[mid].t <= time { low = mid } else { high = mid - 1 }
        }
        return CGPoint(x: samples[low].x, y: samples[low].y)
    }

    static func segments(for actions: [Action], duration: Double, tuning: Tuning) -> [StudioEdit.ZoomSegment] {
        let earliest = edgeGuard, latest = duration - edgeGuard
        guard latest - earliest >= tuning.minDuration * 0.5 else { return [] }

        // 1. Group actions close in time and space.
        var groups: [[Action]] = []
        for action in actions where action.start >= 0 && action.start <= duration {
            if var group = groups.last,
               let last = group.last,
               action.start - max(last.end, last.start) <= tuning.maxGap,
               distance(action.point, centroid(group)) <= tuning.maxDistance,
               max(action.end, action.start) - group[0].start <= tuning.maxDuration {
                group.append(action)
                groups[groups.count - 1] = group
            } else {
                groups.append([action])
            }
        }

        // 2. One zoom per group worth framing.
        var segments: [StudioEdit.ZoomSegment] = []
        for group in groups {
            let worthIt = tuning.zoomsOnSingleClick || group.count > 1 || group.contains(where: \.isTyping)
            guard worthIt, let first = group.first else { continue }
            let lastEnd = group.map { max($0.end, $0.start) }.max() ?? first.start
            var start = first.start - leadIn
            var end = lastEnd + hold
            if end - start < tuning.minDuration {
                // Extend after the action rather than before: anticipation is already in `leadIn`.
                end = start + tuning.minDuration
            }
            if end - start > tuning.maxDuration { end = start + tuning.maxDuration }
            start = max(start, earliest)
            end = min(end, latest)
            guard end - start >= min(tuning.minDuration, 1.0) else { continue }

            let points = group.map(\.point)
            let spread = spreadExtent(points)
            // Fit every action of the group in the zoomed view, with a margin.
            let fitting = 1 / max(spread + framingMargin, 1e-3)
            let scale = max(minimumScale, min(tuning.scale, fitting))
            // A tight group is framed on its centre; a spread one follows the pointer.
            let target: StudioEdit.ZoomTarget = spread <= 0.12
                ? .point(x: clamp01(centroid(group).x), y: clamp01(centroid(group).y))
                : .cursor
            segments.append(StudioEdit.ZoomSegment(start: start, end: end, scale: (scale * 10).rounded() / 10, target: target))
        }

        // 3. Merge zooms that would touch; otherwise keep a clean gap between them.
        return merge(segments, maxDuration: tuning.maxDuration * 1.5)
    }

    /// Merges overlapping or nearly touching zooms, as long as the result isn't too long;
    /// otherwise splits the overlap so they keep `minimumGap` between them.
    static func merge(_ segments: [StudioEdit.ZoomSegment], maxDuration: Double) -> [StudioEdit.ZoomSegment] {
        var result: [StudioEdit.ZoomSegment] = []
        for segment in segments.sorted(by: { $0.start < $1.start }) {
            guard var previous = result.last, segment.start < previous.end + minimumGap else {
                result.append(segment)
                continue
            }
            if max(segment.end, previous.end) - previous.start <= maxDuration {
                previous.end = max(previous.end, segment.end)
                previous.scale = min(previous.scale, segment.scale)
                if previous.target != segment.target { previous.target = .cursor }
                result[result.count - 1] = previous
            } else {
                let middle = (previous.end + segment.start) / 2
                previous.end = min(previous.end, middle - minimumGap / 2)
                var next = segment
                next.start = max(segment.start, middle + minimumGap / 2)
                result[result.count - 1] = previous
                if next.end - next.start >= 0.6 { result.append(next) }
            }
        }
        return result.filter { $0.end - $0.start >= 0.6 }
    }

    /// Regenerated automatic zooms, keeping the user's own zooms untouched: automatic ones
    /// that would overlap a manual zoom are dropped.
    static func regenerate(_ current: [StudioEdit.ZoomSegment], automatic: [StudioEdit.ZoomSegment], enabled: Bool) -> [StudioEdit.ZoomSegment] {
        let manual = current.filter(\.manual)
        guard enabled else { return manual }
        let kept = automatic.filter { auto in
            !manual.contains { $0.start < auto.end + minimumGap && auto.start < $0.end + minimumGap }
        }
        return (manual + kept).sorted { $0.start < $1.start }
    }

    // MARK: - Geometry

    private static func centroid(_ group: [Action]) -> CGPoint {
        let count = CGFloat(max(group.count, 1))
        return CGPoint(
            x: group.reduce(0) { $0 + $1.point.x } / count,
            y: group.reduce(0) { $0 + $1.point.y } / count
        )
    }

    /// Larger side of the bounding box of `points` (normalised).
    static func spreadExtent(_ points: [CGPoint]) -> Double {
        guard let first = points.first else { return 0 }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for point in points {
            minX = min(minX, point.x); maxX = max(maxX, point.x)
            minY = min(minY, point.y); maxY = max(maxY, point.y)
        }
        return Double(max(maxX - minX, maxY - minY))
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
        Double(hypot(a.x - b.x, a.y - b.y))
    }

    private static func clamp01(_ value: CGFloat) -> Double { Double(min(max(value, 0), 1)) }
}
