import CoreGraphics
import Foundation

/// The pointer as the studio redraws it: smoothed position, shape, idle fade, click press
/// and click rings, at any source time. Built once per smoothing setting, then sampled.
nonisolated struct CursorPath: Sendable {
    /// What to draw at a moment.
    struct State: Equatable, Sendable {
        /// Normalised position in the recording (top-left origin).
        var position: CGPoint
        /// Index in `RecordingEvents.cursorImages`; nil = the default arrow.
        var imageIndex: Int?
        /// 0 when hidden for inactivity, 1 when shown.
        var opacity: Double
        /// 0…1 while a button is held: the cursor dips slightly.
        var press: Double
    }

    /// A click ring in progress.
    struct Ring: Equatable, Sendable {
        var point: CGPoint
        /// 0 at the click, 1 when the ring has faded out.
        var progress: Double
    }

    static let step = 1.0 / 120
    /// Pointer still for this long fades out (when "hide when idle" is on).
    static let idleDelay = 1.6
    static let idleFade = 0.35
    static let ringDuration = 0.45
    /// A jump larger than this between two samples is a teleport (pointer re-entering
    /// the recorded area, new display): it isn't smoothed across.
    static let teleport = 0.25

    private let samples: [RecordingEvents.CursorSample]
    private let clicks: [RecordingEvents.Click]
    /// Smoothed positions every `step` from `smoothedStart` (empty without smoothing).
    private let smoothed: [CGPoint]
    private let smoothedStart: Double
    /// Shape changes: (time, image index).
    private let imageChanges: [(t: Double, index: Int)]
    /// Times the pointer moved or clicked, sorted (idle detection).
    private let activity: [Double]

    init(events: RecordingEvents, smoothing: StudioEdit.Smoothing) {
        samples = events.cursor
        clicks = events.clicks.sorted { $0.t < $1.t }
        var changes: [(Double, Int)] = []
        var current: Int?
        for sample in samples {
            if let image = sample.image, image != current {
                current = image
                changes.append((sample.t, image))
            }
        }
        imageChanges = changes

        var activity: [Double] = []
        var previous: RecordingEvents.CursorSample?
        for sample in samples {
            if let previous, hypot(sample.x - previous.x, sample.y - previous.y) < 0.0005 { continue }
            activity.append(sample.t)
            previous = sample
        }
        activity.append(contentsOf: clicks.map(\.t))
        self.activity = activity.sorted()

        let omega: Double? = switch smoothing {
        case .off: nil
        case .low: 30
        case .high: 13
        }
        if let omega, let first = samples.first, let last = samples.last {
            smoothedStart = first.t
            smoothed = Self.spring(samples, from: first.t, to: last.t + 0.5, omega: omega)
        } else {
            smoothedStart = 0
            smoothed = []
        }
    }

    // MARK: - Sampling

    /// Recorded position at `time`, linearly interpolated between samples.
    static func rawPosition(_ samples: [RecordingEvents.CursorSample], at time: Double) -> CGPoint? {
        guard let first = samples.first, let last = samples.last else { return nil }
        if time <= first.t { return CGPoint(x: first.x, y: first.y) }
        if time >= last.t { return CGPoint(x: last.x, y: last.y) }
        var low = 0, high = samples.count - 1
        while high - low > 1 {
            let mid = (low + high) / 2
            if samples[mid].t <= time { low = mid } else { high = mid }
        }
        let a = samples[low], b = samples[high]
        // A long gap means the pointer stood still, then moved: hold, don't drift.
        let span = b.t - a.t
        guard span > 1e-9, span < 0.25 else { return CGPoint(x: a.x, y: a.y) }
        let f = (time - a.t) / span
        return CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
    }

    func rawPosition(at time: Double) -> CGPoint? { Self.rawPosition(samples, at: time) }

    /// Drawn position at `time`.
    func position(at time: Double) -> CGPoint? {
        guard !smoothed.isEmpty else { return rawPosition(at: time) }
        let index = (time - smoothedStart) / Self.step
        if index <= 0 { return smoothed[0] }
        let lower = Int(index.rounded(.down))
        guard lower + 1 < smoothed.count else { return smoothed[smoothed.count - 1] }
        let f = index - Double(lower)
        let a = smoothed[lower], b = smoothed[lower + 1]
        return CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
    }

    func imageIndex(at time: Double) -> Int? {
        guard let first = imageChanges.first, time >= first.t else { return nil }
        var low = 0, high = imageChanges.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if imageChanges[mid].t <= time { low = mid } else { high = mid - 1 }
        }
        return imageChanges[low].index
    }

    /// Seconds since the pointer last moved or clicked (infinite before any activity).
    func idleTime(at time: Double) -> Double {
        var low = 0, high = activity.count - 1
        guard high >= 0, activity[0] <= time else { return .infinity }
        while low < high {
            let mid = (low + high + 1) / 2
            if activity[mid] <= time { low = mid } else { high = mid - 1 }
        }
        return time - activity[low]
    }

    /// How far a button is pressed at `time`: eases down on mouse-down, back on mouse-up.
    func press(at time: Double) -> Double {
        var amount = 0.0
        for click in clicks {
            if click.t > time { break }
            let release = max(click.end ?? click.t, click.t + 0.08)
            if time < release {
                amount = max(amount, min(1, (time - click.t) / 0.05))
            } else if time < release + 0.15 {
                amount = max(amount, 1 - (time - release) / 0.15)
            }
        }
        return amount
    }

    func state(at time: Double, hideWhenIdle: Bool) -> State? {
        guard let position = position(at: time) else { return nil }
        var opacity = 1.0
        if hideWhenIdle {
            let idle = idleTime(at: time)
            opacity = idle.isFinite ? 1 - ZoomPath.ease((idle - Self.idleDelay) / Self.idleFade) : 1
        }
        return State(position: position, imageIndex: imageIndex(at: time), opacity: opacity, press: press(at: time))
    }

    /// Rings of the clicks that happened in the last `ringDuration` seconds.
    func rings(at time: Double) -> [Ring] {
        clicks.compactMap { click in
            let progress = (time - click.t) / Self.ringDuration
            guard progress >= 0, progress < 1 else { return nil }
            return Ring(point: CGPoint(x: click.x, y: click.y), progress: progress)
        }
    }

    // MARK: - Smoothing

    /// Critically damped spring following the recorded positions: no overshoot, no wobble,
    /// lag set by `omega`. Teleports reset it.
    private static func spring(_ samples: [RecordingEvents.CursorSample], from start: Double, to end: Double, omega: Double) -> [CGPoint] {
        let count = Int(((end - start) / step).rounded(.up)) + 1
        var result: [CGPoint] = []
        result.reserveCapacity(count)
        guard let first = samples.first else { return [] }
        var position = CGPoint(x: first.x, y: first.y)
        var velocity = CGPoint.zero
        var previousTarget = position
        // Sub-steps keep the integration stable for stiff springs.
        let substeps = 4
        let dt = step / Double(substeps)
        for index in 0..<count {
            let time = start + Double(index) * step
            let target = rawPosition(samples, at: time) ?? position
            if hypot(target.x - previousTarget.x, target.y - previousTarget.y) > teleport {
                position = target
                velocity = .zero
            }
            previousTarget = target
            for _ in 0..<substeps {
                let ax = omega * omega * (target.x - position.x) - 2 * omega * velocity.x
                let ay = omega * omega * (target.y - position.y) - 2 * omega * velocity.y
                velocity.x += ax * dt
                velocity.y += ay * dt
                position.x += velocity.x * dt
                position.y += velocity.y * dt
            }
            result.append(position)
        }
        return result
    }
}
