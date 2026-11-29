import Foundation
import Testing

@Suite struct StudioTimelineTests {
    typealias Clip = StudioEdit.Clip

    private func near(_ a: Double?, _ b: Double, _ tolerance: Double = 1e-9) -> Bool {
        guard let a else { return false }
        return abs(a - b) < tolerance
    }

    @Test func emptyClipsCoverTheWholeRecording() {
        let timeline = StudioTimeline(clips: [], sourceDuration: 12)
        #expect(timeline.clips.count == 1)
        #expect(timeline.outputDuration == 12)
        #expect(timeline.removedRanges.isEmpty)
    }

    @Test func identityMapping() {
        let timeline = StudioTimeline(clips: [Clip(start: 0, end: 10)], sourceDuration: 10)
        #expect(near(timeline.outputTime(forSource: 3.5), 3.5))
        #expect(near(timeline.sourceTime(forOutput: 7.25), 7.25))
        #expect(timeline.sourceTime(forOutput: -1) == 0)
        #expect(timeline.sourceTime(forOutput: 99) == 10)
    }

    @Test func cutsAndSpeedsMapBothWays() {
        // 0–4 at 1×, cut 4–6, 6–10 at 2×.
        let timeline = StudioTimeline(clips: [Clip(start: 0, end: 4), Clip(start: 6, end: 10, speed: 2)], sourceDuration: 12)
        #expect(near(timeline.outputDuration, 6))
        #expect(timeline.outputTime(forSource: 5) == nil)
        #expect(near(timeline.nearestOutputTime(forSource: 5), 4))
        #expect(near(timeline.outputTime(forSource: 8), 5))
        #expect(near(timeline.sourceTime(forOutput: 5), 8))
        #expect(near(timeline.sourceTime(forOutput: 4), 6))
        // Trimmed tail and the cut are reported as removed.
        #expect(timeline.removedRanges == [4...6, 10...12])
        // Round trip everywhere that isn't cut.
        for source in stride(from: 0.0, through: 10, by: 0.25) where !(4..<6).contains(source) {
            let output = timeline.outputTime(forSource: source)
            #expect(near(output.map { timeline.sourceTime(forOutput: $0) }, source))
        }
    }

    @Test func overlappingClipsAreSanitised() {
        let timeline = StudioTimeline(clips: [Clip(start: 5, end: 9), Clip(start: 0, end: 6), Clip(start: 8, end: 20)], sourceDuration: 10)
        #expect(timeline.clips.map(\.start) == [0, 6, 9])
        #expect(timeline.clips.map(\.end) == [6, 9, 10])
    }

    @Test func splitKeepsSpeedAndRefusesEdges() {
        var timeline = StudioTimeline(clips: [Clip(start: 0, end: 10, speed: 2)], sourceDuration: 10)
        let didSplit = timeline.split(atSource: 4)
        #expect(didSplit)
        #expect(timeline.clips.count == 2)
        #expect(timeline.clips[1].start == 4 && timeline.clips[1].speed == 2)
        let nearEdge = timeline.split(atSource: 4.05), atStart = timeline.split(atSource: 0)
        #expect(!nearEdge && !atStart)
        #expect(near(timeline.outputDuration, 5))
    }

    @Test func splitInACutDoesNothing() {
        var timeline = StudioTimeline(clips: [Clip(start: 0, end: 2), Clip(start: 5, end: 8)], sourceDuration: 8)
        let didSplit = timeline.split(atSource: 3)
        #expect(!didSplit)
        #expect(timeline.clips.count == 2)
    }

    @Test func deleteRangeShortensAndSplits() {
        var timeline = StudioTimeline(clips: [Clip(start: 0, end: 10)], sourceDuration: 10)
        let id = timeline.clips[0].id
        timeline.delete(sourceRange: 3...5)
        #expect(timeline.clips.count == 2)
        #expect(timeline.clips[0].id == id && timeline.clips[0].end == 3)
        #expect(timeline.clips[1].start == 5 && timeline.clips[1].id != id)
        #expect(near(timeline.outputDuration, 8))
        timeline.delete(sourceRange: 0...4)
        #expect(timeline.clips.count == 1 && timeline.clips[0].start == 5)
    }

    @Test func deleteClipLeavesACut() {
        var timeline = StudioTimeline(clips: [Clip(start: 0, end: 3), Clip(start: 3, end: 6)], sourceDuration: 6)
        timeline.deleteClip(id: timeline.clips[0].id)
        #expect(timeline.removedRanges == [0...3])
        #expect(near(timeline.sourceTime(forOutput: 0), 3))
    }

    @Test func speedPresetsCycle() {
        #expect(StudioTimeline.nextSpeed(after: 1) == 1.5)
        #expect(StudioTimeline.nextSpeed(after: 1.5) == 2)
        #expect(StudioTimeline.nextSpeed(after: 2) == 4)
        #expect(StudioTimeline.nextSpeed(after: 4) == 1)
        var timeline = StudioTimeline(clips: [Clip(start: 0, end: 8)], sourceDuration: 8)
        timeline.setSpeed(4, clipID: timeline.clips[0].id)
        #expect(timeline.outputDuration == 2)
        timeline.setSpeed(0, clipID: timeline.clips[0].id)
        #expect(timeline.outputDuration == 2)
    }

    @Test func trimClipsEveryClip() {
        var timeline = StudioTimeline(clips: [Clip(start: 0, end: 4), Clip(start: 5, end: 10)], sourceDuration: 10)
        timeline.trim(start: 1, end: 7)
        #expect(timeline.clips.map(\.start) == [1, 5])
        #expect(timeline.clips.map(\.end) == [4, 7])
        timeline.trim(start: 4.5, end: 4.8)
        #expect(timeline.clips.isEmpty)
        #expect(timeline.outputDuration == 0)
    }

    @Test func movingEdgesRespectsNeighbours() {
        var timeline = StudioTimeline(clips: [Clip(start: 1, end: 4), Clip(start: 6, end: 9)], sourceDuration: 10)
        let first = timeline.clips[0].id, second = timeline.clips[1].id
        timeline.moveEdge(clipID: first, leading: true, to: -3)
        #expect(timeline.clips[0].start == 0)
        timeline.moveEdge(clipID: first, leading: false, to: 7)
        #expect(timeline.clips[0].end == 6)
        timeline.moveEdge(clipID: second, leading: false, to: 20)
        #expect(timeline.clips[1].end == 10)
        timeline.moveEdge(clipID: second, leading: true, to: 50)
        #expect(near(timeline.clips[1].start, 10 - StudioTimeline.minimumClip))
    }
}

@Suite struct StudioTimecodeTests {
    @Test func formats() {
        #expect(StudioTimecode.precise(14.2) == "0:14.20")
        #expect(StudioTimecode.precise(38.049) == "0:38.04")
        #expect(StudioTimecode.precise(3725.5) == "1:02:05.50")
        #expect(StudioTimecode.precise(-3) == "0:00.00")
        #expect(StudioTimecode.short(14.26) == "0:14.2")
        #expect(StudioTimecode.ruler(40) == "0:40")
        #expect(StudioTimecode.ruler(600) == "10:00")
    }

    @Test func rulerStepKeepsLabelsApart() {
        #expect(StudioTimecode.rulerStep(pixelsPerSecond: 26) == 5)
        #expect(StudioTimecode.rulerStep(pixelsPerSecond: 200) == 0.5)
        #expect(StudioTimecode.rulerStep(pixelsPerSecond: 0.01) == 1200)
    }

    @Test func wholeRecordingClipKeepsItsIdentity() {
        // An edit without clips gets the same stand-in clip every time the timeline is rebuilt,
        // so a speed change or a selection made on it still finds it.
        let first = StudioTimeline(clips: [], sourceDuration: 12)
        let second = StudioTimeline(clips: [], sourceDuration: 12)
        #expect(first.clips.map(\.id) == second.clips.map(\.id))
        var timeline = first
        timeline.setSpeed(2, clipID: second.clips[0].id)
        #expect(timeline.clips[0].speed == 2)
        #expect(timeline.outputDuration == 6)
    }
}
