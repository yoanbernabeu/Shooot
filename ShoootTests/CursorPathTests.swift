import CoreGraphics
import Foundation
import Testing

@Suite struct CursorPathTests {
    private func events(_ samples: [(Double, Double, Double, Int?)], clicks: [(Double, Double?)] = []) -> RecordingEvents {
        var events = RecordingEvents(pointSize: CGSize(width: 800, height: 600), pixelSize: CGSize(width: 1600, height: 1200))
        events.cursor = samples.map { RecordingEvents.CursorSample(t: $0.0, x: $0.1, y: $0.2, image: $0.3) }
        events.clicks = clicks.map { RecordingEvents.Click(t: $0.0, x: 0.5, y: 0.5, end: $0.1) }
        return events
    }

    /// A pointer moving right at 0.2 per second, sampled at 120 Hz.
    private var steadyMove: RecordingEvents {
        events(stride(from: 0.0, through: 3, by: 1.0 / 120).map { ($0, 0.2 + 0.2 * $0, 0.5, nil) })
    }

    @Test func rawPositionInterpolates() {
        let path = CursorPath(events: events([(0, 0, 0, nil), (0.1, 1, 1, nil)]), smoothing: .off)
        let point = path.position(at: 0.05)
        #expect(abs((point?.x ?? 0) - 0.5) < 1e-9)
        #expect(path.position(at: -1) == CGPoint(x: 0, y: 0))
        #expect(path.position(at: 5) == CGPoint(x: 1, y: 1))
    }

    @Test func longGapsHoldInsteadOfDrifting() {
        // Still for 2 s, then a move: no slow drift across the pause.
        let path = CursorPath(events: events([(0, 0.2, 0.2, nil), (2, 0.8, 0.8, nil)]), smoothing: .off)
        #expect(path.position(at: 1.5) == CGPoint(x: 0.2, y: 0.2))
    }

    @Test func noSamplesNoCursor() {
        let path = CursorPath(events: events([]), smoothing: .high)
        #expect(path.state(at: 1, hideWhenIdle: false) == nil)
    }

    @Test func smoothingLagsButConverges() {
        let raw = CursorPath(events: steadyMove, smoothing: .off)
        let low = CursorPath(events: steadyMove, smoothing: .low)
        let high = CursorPath(events: steadyMove, smoothing: .high)
        let t = 2.0
        let rawX = raw.position(at: t)!.x, lowX = low.position(at: t)!.x, highX = high.position(at: t)!.x
        #expect(lowX < rawX && highX < lowX)
        // Critically damped: steady-state lag of 2 / omega seconds.
        #expect(abs(rawX - lowX - 0.2 * 2 / 30) < 0.004)
        // After the pointer stops it settles on the last position, no overshoot.
        let settled = high.position(at: 3.45)!.x
        #expect(settled <= 0.8 + 1e-6)
        #expect(abs(settled - 0.8) < 0.01)
    }

    @Test func smoothingSnapsOnTeleports() {
        var samples = stride(from: 0.0, to: 1, by: 1.0 / 120).map { ($0, 0.1, 0.1, Int?.none) }
        samples += stride(from: 1.0, to: 2, by: 1.0 / 120).map { ($0, 0.9, 0.9, Int?.none) }
        let path = CursorPath(events: events(samples), smoothing: .high)
        let after = path.position(at: 1.02)!
        #expect(after.x > 0.85)
    }

    @Test func imageIndexPersistsUntilItChanges() {
        let path = CursorPath(events: events([(0, 0, 0, nil), (1, 0.1, 0, 2), (2, 0.2, 0, nil), (3, 0.3, 0, 0)]), smoothing: .off)
        #expect(path.imageIndex(at: 0.5) == nil)
        #expect(path.imageIndex(at: 1) == 2)
        #expect(path.imageIndex(at: 2.5) == 2)
        #expect(path.imageIndex(at: 3.1) == 0)
    }

    @Test func idleFadesOutAndBackIn() {
        let path = CursorPath(events: events([(0, 0.1, 0.1, nil), (0.5, 0.2, 0.2, nil), (6, 0.3, 0.3, nil)]), smoothing: .off)
        #expect(path.state(at: 1, hideWhenIdle: true)?.opacity == 1)
        #expect(path.state(at: 4, hideWhenIdle: true)?.opacity == 0)
        #expect(path.state(at: 4, hideWhenIdle: false)?.opacity == 1)
        #expect(path.state(at: 6.1, hideWhenIdle: true)?.opacity == 1)
        #expect(abs(path.idleTime(at: 3) - 2.5) < 1e-9)
    }

    @Test func clicksResetIdle() {
        let path = CursorPath(events: events([(0, 0.1, 0.1, nil)], clicks: [(3, nil)]), smoothing: .off)
        #expect(abs(path.idleTime(at: 3.5) - 0.5) < 1e-9)
    }

    @Test func pressFollowsTheButton() {
        let path = CursorPath(events: events([(0, 0.5, 0.5, nil)], clicks: [(1, 1.5)]), smoothing: .off)
        #expect(path.press(at: 0.9) == 0)
        #expect(path.press(at: 1.2) == 1)
        #expect(path.press(at: 1.55) > 0 && path.press(at: 1.55) < 1)
        #expect(path.press(at: 2) == 0)
    }

    @Test func ringsProgressThenDisappear() {
        let path = CursorPath(events: events([(0, 0.5, 0.5, nil)], clicks: [(1, nil), (1.2, nil)]), smoothing: .off)
        #expect(path.rings(at: 0.9).isEmpty)
        let rings = path.rings(at: 1.25)
        #expect(rings.count == 2)
        #expect(rings[0].progress > rings[1].progress)
        #expect(path.rings(at: 1 + CursorPath.ringDuration + 0.25).isEmpty)
    }
}
