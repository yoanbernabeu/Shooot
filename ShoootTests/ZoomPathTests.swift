import CoreGraphics
import Foundation
import Testing

@Suite struct ZoomPathTests {
    typealias Segment = StudioEdit.ZoomSegment

    private func inside(_ viewport: Viewport) -> Bool {
        let rect = viewport.rect
        return rect.minX >= -1e-9 && rect.minY >= -1e-9 && rect.maxX <= 1 + 1e-9 && rect.maxY <= 1 + 1e-9
    }

    @Test func noSegmentsShowsEverything() {
        let path = ZoomPath(segments: []) { _ in nil }
        #expect(path.viewport(at: 3) == .full)
        #expect(Viewport.full.rect == CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    @Test func easesInHoldsAndEasesOut() {
        let segment = Segment(start: 2, end: 6, scale: 2, target: .point(x: 0.5, y: 0.5), transition: 0.5)
        let path = ZoomPath(segments: [segment]) { _ in nil }
        #expect(path.viewport(at: 1.9).scale == 1)
        let middleIn = path.viewport(at: 2.25).scale
        #expect(middleIn > 1 && middleIn < 2)
        #expect(abs(path.viewport(at: 2.5).scale - 2) < 1e-9)
        #expect(abs(path.viewport(at: 4).scale - 2) < 1e-9)
        let middleOut = path.viewport(at: 5.75).scale
        #expect(middleOut > 1 && middleOut < 2)
        #expect(path.viewport(at: 6).scale == 1)
        // Monotonic zoom-in.
        var previous = 1.0
        for step in 0...50 {
            let scale = path.viewport(at: 2 + Double(step) / 100).scale
            #expect(scale >= previous - 1e-9)
            previous = scale
        }
    }

    @Test func fixedTargetIsClampedInsideTheFrame() {
        let path = ZoomPath(segments: [Segment(start: 0, end: 4, scale: 2, target: .point(x: 0.98, y: 0.02))]) { _ in nil }
        let viewport = path.viewport(at: 2)
        #expect(abs(viewport.center.x - 0.75) < 1e-9)
        #expect(abs(viewport.center.y - 0.25) < 1e-9)
        #expect(inside(viewport))
    }

    @Test func viewportNeverLeavesTheFrame() {
        let segments = [
            Segment(start: 1, end: 3, scale: 3, target: .point(x: 0, y: 1)),
            Segment(start: 3.3, end: 6, scale: 2.5, target: .cursor),
            Segment(start: 8, end: 10, scale: 4, target: .point(x: 1, y: 0)),
        ]
        let path = ZoomPath(segments: segments) { t in CGPoint(x: 0.5 + 0.6 * sin(t * 3), y: 0.5 + 0.6 * cos(t * 2)) }
        for step in 0...1200 {
            #expect(inside(path.viewport(at: Double(step) / 100)))
        }
    }

    @Test func chainedZoomsDontZoomOutInBetween() {
        let a = Segment(start: 1, end: 3, scale: 2, target: .point(x: 0.3, y: 0.3), transition: 0.4)
        let b = Segment(start: 3.4, end: 6, scale: 2, target: .point(x: 0.7, y: 0.7), transition: 0.4)
        let path = ZoomPath(segments: [a, b]) { _ in nil }
        for step in 0...10 {
            let time = 2.9 + Double(step) * 0.08
            #expect(path.viewport(at: time).scale > 1.9)
        }
        #expect(abs(path.viewport(at: 3.9).center.x - 0.7) < 1e-9)
    }

    @Test func followHoldsInsideTheDeadZone() {
        // Pointer wiggles slightly around the centre: the camera stays still.
        let segment = Segment(start: 0, end: 4, scale: 2, target: .cursor, transition: 0.3)
        let path = ZoomPath(segments: [segment]) { t in CGPoint(x: 0.5 + 0.02 * sin(t * 10), y: 0.5) }
        let a = path.viewport(at: 1), b = path.viewport(at: 3)
        #expect(abs(a.center.x - b.center.x) < 0.01)
    }

    @Test func followCatchesUpWithoutOvershoot() {
        // Pointer jumps from left to right at t = 1 and stays there.
        let segment = Segment(start: 0, end: 5, scale: 2, target: .cursor, transition: 0.3)
        let path = ZoomPath(segments: [segment]) { t in CGPoint(x: t < 1 ? 0.3 : 0.7, y: 0.5) }
        let early = path.viewport(at: 0.9).center.x
        #expect(abs(early - 0.3) < 0.01)
        var previous = early
        for step in 0...300 {
            let x = path.viewport(at: 1 + Double(step) / 100).center.x
            #expect(x >= previous - 1e-9)
            previous = x
        }
        // Settles with the pointer inside the dead zone, never past the target.
        let settled = path.viewport(at: 4).center.x
        let zone = 0.25 * ZoomPath.deadZone
        #expect(settled <= 0.7 + 1e-6)
        #expect(0.7 - settled <= zone + 0.01)
    }

    @Test func blendIsLinearInVisibleArea() {
        let a = Viewport.full
        let b = Viewport.clamped(center: CGPoint(x: 0.25, y: 0.25), scale: 2)
        let mid = Viewport.blend(a, b, 0.5)
        #expect(abs(mid.rect.width - 0.75) < 1e-9)
        #expect(abs(mid.center.x - 0.375) < 1e-9)
    }

    @Test func projectMapsIntoTheViewport() {
        let viewport = Viewport.clamped(center: CGPoint(x: 0.5, y: 0.5), scale: 2)
        let projected = viewport.project(CGPoint(x: 0.5, y: 0.25))
        #expect(abs(projected.x - 0.5) < 1e-9 && abs(projected.y - 0) < 1e-9)
    }

    @Test func easingIsSmooth() {
        #expect(ZoomPath.ease(0) == 0 && ZoomPath.ease(1) == 1)
        #expect(abs(ZoomPath.ease(0.5) - 0.5) < 1e-9)
        #expect(ZoomPath.ease(-1) == 0 && ZoomPath.ease(2) == 1)
    }

    @Test func followIgnoresThePointerOffTheContent() {
        // The pointer leaves for another display at t = 1: the camera holds where it was
        // instead of running to the frame edge.
        let segment = Segment(start: 0, end: 4, scale: 2, target: .cursor, transition: 0.3)
        let path = ZoomPath(segments: [segment]) { t in t < 1 ? CGPoint(x: 0.4, y: 0.5) : CGPoint(x: 1.8, y: 0.5) }
        let before = path.viewport(at: 0.9).center.x
        let after = path.viewport(at: 3.5).center.x
        #expect(abs(after - before) < 0.01)
    }
}
