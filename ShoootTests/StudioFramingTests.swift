import CoreGraphics
import Foundation
import Testing

@Suite struct StudioFramingTests {
    private let landscape = CGSize(width: 2560, height: 1504)
    private let portrait = CGSize(width: 1000, height: 1800)

    // MARK: - Choice

    @Test func fillsOnlyWhenFrameAndRecordingDisagreeStrongly() {
        #expect(StudioEdit.automaticFraming(frame: .vertical, source: landscape) == .fill)
        #expect(StudioEdit.automaticFraming(frame: .wide, source: portrait) == .fill)
        #expect(StudioEdit.automaticFraming(frame: .wide, source: landscape) == .fit)
        #expect(StudioEdit.automaticFraming(frame: .square, source: landscape) == .fit)
        #expect(StudioEdit.automaticFraming(frame: .vertical, source: portrait) == .fit)
        // Nearly square recordings keep fitting.
        #expect(StudioEdit.automaticFraming(frame: .vertical, source: CGSize(width: 1100, height: 1000)) == .fit)
        #expect(StudioEdit.automaticFraming(frame: .original, source: landscape) == .fit)
    }

    @Test func theUsersChoiceWinsExceptForOriginal() {
        var edit = StudioEdit()
        edit.frame = .vertical
        #expect(edit.resolvedFraming(source: landscape) == .fill)
        edit.framing = .fit
        #expect(edit.resolvedFraming(source: landscape) == .fit)
        edit.frame = .wide
        edit.framing = .fill
        #expect(edit.resolvedFraming(source: landscape) == .fill)
        edit.frame = .original
        #expect(edit.resolvedFraming(source: landscape) == .fit)
    }

    @Test func framingDecodesTolerantly() throws {
        let decoder = JSONDecoder()
        #expect(try decoder.decode(StudioEdit.self, from: Data("{}".utf8)).framing == nil)
        #expect(try decoder.decode(StudioEdit.self, from: Data(#"{"framing":"fill"}"#.utf8)).framing == .fill)
        #expect(try decoder.decode(StudioEdit.self, from: Data(#"{"framing":"stretch","frame":"vertical"}"#.utf8)).framing == nil)
        var edit = StudioEdit()
        edit.framing = .fit
        #expect(try decoder.decode(StudioEdit.self, from: edit.encoded()).framing == .fit)
    }

    // MARK: - Layout

    @Test func fillCoversThePaddedFrameWithAWindowOfItsShape() {
        let style = StudioEdit.Style()
        let layout = StudioLayout(aspect: .vertical, style: style, source: landscape, shortSide: 1080, framing: .fill)
        let padding = (style.padding * 1080).rounded()
        #expect(layout.content == CGRect(x: padding, y: padding, width: 1080 - 2 * padding, height: 1920 - 2 * padding))
        // The window shows the recording at the content's aspect, full height.
        let extent = layout.cropExtent
        #expect(extent.height == 1)
        let shown = (extent.width * landscape.width) / (extent.height * landscape.height)
        #expect(abs(shown - layout.content.width / layout.content.height) < 1e-6)

        let fit = StudioLayout(aspect: .vertical, style: style, source: landscape, shortSide: 1080, framing: .fit)
        #expect(fit.cropExtent == CGSize(width: 1, height: 1))
        #expect(fit.content.width * fit.content.height < layout.content.width * layout.content.height / 2)
        // "Original" never crops.
        #expect(StudioLayout(aspect: .original, style: style, source: landscape, shortSide: 1080, framing: .fill).cropExtent == CGSize(width: 1, height: 1))
    }

    @Test func nativeSizeAccountsForTheCrop() {
        let style = StudioEdit.Style()
        let fill = StudioLayout.nativeShortSide(aspect: .vertical, style: style, source: landscape, framing: .fill)
        let fit = StudioLayout.nativeShortSide(aspect: .vertical, style: style, source: landscape, framing: .fit)
        // Filling shows fewer recorded pixels per output pixel: a smaller native size.
        #expect(fill < fit)
        let layout = StudioLayout(aspect: .vertical, style: style, source: landscape, shortSide: fill, framing: .fill)
        #expect(abs(layout.content.width - layout.cropExtent.width * landscape.width) <= 4)
    }

    // MARK: - Crop window

    private let extent = CGSize(width: 0.3, height: 1)

    private func inside(_ viewport: Viewport) -> Bool {
        let rect = viewport.rect
        return rect.minX >= -1e-9 && rect.minY >= -1e-9 && rect.maxX <= 1 + 1e-9 && rect.maxY <= 1 + 1e-9
    }

    @Test func cropWindowFollowsThePointerInsideTheRecording() {
        // The pointer jumps from the left to the right edge at t = 2.
        let path = ZoomPath(segments: [], extent: extent, duration: 6) { t in CGPoint(x: t < 2 ? 0.1 : 0.95, y: 0.5) }
        let start = path.viewport(at: 1)
        #expect(abs(start.rect.width - 0.3) < 1e-9 && abs(start.rect.height - 1) < 1e-9)
        #expect(abs(start.center.x - 0.15) < 1e-6) // clamped to the left edge
        let end = path.viewport(at: 5.5)
        #expect(abs(end.center.x - 0.85) < 0.01) // reached the right edge
        // Glides rather than jumps.
        var previous = path.viewport(at: 2).center.x
        for step in 1...200 {
            let viewport = path.viewport(at: 2 + Double(step) / 100)
            #expect(inside(viewport))
            #expect(abs(viewport.center.x - previous) < 0.03)
            previous = viewport.center.x
        }
    }

    @Test func cropWindowWithoutPointerStaysCentred() {
        let path = ZoomPath(segments: [], extent: extent, duration: 3) { _ in nil }
        #expect(path.viewport(at: 1) == Viewport(center: CGPoint(x: 0.5, y: 0.5), scale: 1, extent: extent))
    }

    @Test func zoomsKeepTheFramesShapeAndReturnToTheCropWindow() {
        let segment = StudioEdit.ZoomSegment(start: 2, end: 5, scale: 2, target: .point(x: 0.7, y: 0.3), transition: 0.5)
        let path = ZoomPath(segments: [segment], extent: extent, duration: 8) { _ in CGPoint(x: 0.2, y: 0.5) }
        let held = path.viewport(at: 3.5)
        #expect(abs(held.rect.width - 0.15) < 1e-9 && abs(held.rect.height - 0.5) < 1e-9)
        #expect(abs(held.center.x - 0.7) < 1e-9 && abs(held.center.y - 0.3) < 1e-9)
        #expect(path.viewport(at: 6) == path.base(at: 6))
        for step in 0...800 { #expect(inside(path.viewport(at: Double(step) / 100))) }
    }
}
