import CoreGraphics
import Foundation
import Testing

@Suite struct RecordingEventMathTests {
    typealias Sample = RecordingEvents.CursorSample
    typealias Click = RecordingEvents.Click

    // MARK: Coordinates

    @Test func normalisesWithATopLeftOrigin() {
        let content = CGRect(x: 100, y: 200, width: 400, height: 200)
        #expect(RecordingEventMath.normalise(CGPoint(x: 100, y: 400), in: content) == CGPoint(x: 0, y: 0))
        #expect(RecordingEventMath.normalise(CGPoint(x: 500, y: 200), in: content) == CGPoint(x: 1, y: 1))
        #expect(RecordingEventMath.normalise(CGPoint(x: 300, y: 350), in: content) == CGPoint(x: 0.5, y: 0.25))
    }

    @Test func positionsOutsideTheContentGoBeyondTheUnitSquare() {
        let content = CGRect(x: 0, y: 0, width: 100, height: 100)
        let point = RecordingEventMath.normalise(CGPoint(x: -10, y: 110), in: content)
        #expect(point.x < 0 && point.y < 0)
    }

    @Test func normalisesOnASecondaryDisplayBelowTheMainOne() {
        // Display under the main one: negative Cocoa y.
        let screen = CGRect(x: 0, y: -1080, width: 1920, height: 1080)
        #expect(RecordingEventMath.normalise(CGPoint(x: 960, y: -540), in: screen) == CGPoint(x: 0.5, y: 0.5))
    }

    @Test func emptyContentNormalisesToZero() {
        #expect(RecordingEventMath.normalise(CGPoint(x: 5, y: 5), in: .zero) == .zero)
    }

    @Test func quartzWindowRectsFlipToCocoa() {
        // 1000 × 600 window, 100 pt from the top of a 982 pt high main display.
        let quartz = CGRect(x: 50, y: 100, width: 1000, height: 600)
        #expect(RecordingEventMath.cocoaRect(fromQuartz: quartz, mainDisplayHeight: 982) == CGRect(x: 50, y: 282, width: 1000, height: 600))
    }

    // MARK: Clicks

    @Test func plainClicksHaveNoEnd() {
        #expect(RecordingEventMath.clickEnd(down: 1, up: 1.08, distance: 1) == nil)
    }

    @Test func dragsAndLongPressesKeepTheirEnd() {
        #expect(RecordingEventMath.clickEnd(down: 1, up: 1.1, distance: 40) == 1.1)
        #expect(RecordingEventMath.clickEnd(down: 1, up: 1.5, distance: 0) == 1.5)
        #expect(RecordingEventMath.clickEnd(down: 2, up: 1, distance: 40) == nil)
    }

    // MARK: Thinning

    @Test func keepsOnlySamplesThatChange() {
        var track = PointerTrack()
        track.add(t: 0, position: CGPoint(x: 0.5, y: 0.5), image: 0)
        track.add(t: 0.01, position: CGPoint(x: 0.5, y: 0.5), image: 0)
        track.add(t: 0.02, position: CGPoint(x: 0.5, y: 0.5), image: nil)
        track.add(t: 0.03, position: CGPoint(x: 0.6, y: 0.5), image: 0)
        track.add(t: 0.04, position: CGPoint(x: 0.6, y: 0.5), image: 1)
        #expect(track.samples == [
            Sample(t: 0, x: 0.5, y: 0.5, image: 0),
            Sample(t: 0.03, x: 0.6, y: 0.5, image: nil),
            Sample(t: 0.04, x: 0.6, y: 0.5, image: 1),
        ])
    }

    @Test func theFirstSampleIsAlwaysKept() {
        var track = PointerTrack()
        track.add(t: 3, position: .zero, image: nil)
        #expect(track.samples == [Sample(t: 3, x: 0, y: 0, image: nil)])
    }

    // MARK: Deduplication

    @Test func identicalShapesShareAnIndex() {
        var catalog = CursorImageCatalog<String>()
        let arrow = catalog.index(for: "arrow")
        let ibeam = catalog.index(for: "ibeam")
        let again = catalog.index(for: "arrow")
        #expect(arrow.index == 0 && arrow.isNew)
        #expect(ibeam.index == 1 && ibeam.isNew)
        #expect(again.index == 0 && !again.isNew)
        #expect(catalog.count == 2)
        #expect(catalog.existingIndex(for: "ibeam") == 1)
        #expect(catalog.existingIndex(for: "hand") == nil)
    }

    // MARK: Source time

    @Test func samplesAreShiftedToTheStudioClock() {
        let samples = [Sample(t: 100.5, x: 0.1, y: 0.1, image: 0), Sample(t: 101, x: 0.2, y: 0.2, image: nil)]
        #expect(RecordingEventMath.rebase(samples, origin: 100) == [
            Sample(t: 0.5, x: 0.1, y: 0.1, image: 0), Sample(t: 1, x: 0.2, y: 0.2, image: nil),
        ])
    }

    @Test func theLastSampleBeforeTheVideoBecomesTheStartPosition() {
        let samples = [
            Sample(t: 99, x: 0.1, y: 0.1, image: 2),
            Sample(t: 99.5, x: 0.3, y: 0.3, image: nil),
            Sample(t: 100.25, x: 0.4, y: 0.4, image: nil),
        ]
        #expect(RecordingEventMath.rebase(samples, origin: 100) == [
            Sample(t: 0, x: 0.3, y: 0.3, image: 2),
            Sample(t: 0.25, x: 0.4, y: 0.4, image: nil),
        ])
    }

    @Test func aStillPointerStillHasAStartPosition() {
        let samples = [Sample(t: 98, x: 0.7, y: 0.2, image: 1)]
        #expect(RecordingEventMath.rebase(samples, origin: 100) == [Sample(t: 0, x: 0.7, y: 0.2, image: 1)])
    }

    @Test func aSampleExactlyAtZeroWinsAndInheritsTheShape() {
        let samples = [Sample(t: 99, x: 0.1, y: 0.1, image: 3), Sample(t: 100, x: 0.2, y: 0.2, image: nil)]
        #expect(RecordingEventMath.rebase(samples, origin: 100) == [Sample(t: 0, x: 0.2, y: 0.2, image: 3)])
    }

    @Test func clicksBeforeTheVideoAreDropped() {
        let clicks = [
            Click(t: 99.9, x: 0, y: 0),
            Click(t: 101, x: 0.5, y: 0.5, button: .right, end: 102.5),
        ]
        #expect(RecordingEventMath.rebase(clicks, origin: 100) == [Click(t: 1, x: 0.5, y: 0.5, button: .right, end: 2.5)])
    }

    // MARK: Contract

    @Test func eventsRoundTripThroughJSON() throws {
        var events = RecordingEvents(pointSize: CGSize(width: 800, height: 600), pixelSize: CGSize(width: 1600, height: 1200))
        events.cursor = [Sample(t: 0, x: 0.5, y: 0.5, image: 0)]
        events.clicks = [Click(t: 1, x: 0.2, y: 0.3)]
        events.cursorImages = [RecordingEvents.CursorImage(file: "0.png", size: CGSize(width: 17, height: 23), hotSpot: CGPoint(x: 4, y: 4))]
        events.camera = RecordingEvents.CameraTrack(offset: -0.04, pixelSize: CGSize(width: 1920, height: 1080), mirrored: true, deviceName: "FaceTime HD Camera")
        events.audioOffset = 0.12
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("events-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try events.write(to: url)
        #expect(try RecordingEvents.load(from: url) == events)
    }

    // MARK: Resized window

    @Test func unchangedWindowMapsLikeTheContent() {
        let window = CGRect(x: 100, y: 100, width: 800, height: 600)
        let point = CGPoint(x: 300, y: 400)
        #expect(RecordingEventMath.normalise(point, inWindow: window, recordedSize: window.size)
            == RecordingEventMath.normalise(point, in: window))
    }

    @Test func widerWindowIsLetterboxedVertically() {
        // Recorded at 800 × 600, now 1600 × 600: scaled by 0.5 to 800 × 300, centred (75 pt bands).
        let window = CGRect(x: 0, y: 0, width: 1600, height: 600)
        let size = CGSize(width: 800, height: 600)
        let topLeft = RecordingEventMath.normalise(CGPoint(x: 0, y: 600), inWindow: window, recordedSize: size)
        #expect(abs(topLeft.x) < 1e-9 && abs(topLeft.y - 0.25) < 1e-9)
        let bottomRight = RecordingEventMath.normalise(CGPoint(x: 1600, y: 0), inWindow: window, recordedSize: size)
        #expect(abs(bottomRight.x - 1) < 1e-9 && abs(bottomRight.y - 0.75) < 1e-9)
        let centre = RecordingEventMath.normalise(CGPoint(x: 800, y: 300), inWindow: window, recordedSize: size)
        #expect(abs(centre.x - 0.5) < 1e-9 && abs(centre.y - 0.5) < 1e-9)
    }

    @Test func smallerWindowIsScaledUpAndPillarboxed() {
        // Recorded at 800 × 600, now 300 × 600: scaled by 1 to 300 × 600, centred (250 pt bands).
        let window = CGRect(x: 50, y: 50, width: 300, height: 600)
        let size = CGSize(width: 800, height: 600)
        let topLeft = RecordingEventMath.normalise(CGPoint(x: 50, y: 650), inWindow: window, recordedSize: size)
        #expect(abs(topLeft.x - 250.0 / 800) < 1e-9 && abs(topLeft.y) < 1e-9)
        let fitted = RecordingEventMath.fittedRect(CGSize(width: 200, height: 100), in: CGSize(width: 800, height: 600))
        #expect(fitted == CGRect(x: 0, y: 100, width: 800, height: 400))
    }
}
