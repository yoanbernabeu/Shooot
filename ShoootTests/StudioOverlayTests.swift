import CoreGraphics
import CoreImage
import Foundation
import Testing

@Suite struct StudioOverlayTests {
    private let content = CGRect(x: 100, y: 50, width: 800, height: 450)

    // MARK: - Placement

    @Test func overlaysSitCentredNearTheChosenEdge() {
        let size = CGSize(width: 200, height: 40)
        let bottom = StudioOverlayPlacement.rect(size: size, content: content, position: .bottom, offset: 0, margin: 16, avoid: nil)
        #expect(bottom == CGRect(x: 400, y: 66, width: 200, height: 40))
        let above = StudioOverlayPlacement.rect(size: size, content: content, position: .bottom, offset: 50, margin: 16, avoid: nil)
        #expect(above.minY == 116)
        let top = StudioOverlayPlacement.rect(size: size, content: content, position: .top, offset: 0, margin: 16, avoid: nil)
        #expect(top.maxY == content.maxY - 16)
    }

    @Test func overlaysSlideAwayFromTheCamera() {
        // Bubble at the bottom centre-left, overlapping the centred caption.
        let camera = CGRect(x: 300, y: 40, width: 160, height: 160)
        let size = CGSize(width: 200, height: 40)
        let rect = StudioOverlayPlacement.rect(size: size, content: content, position: .bottom, offset: 0, margin: 16, avoid: camera)
        #expect(!rect.intersects(camera))
        #expect(rect.minY == 66)
        #expect(rect.minX >= camera.maxX)

        // No room on either side: it goes above the bubble.
        let wide = CGSize(width: 700, height: 40)
        let lifted = StudioOverlayPlacement.rect(size: wide, content: content, position: .bottom, offset: 0, margin: 16, avoid: camera)
        #expect(lifted.minY >= camera.maxY)
        #expect(!lifted.intersects(camera))
    }

    @Test func overlaysKeepTheirPlaceWhenTheCameraIsElsewhere() {
        let camera = CGRect(x: 760, y: 360, width: 120, height: 120)
        let size = CGSize(width: 200, height: 40)
        let rect = StudioOverlayPlacement.rect(size: size, content: content, position: .bottom, offset: 0, margin: 16, avoid: camera)
        #expect(rect.midX == content.midX)
    }

    // MARK: - Rendering

    @Test func pillAndCaptionRenderAtTheirSize() {
        let pill = StudioOverlayRenderer.keystrokePill(caps: ["⇧", "⌘", "4"], fontSize: 26)
        #expect(pill != nil)
        #expect(abs((pill?.extent.height ?? 0) - StudioOverlayMetrics.pillHeight(fontSize: 26)) <= 1)
        let wider = StudioOverlayRenderer.keystrokePill(caps: ["⌃", "⌥", "⇧", "⌘", "K"], fontSize: 26)
        #expect((wider?.extent.width ?? 0) > (pill?.extent.width ?? 0))
        #expect(StudioOverlayRenderer.keystrokePill(caps: [], fontSize: 26) != nil)

        let one = StudioOverlayRenderer.captionBox(lines: ["Hello"], fontSize: 30, maxWidth: 600)
        let two = StudioOverlayRenderer.captionBox(lines: ["Hello", "world"], fontSize: 30, maxWidth: 600)
        #expect((two?.extent.height ?? 0) > (one?.extent.height ?? 0))
        let squeezed = StudioOverlayRenderer.captionBox(lines: ["Hello world, this is a long caption line"], fontSize: 30, maxWidth: 400)
        #expect((squeezed?.extent.width ?? .infinity) <= 400)
        #expect(StudioOverlayRenderer.captionBox(lines: [], fontSize: 30, maxWidth: 300) == nil)
    }

    @Test func textImagesAreCached() {
        let images = StudioTextImages()
        var renders = 0
        for _ in 0..<3 {
            _ = images.image("key") {
                renders += 1
                return CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 4, height: 4))
            }
        }
        #expect(renders == 1)
    }

    @Test func keystrokeOverlayShowsOnlyWhileAKeyIsOnScreen() {
        let items = KeystrokeDisplay.items([RecordingEvents.Keystroke(t: 1, kind: .shortcut, label: "⌘K")], showTyping: false)
        let overlay = KeystrokeOverlay(items: items, position: .bottom, fontSize: 20, avoid: nil, images: StudioTextImages())
        #expect(overlay.image(for: frame(at: 0.5)) == nil)
        let image = overlay.image(for: frame(at: 1.5))
        #expect(image != nil)
        if let image {
            #expect(content.contains(image.extent))
            #expect(abs(image.extent.midX - content.midX) <= 1)
        }
    }

    @Test func captionOverlaySitsAboveTheKeystrokes() {
        let captions = [StudioEdit.Caption(start: 0, end: 2, text: "Hello there")]
        let overlay = CaptionOverlay(captions: captions, position: .bottom, fontSize: 24, offset: 60, avoid: nil, images: StudioTextImages())
        let image = overlay.image(for: frame(at: 1))
        #expect((image?.extent.minY ?? 0) >= content.minY + 60)
        #expect(overlay.image(for: frame(at: 3)) == nil)
    }

    private func frame(at time: Double) -> StudioFrameContext {
        StudioFrameContext(
            sourceTime: time, outputTime: time, previousSourceTime: time, isContinuous: true,
            previousViewport: .full, viewport: .full,
            layout: StudioLayout(aspect: .wide, style: StudioEdit.Style(), source: CGSize(width: 1600, height: 900), shortSide: 600),
            contentRect: content, pixelsPerPoint: 1
        )
    }

    // MARK: - Motion blur

    private let area = CGSize(width: 1000, height: 600)

    @Test func stillOrSlowViewportsAreNotBlurred() {
        #expect(StudioMotionBlur.motion(from: .full, to: .full, size: area) == .still)
        let a = Viewport(center: CGPoint(x: 0.5, y: 0.5), scale: 2)
        let b = Viewport(center: CGPoint(x: 0.5005, y: 0.5), scale: 2)
        #expect(StudioMotionBlur.motion(from: a, to: b, size: area) == .still)
    }

    @Test func pansBlurAgainstTheirDirection() {
        // The view moves right: the recording slides left on screen.
        let a = Viewport(center: CGPoint(x: 0.4, y: 0.5), scale: 2)
        let b = Viewport(center: CGPoint(x: 0.42, y: 0.5), scale: 2)
        guard case let .pan(dx, dy) = StudioMotionBlur.motion(from: a, to: b, size: area) else {
            Issue.record("Expected a pan")
            return
        }
        #expect(abs(dx + 40) < 0.5)
        #expect(abs(dy) < 1e-6)
    }

    @Test func zoomsBlurAroundTheirFixedPoint() {
        // Zooming in on the top-left quarter: the top-left corner stays put.
        let a = Viewport.clamped(center: CGPoint(x: 0.5, y: 0.5), scale: 1)
        let b = Viewport(center: CGPoint(x: 0.48, y: 0.48), scale: 1.04)
        guard case let .zoom(center, amount) = StudioMotionBlur.motion(from: a, to: b, size: area) else {
            Issue.record("Expected a zoom")
            return
        }
        #expect(amount > 2)
        #expect(center.x < 0.2 && center.y < 0.2)
    }

    @Test func blurIsCappedAndSkippedAcrossCuts() {
        let effect = StudioMotionBlur()
        let image = CIImage(color: .gray).cropped(to: content)
        var context = frame(at: 1)
        context.previousViewport = Viewport(center: CGPoint(x: 0.25, y: 0.5), scale: 2)
        context.viewport = Viewport(center: CGPoint(x: 0.75, y: 0.5), scale: 2)
        context.isContinuous = false
        #expect(effect.apply(to: image, frame: context) === image)
        context.isContinuous = true
        let blurred = effect.apply(to: image, frame: context)
        #expect(blurred !== image)
        #expect(blurred.extent == content)
        #expect(StudioMotionBlur.cap(for: content.size) <= min(content.width, content.height) * 0.02 + 1e-9)
    }

    /// Frame-by-frame blur over a typical 0.6 s zoom transition, sampled exactly like the
    /// compositor does (previous frame one output frame earlier, mapped through the timeline).
    @Test(arguments: [(30, false), (60, false), (30, true), (60, true)])
    func zoomTransitionBlurStaysSubtle(fps: Int, trimmed: Bool) {
        let size = CGSize(width: 864, height: 486) // 960×540 frame minus its padding.
        let segment = StudioEdit.ZoomSegment(start: 2, end: 5, scale: 2, target: .point(x: 0.3, y: 0.35), transition: 0.6)
        let zoom = ZoomPath(segments: [segment]) { _ in nil }
        let clips = trimmed
            ? [StudioEdit.Clip(start: 1.3, end: 3, speed: 2), StudioEdit.Clip(start: 4.6, end: 6)]
            : [StudioEdit.Clip(start: 0, end: 6)]
        let timeline = StudioTimeline(clips: clips, sourceDuration: 6)
        let cap = StudioMotionBlur.cap(for: size)
        let frameDuration = 1 / Double(fps)
        var blurred = 0
        for frame in 0..<Int(timeline.outputDuration * Double(fps)) {
            let output = Double(frame) * frameDuration
            let source = timeline.sourceTime(forOutput: output)
            let previous = timeline.sourceTime(forOutput: max(0, output - frameDuration))
            guard timeline.clipIndex(atSource: previous) == timeline.clipIndex(atSource: source),
                  let blur = StudioMotionBlur.blur(from: zoom.viewport(at: previous), to: zoom.viewport(at: source), size: size)
            else { continue }
            blurred += 1
            #expect(blur.length <= cap + 1e-9)
            if case let .radial(center, amount, length) = blur {
                // The filter's own amount, converted back to pixels at the farthest corner.
                let smear = amount * StudioMotionBlur.zoomBlurSpread * StudioMotionBlur.farthestCorner(from: center, size: size)
                #expect(abs(smear - length) < 1e-6)
                #expect(amount < 1.5)
            }
        }
        #expect(blurred > 0)
        #expect(cap <= min(size.width, size.height) * 0.02 + 1e-9)
    }

    /// Checks `zoomBlurSpread` against Core Image itself: a thin line near the frame edge
    /// must not smear further than the cap.
    @Test func zoomBlurAmountMatchesCoreImage() throws {
        let size = CGSize(width: 960, height: 540)
        let rect = CGRect(origin: .zero, size: size)
        let cap = StudioMotionBlur.cap(for: size)
        let from = Viewport.full
        let to = Viewport(center: CGPoint(x: 0.5, y: 0.5), scale: 1.08)
        guard case let .radial(center, amount, length)? = StudioMotionBlur.blur(from: from, to: to, size: size) else {
            Issue.record("Expected a zoom blur")
            return
        }
        #expect(length == cap)
        let lineX = 900
        let line = CIImage(color: .white).cropped(to: CGRect(x: lineX, y: 0, width: 1, height: Int(size.height)))
        let image = line.composited(over: CIImage(color: .black).cropped(to: rect))
        let blurred = image.clampedToExtent().applyingFilter("CIZoomBlur", parameters: [
            kCIInputCenterKey: CIVector(x: center.x * size.width, y: (1 - center.y) * size.height),
            kCIInputAmountKey: amount,
        ]).cropped(to: rect)
        let width = Int(size.width)
        var row = [UInt8](repeating: 0, count: width * 4)
        CIContext().render(blurred, toBitmap: &row, rowBytes: width * 4, bounds: CGRect(x: 0, y: Int(size.height) / 2, width: width, height: 1), format: .RGBA8, colorSpace: nil)
        let lit = (0..<width).filter { row[$0 * 4] > 3 }
        let spread = CGFloat((lit.max() ?? lineX) - (lit.min() ?? lineX))
        // The line sits 420 px from the centre, the farthest corner ~551 px: shorter smear.
        #expect(spread <= cap + 2)
        #expect(spread >= 2)
    }
}
