import CoreGraphics
import Foundation

/// The part of the recording shown at a moment: a centre and a magnification, normalised
/// (top-left origin). Scale 1 shows everything.
nonisolated struct Viewport: Equatable, Sendable {
    var center: CGPoint
    var scale: Double

    static let full = Viewport(center: CGPoint(x: 0.5, y: 0.5), scale: 1)

    /// Visible area, normalised: always inside 0…1.
    var rect: CGRect {
        let side = 1 / max(scale, 1)
        return CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
    }

    /// Where a normalised point of the recording lands in the viewport (0…1 when visible).
    func project(_ point: CGPoint) -> CGPoint {
        let rect = rect
        return CGPoint(x: (point.x - rect.minX) / rect.width, y: (point.y - rect.minY) / rect.height)
    }

    /// The viewport of side `1 / scale` centred as close to `center` as the frame allows.
    static func clamped(center: CGPoint, scale: Double) -> Viewport {
        let scale = max(scale, 1)
        let half = 0.5 / scale
        return Viewport(
            center: CGPoint(x: min(max(center.x, half), 1 - half), y: min(max(center.y, half), 1 - half)),
            scale: scale
        )
    }

    /// Linear blend of the visible areas (both inside the frame, so the blend is too).
    static func blend(_ a: Viewport, _ b: Viewport, _ amount: Double) -> Viewport {
        let t = min(max(amount, 0), 1)
        let sideA = 1 / a.scale, sideB = 1 / b.scale
        let side = sideA + (sideB - sideA) * t
        return Viewport(
            center: CGPoint(x: a.center.x + (b.center.x - a.center.x) * t, y: a.center.y + (b.center.y - a.center.y) * t),
            scale: 1 / side
        )
    }
}

/// Viewport at any source time, from the zoom segments: eased moves in and out, direct
/// moves between zooms that follow each other, and a camera that follows the pointer
/// with a dead zone and critically damped motion.
///
/// Built once per edit (follow tracks are precomputed), then sampled per frame.
nonisolated struct ZoomPath: Sendable {
    /// Zooms closer than this go straight from one to the next instead of zooming out between.
    static let chainGap = 0.8
    /// Fraction of the visible half-width the pointer may move before the camera follows.
    static let deadZone = 0.4
    /// Natural frequency of the follow spring (rad/s): ~0.6 s to settle, no overshoot.
    static let followStiffness = 6.0
    static let followStep = 1.0 / 120

    private struct Entry: Sendable {
        var segment: StudioEdit.ZoomSegment
        /// Follow-cursor centres sampled every `followStep` from the segment start.
        var track: [CGPoint]
        var chainedToNext = false
        var chainedFromPrevious = false

        var rampIn: Double { min(segment.transition, segment.duration / 2) }
        var rampOut: Double { min(segment.transition, segment.duration / 2) }
    }

    private let entries: [Entry]

    var isEmpty: Bool { entries.isEmpty }

    /// `pointer` gives the recorded pointer position (normalised) at a source time.
    init(segments: [StudioEdit.ZoomSegment], pointer: (Double) -> CGPoint?) {
        var entries = segments
            .filter { $0.end - $0.start > 0.05 }
            .sorted { $0.start < $1.start }
            .map { Entry(segment: $0, track: Self.followTrack(for: $0, pointer: pointer)) }
        for index in entries.indices.dropLast() {
            let gap = entries[index + 1].segment.start - entries[index].segment.end
            if gap < Self.chainGap {
                entries[index].chainedToNext = true
                entries[index + 1].chainedFromPrevious = true
            }
        }
        self.entries = entries
    }

    /// Viewport at source `time`.
    func viewport(at time: Double) -> Viewport {
        for (index, entry) in entries.enumerated() {
            let segment = entry.segment
            // Between two chained zooms: travel straight from one to the next.
            if entry.chainedToNext, time >= segment.end, index + 1 < entries.count, time < entries[index + 1].segment.start {
                return chainedMove(from: index, at: time)
            }
            guard time >= segment.start, time < segment.end else { continue }
            if time < segment.start + entry.rampIn {
                if entry.chainedFromPrevious, index > 0 { return chainedMove(from: index - 1, at: time) }
                return Viewport.blend(.full, framing(entry, at: time), Self.ease((time - segment.start) / entry.rampIn))
            }
            if !entry.chainedToNext, time > segment.end - entry.rampOut {
                return Viewport.blend(.full, framing(entry, at: time), Self.ease((segment.end - time) / entry.rampOut))
            }
            return framing(entry, at: time)
        }
        return .full
    }

    /// Move from the end of zoom `index` to the framing of the next one.
    private func chainedMove(from index: Int, at time: Double) -> Viewport {
        let current = entries[index], next = entries[index + 1]
        let start = current.segment.end
        let end = next.segment.start + next.rampIn
        let amount = end > start ? (time - start) / (end - start) : 1
        return Viewport.blend(framing(current, at: start), framing(next, at: time), Self.ease(amount))
    }

    /// Fully zoomed-in viewport of a segment at `time`.
    private func framing(_ entry: Entry, at time: Double) -> Viewport {
        switch entry.segment.target {
        case let .point(x, y):
            return .clamped(center: CGPoint(x: x, y: y), scale: entry.segment.scale)
        case .cursor:
            guard !entry.track.isEmpty else { return .clamped(center: CGPoint(x: 0.5, y: 0.5), scale: entry.segment.scale) }
            let position = (time - entry.segment.start) / Self.followStep
            let lower = min(max(Int(position.rounded(.down)), 0), entry.track.count - 1)
            let upper = min(lower + 1, entry.track.count - 1)
            let fraction = min(max(position - Double(lower), 0), 1)
            let a = entry.track[lower], b = entry.track[upper]
            return .clamped(center: CGPoint(x: a.x + (b.x - a.x) * fraction, y: a.y + (b.y - a.y) * fraction), scale: entry.segment.scale)
        }
    }

    /// Camera centres for a follow-cursor zoom: it holds still while the pointer stays in
    /// the dead zone, then glides (critically damped spring) to bring it back inside.
    private static func followTrack(for segment: StudioEdit.ZoomSegment, pointer: (Double) -> CGPoint?) -> [CGPoint] {
        guard segment.target.isCursor else { return [] }
        let count = Int((segment.duration / followStep).rounded(.up)) + 1
        let half = 0.5 / max(segment.scale, 1)
        let zone = half * deadZone
        // Starts framed on where the pointer is at the end of the zoom-in, so the move in
        // lands on the action rather than chasing it.
        let settle = segment.start + min(segment.transition, segment.duration / 2)
        // A pointer outside the recorded content (another display) isn't followed: the
        // camera holds instead of pinning itself to the frame edge.
        func onContent(_ time: Double) -> CGPoint? {
            pointer(time).flatMap { AutoZoom.isOnContent($0) ? $0 : nil }
        }
        let initial = onContent(settle) ?? onContent(segment.start) ?? CGPoint(x: 0.5, y: 0.5)
        var center = Viewport.clamped(center: initial, scale: segment.scale).center
        var velocity = CGPoint.zero
        let omega = followStiffness
        var track: [CGPoint] = []
        track.reserveCapacity(count)
        for step in 0..<count {
            let time = segment.start + Double(step) * followStep
            if let point = onContent(time) {
                var target = center
                let dx = point.x - center.x, dy = point.y - center.y
                if abs(dx) > zone { target.x = point.x - (dx > 0 ? zone : -zone) }
                if abs(dy) > zone { target.y = point.y - (dy > 0 ? zone : -zone) }
                let ax = omega * omega * (target.x - center.x) - 2 * omega * velocity.x
                let ay = omega * omega * (target.y - center.y) - 2 * omega * velocity.y
                velocity.x += ax * followStep
                velocity.y += ay * followStep
                center.x += velocity.x * followStep
                center.y += velocity.y * followStep
                let clamped = Viewport.clamped(center: center, scale: segment.scale).center
                // Hitting the frame edge stops the motion along that axis.
                if clamped.x != center.x { velocity.x = 0 }
                if clamped.y != center.y { velocity.y = 0 }
                center = clamped
            }
            track.append(center)
        }
        return track
    }

    /// Smootherstep: zero velocity and acceleration at both ends.
    static func ease(_ value: Double) -> Double {
        let t = min(max(value, 0), 1)
        return t * t * t * (t * (t * 6 - 15) + 10)
    }
}
