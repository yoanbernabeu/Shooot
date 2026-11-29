import CoreGraphics
import Foundation

/// The part of the recording shown at a moment: a centre and a magnification, normalised
/// (top-left origin). Scale 1 shows `extent` of the recording: everything when the
/// recording fits the frame, a window of the frame's shape when it fills it.
nonisolated struct Viewport: Equatable, Sendable {
    var center: CGPoint
    var scale: Double
    /// Visible size at scale 1, normalised.
    var extent = CGSize(width: 1, height: 1)

    static let full = Viewport(center: CGPoint(x: 0.5, y: 0.5), scale: 1)

    init(center: CGPoint, scale: Double, extent: CGSize = CGSize(width: 1, height: 1)) {
        self.center = center
        self.scale = scale
        self.extent = extent
    }

    /// Visible area, normalised: always inside 0…1.
    var rect: CGRect {
        let scale = max(scale, 1)
        let width = extent.width / scale, height = extent.height / scale
        return CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
    }

    /// Where a normalised point of the recording lands in the viewport (0…1 when visible).
    func project(_ point: CGPoint) -> CGPoint {
        let rect = rect
        return CGPoint(x: (point.x - rect.minX) / rect.width, y: (point.y - rect.minY) / rect.height)
    }

    /// The viewport of size `extent / scale` centred as close to `center` as the frame allows.
    static func clamped(center: CGPoint, scale: Double, extent: CGSize = CGSize(width: 1, height: 1)) -> Viewport {
        let scale = max(scale, 1)
        let halfX = extent.width / 2 / scale, halfY = extent.height / 2 / scale
        return Viewport(
            center: CGPoint(x: min(max(center.x, halfX), 1 - halfX), y: min(max(center.y, halfY), 1 - halfY)),
            scale: scale,
            extent: extent
        )
    }

    /// Linear blend of the visible areas (both inside the frame, so the blend is too).
    static func blend(_ a: Viewport, _ b: Viewport, _ amount: Double) -> Viewport {
        let t = min(max(amount, 0), 1)
        let sideA = 1 / a.scale, sideB = 1 / b.scale
        let side = sideA + (sideB - sideA) * t
        return Viewport(
            center: CGPoint(x: a.center.x + (b.center.x - a.center.x) * t, y: a.center.y + (b.center.y - a.center.y) * t),
            scale: 1 / side,
            extent: CGSize(width: a.extent.width + (b.extent.width - a.extent.width) * t, height: a.extent.height + (b.extent.height - a.extent.height) * t)
        )
    }
}

/// Viewport at any source time, from the zoom segments: eased moves in and out, direct
/// moves between zooms that follow each other, and a camera that follows the pointer
/// with a dead zone and critically damped motion.
///
/// When the recording fills the frame (`extent` smaller than the recording), the unzoomed
/// view is a crop window that follows the pointer the same way, clamped inside the
/// recording; zooms start from and return to it.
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
    /// Sampling of the unzoomed crop window's track (it may span the whole recording).
    static let baseStep = 1.0 / 60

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
    /// Visible size of the recording at scale 1 (see `Viewport.extent`).
    let extent: CGSize
    /// Centres of the unzoomed crop window, every `baseStep` from 0; empty when it fits.
    private let baseTrack: [CGPoint]

    var isEmpty: Bool { entries.isEmpty }

    /// `pointer` gives the recorded pointer position (normalised) at a source time.
    /// `extent` and `duration` matter only when the recording fills the frame: the crop
    /// window then follows the pointer over the whole `duration`.
    init(segments: [StudioEdit.ZoomSegment], extent: CGSize = CGSize(width: 1, height: 1), duration: Double = 0, pointer: (Double) -> CGPoint?) {
        let extent = CGSize(width: min(max(extent.width, 0.01), 1), height: min(max(extent.height, 0.01), 1))
        self.extent = extent
        let fills = extent.width < 1 - 1e-6 || extent.height < 1 - 1e-6
        baseTrack = fills
            ? Self.followTrack(start: 0, duration: max(duration, 0), settle: 0, scale: 1, extent: extent, step: Self.baseStep, pointer: pointer)
            : []
        var entries = segments
            .filter { $0.end - $0.start > 0.05 }
            .sorted { $0.start < $1.start }
            .map { Entry(segment: $0, track: Self.followTrack(for: $0, extent: extent, pointer: pointer)) }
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
                return Viewport.blend(base(at: time), framing(entry, at: time), Self.ease((time - segment.start) / entry.rampIn))
            }
            if !entry.chainedToNext, time > segment.end - entry.rampOut {
                return Viewport.blend(base(at: time), framing(entry, at: time), Self.ease((segment.end - time) / entry.rampOut))
            }
            return framing(entry, at: time)
        }
        return base(at: time)
    }

    /// Unzoomed view at `time`: the whole recording, or the crop window following the pointer.
    func base(at time: Double) -> Viewport {
        guard !baseTrack.isEmpty else {
            return extent == CGSize(width: 1, height: 1) ? .full : .clamped(center: CGPoint(x: 0.5, y: 0.5), scale: 1, extent: extent)
        }
        return .clamped(center: Self.sample(baseTrack, step: Self.baseStep, at: time), scale: 1, extent: extent)
    }

    /// Linear interpolation in a track sampled every `step` from 0.
    private static func sample(_ track: [CGPoint], step: Double, at time: Double) -> CGPoint {
        let position = time / step
        let lower = min(max(Int(position.rounded(.down)), 0), track.count - 1)
        let upper = min(lower + 1, track.count - 1)
        let fraction = min(max(position - Double(lower), 0), 1)
        let a = track[lower], b = track[upper]
        return CGPoint(x: a.x + (b.x - a.x) * fraction, y: a.y + (b.y - a.y) * fraction)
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
            return .clamped(center: CGPoint(x: x, y: y), scale: entry.segment.scale, extent: extent)
        case .cursor:
            guard !entry.track.isEmpty else { return .clamped(center: CGPoint(x: 0.5, y: 0.5), scale: entry.segment.scale, extent: extent) }
            let center = Self.sample(entry.track, step: Self.followStep, at: time - entry.segment.start)
            return .clamped(center: center, scale: entry.segment.scale, extent: extent)
        }
    }

    /// Camera centres for a follow-cursor zoom.
    private static func followTrack(for segment: StudioEdit.ZoomSegment, extent: CGSize, pointer: (Double) -> CGPoint?) -> [CGPoint] {
        guard segment.target.isCursor else { return [] }
        // Starts framed on where the pointer is at the end of the zoom-in, so the move in
        // lands on the action rather than chasing it.
        let settle = segment.start + min(segment.transition, segment.duration / 2)
        return followTrack(start: segment.start, duration: segment.duration, settle: settle, scale: segment.scale, extent: extent, step: followStep, pointer: pointer)
    }

    /// Centres of a view of size `extent / scale` following the pointer from `start`, one
    /// every `step`: it holds still while the pointer stays in the dead zone, then glides
    /// (critically damped spring) to bring it back inside.
    private static func followTrack(start: Double, duration: Double, settle: Double, scale: Double, extent: CGSize, step: Double, pointer: (Double) -> CGPoint?) -> [CGPoint] {
        let count = Int((duration / step).rounded(.up)) + 1
        let scale = max(scale, 1)
        let zoneX = extent.width / 2 / scale * deadZone, zoneY = extent.height / 2 / scale * deadZone
        // A pointer outside the recorded content (another display) isn't followed: the
        // camera holds instead of pinning itself to the frame edge.
        func onContent(_ time: Double) -> CGPoint? {
            pointer(time).flatMap { AutoZoom.isOnContent($0) ? $0 : nil }
        }
        let initial = onContent(settle) ?? onContent(start) ?? CGPoint(x: 0.5, y: 0.5)
        var center = Viewport.clamped(center: initial, scale: scale, extent: extent).center
        var velocity = CGPoint.zero
        let omega = followStiffness
        var track: [CGPoint] = []
        track.reserveCapacity(count)
        for index in 0..<count {
            let time = start + Double(index) * step
            if let point = onContent(time) {
                var target = center
                let dx = point.x - center.x, dy = point.y - center.y
                if abs(dx) > zoneX { target.x = point.x - (dx > 0 ? zoneX : -zoneX) }
                if abs(dy) > zoneY { target.y = point.y - (dy > 0 ? zoneY : -zoneY) }
                let ax = omega * omega * (target.x - center.x) - 2 * omega * velocity.x
                let ay = omega * omega * (target.y - center.y) - 2 * omega * velocity.y
                velocity.x += ax * step
                velocity.y += ay * step
                center.x += velocity.x * step
                center.y += velocity.y * step
                let clamped = Viewport.clamped(center: center, scale: scale, extent: extent).center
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
