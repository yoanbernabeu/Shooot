import CoreGraphics
import Foundation
import Testing

@Suite struct AutoZoomTests {
    private func events(clicks: [(Double, Double, Double)], typing: [(Double, Double)] = [], cursor: [(Double, Double, Double)] = []) -> RecordingEvents {
        var events = RecordingEvents(pointSize: CGSize(width: 1440, height: 900), pixelSize: CGSize(width: 2880, height: 1800))
        events.clicks = clicks.map { RecordingEvents.Click(t: $0.0, x: $0.1, y: $0.2) }
        events.keys = typing.map { RecordingEvents.Keystroke(t: $0.0, kind: .typing, end: $0.1) }
        events.cursor = cursor.map { RecordingEvents.CursorSample(t: $0.0, x: $0.1, y: $0.2) }
        return events
    }

    @Test func noActivityNoZoom() {
        #expect(AutoZoom.segments(for: events(clicks: []), duration: 30, sensitivity: .balanced).isEmpty)
    }

    @Test func singleClickZoomsWithLeadIn() {
        let segments = AutoZoom.segments(for: events(clicks: [(5, 0.3, 0.4)]), duration: 30, sensitivity: .balanced)
        #expect(segments.count == 1)
        let zoom = segments[0]
        #expect(abs(zoom.start - (5 - AutoZoom.leadIn)) < 1e-9)
        #expect(zoom.end - zoom.start >= AutoZoom.Tuning.for(.balanced).minDuration - 1e-9)
        #expect(zoom.scale == 1.8)
        #expect(zoom.target == .point(x: 0.3, y: 0.4))
        #expect(!zoom.manual)
    }

    @Test func calmIgnoresIsolatedClicks() {
        let isolated = events(clicks: [(5, 0.3, 0.4), (20, 0.8, 0.8)])
        #expect(AutoZoom.segments(for: isolated, duration: 30, sensitivity: .calm).isEmpty)
        let pair = events(clicks: [(5, 0.3, 0.4), (6, 0.32, 0.42)])
        #expect(AutoZoom.segments(for: pair, duration: 30, sensitivity: .calm).count == 1)
    }

    @Test func nearbyClicksShareOneZoom() {
        let segments = AutoZoom.segments(for: events(clicks: [(4, 0.5, 0.5), (5, 0.52, 0.5), (6.5, 0.55, 0.53)]), duration: 30, sensitivity: .balanced)
        #expect(segments.count == 1)
        #expect(segments[0].start < 4 && segments[0].end > 6.5)
    }

    @Test func distantClicksSplitGroups() {
        let segments = AutoZoom.segments(for: events(clicks: [(4, 0.1, 0.1), (12, 0.9, 0.9)]), duration: 30, sensitivity: .balanced)
        #expect(segments.count == 2)
        #expect(segments[0].end + AutoZoom.minimumGap <= segments[1].start + 1e-9)
    }

    @Test func spreadGroupFollowsTheCursorAtALowerScale() {
        let sweep = [(4.0, 0.30, 0.5), (5, 0.45, 0.5), (6, 0.53, 0.5), (7, 0.60, 0.5), (8, 0.64, 0.5)]
        let segments = AutoZoom.segments(for: events(clicks: sweep), duration: 30, sensitivity: .lively)
        #expect(segments.count == 1)
        #expect(segments[0].target == .cursor)
        #expect(segments[0].scale < 2.2)
        #expect(segments[0].scale >= AutoZoom.minimumScale)
    }

    @Test func neverZoomsAtTheEdges() {
        let segments = AutoZoom.segments(for: events(clicks: [(0.1, 0.5, 0.5), (9.9, 0.5, 0.5)]), duration: 10, sensitivity: .lively)
        for segment in segments {
            #expect(segment.start >= AutoZoom.edgeGuard - 1e-9)
            #expect(segment.end <= 10 - AutoZoom.edgeGuard + 1e-9)
        }
    }

    @Test func shortRecordingHasNoRoom() {
        #expect(AutoZoom.segments(for: events(clicks: [(0.5, 0.5, 0.5)]), duration: 1.5, sensitivity: .balanced).isEmpty)
    }

    @Test func typingCountsAsActivityAtTheLastClick() {
        let input = events(clicks: [(3, 0.2, 0.7)], typing: [(4, 9)])
        let actions = AutoZoom.actions(in: input)
        #expect(actions.count == 2)
        #expect(actions[1].isTyping && actions[1].point == CGPoint(x: 0.2, y: 0.7))
        let segments = AutoZoom.segments(for: input, duration: 30, sensitivity: .calm)
        #expect(segments.count == 1)
        #expect(segments[0].end >= 9)
    }

    @Test func typingWithoutClickUsesThePointer() {
        let input = events(clicks: [], typing: [(4, 6)], cursor: [(0, 0.1, 0.1), (3.5, 0.6, 0.4)])
        #expect(AutoZoom.actions(in: input).first?.point == CGPoint(x: 0.6, y: 0.4))
    }

    @Test func longActivityIsCappedToMaxDuration() {
        let clicks = stride(from: 2.0, through: 40, by: 1).map { ($0, 0.5, 0.5) }
        let tuning = AutoZoom.Tuning.for(.balanced)
        let segments = AutoZoom.segments(for: events(clicks: clicks), duration: 60, sensitivity: .balanced)
        #expect(segments.count > 1)
        #expect(segments.allSatisfy { $0.duration <= tuning.maxDuration * 1.5 + 1e-9 })
    }

    @Test func mergeJoinsTouchingZooms() {
        let a = StudioEdit.ZoomSegment(start: 1, end: 4, scale: 2, target: .point(x: 0.2, y: 0.2))
        let b = StudioEdit.ZoomSegment(start: 4.2, end: 6, scale: 1.5, target: .point(x: 0.3, y: 0.2))
        let merged = AutoZoom.merge([b, a], maxDuration: 12)
        #expect(merged.count == 1)
        #expect(merged[0].start == 1 && merged[0].end == 6)
        #expect(merged[0].scale == 1.5)
        #expect(merged[0].target == .cursor)
        let separated = AutoZoom.merge([a, b], maxDuration: 4)
        #expect(separated.count == 2)
        #expect(separated[1].start - separated[0].end >= AutoZoom.minimumGap - 1e-9)
    }

    @Test func regenerationKeepsManualZooms() {
        let manual = StudioEdit.ZoomSegment(start: 5, end: 8, manual: true)
        let oldAuto = StudioEdit.ZoomSegment(start: 12, end: 14)
        let generated = [StudioEdit.ZoomSegment(start: 6, end: 9), StudioEdit.ZoomSegment(start: 15, end: 17)]
        let result = AutoZoom.regenerate([manual, oldAuto], automatic: generated, enabled: true)
        #expect(result.count == 2)
        #expect(result[0] == manual)
        #expect(result[1].start == 15)
        #expect(AutoZoom.regenerate([manual, oldAuto], automatic: generated, enabled: false) == [manual])
    }

    // MARK: Off-content actions

    @Test func clicksOutsideTheRecordedContentAreIgnored() {
        // Clicks on another display (far outside) never zoom; a hair outside the edge still counts.
        let offContent = events(clicks: [(5, 1.6, 0.4), (12, -0.5, 0.5), (20, 0.5, 2)])
        #expect(AutoZoom.segments(for: offContent, duration: 30, sensitivity: .balanced).isEmpty)
        let onEdge = events(clicks: [(5, 1.01, 0.5)])
        #expect(AutoZoom.segments(for: onEdge, duration: 30, sensitivity: .balanced).count == 1)
    }

    @Test func offContentClickDoesntPlaceTyping() {
        // Typing after a click on another display is placed at the pointer, if it is on the content.
        let typingAtPointer = events(clicks: [(4, 1.8, 0.5)], typing: [(5, 7)], cursor: [(4.5, 0.3, 0.3)])
        let actions = AutoZoom.actions(in: typingAtPointer)
        #expect(actions.count == 1)
        #expect(actions.first?.point == CGPoint(x: 0.3, y: 0.3))
        let pointerAway = events(clicks: [], typing: [(5, 7)], cursor: [(4.5, 1.5, 0.3)])
        #expect(AutoZoom.actions(in: pointerAway).isEmpty)
    }

    @Test func contentToleranceBounds() {
        #expect(AutoZoom.isOnContent(CGPoint(x: 0, y: 1)))
        #expect(AutoZoom.isOnContent(CGPoint(x: -0.02, y: 1.02)))
        #expect(!AutoZoom.isOnContent(CGPoint(x: -0.03, y: 0.5)))
        #expect(!AutoZoom.isOnContent(CGPoint(x: 0.5, y: 1.05)))
    }
}
