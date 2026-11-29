import AVFoundation
import CoreImage
import Foundation
import ImageIO
import Testing

/// End-to-end checks of the rendering path on a synthesised recording: composition,
/// compositor (the very code the preview uses) and exporter.
@Suite(.serialized) struct StudioRenderTests {
    private let green = StudioFixture.Color(r: 20, g: 200, b: 60)

    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ShoootStudioTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func plan(edit: StudioEdit, events: RecordingEvents, sources: StudioSources, shortSide: Int = 360) -> StudioRenderPlan {
        let layout = StudioLayout(edit: edit, source: events.pixelSize, shortSide: shortSide)
        let background = StudioFixture.solidImage(width: Int(layout.canvas.width), height: Int(layout.canvas.height), color: green)
        let arrow = StudioFixture.solidImage(width: 8, height: 12, color: StudioFixture.Color(r: 255, g: 255, b: 255)).map {
            StudioCursorSprite(image: $0, size: CGSize(width: 8, height: 12), hotSpot: .zero)
        }
        return StudioRenderPlan(
            layout: layout, edit: edit, events: events, sourceDuration: sources.duration,
            backdrop: StudioRenderPlan.makeBackdrop(layout: layout, style: edit.style, background: background), cursor: CursorPath(events: events, smoothing: edit.cursor.smoothing),
            cursorSprites: [], defaultCursor: arrow, hasCamera: sources.cameraTrack != nil
        )
    }

    /// RGBA bytes of a rendered image (top row first).
    private func pixels(of image: CIImage, size: CGSize) -> (data: [UInt8], width: Int, height: Int) {
        let width = Int(size.width), height = Int(size.height)
        var data = [UInt8](repeating: 0, count: width * height * 4)
        StudioCompositor.context.render(image, toBitmap: &data, rowBytes: width * 4, bounds: CGRect(origin: .zero, size: size), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return (data, width, height)
    }

    private func color(_ p: (data: [UInt8], width: Int, height: Int), x: Int, y: Int) -> (Int, Int, Int) {
        let o = (y * p.width + x) * 4
        return (Int(p.data[o]), Int(p.data[o + 1]), Int(p.data[o + 2]))
    }

    @Test func composesBackgroundContentAndZoom() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = try await StudioFixture.make(in: root)
        let sources = try await StudioSources.load(bundle)
        let events = try JSONDecoder().decode(RecordingEvents.self, from: Data(contentsOf: bundle.events))
        #expect(abs(sources.duration - 2) < 0.05)

        var edit = StudioEdit(sourceDuration: sources.duration)
        edit.style.shadow = 0
        let renderPlan = plan(edit: edit, events: events, sources: sources)
        let frame = try await AVAssetImageGenerator(asset: sources.screenAsset).image(at: CMTime(value: 1, timescale: 2)).image
        let image = StudioCompositor.compose(plan: renderPlan, screen: CIImage(cgImage: frame), camera: nil, outputTime: 0.2, frameDuration: 1.0 / 60)
        let rendered = pixels(of: image, size: renderPlan.layout.canvas)
        #expect(renderPlan.layout.canvas == CGSize(width: 640, height: 360))

        // Corner: background. Content left: red. Content right: blue.
        let corner = color(rendered, x: 3, y: 3)
        #expect(corner.1 > 150 && corner.0 < 80)
        let content = renderPlan.layout.content
        let left = color(rendered, x: Int(content.minX + content.width * 0.1), y: Int(content.midY))
        #expect(left.0 > 150 && left.2 < 90)
        let right = color(rendered, x: Int(content.minX + content.width * 0.9), y: Int(content.midY))
        #expect(right.2 > 150 && right.0 < 90)

        // Zoomed 2× on the right half: the whole content turns blue.
        edit.zoom.segments = [StudioEdit.ZoomSegment(start: 0, end: 2, scale: 2, target: .point(x: 0.9, y: 0.5), transition: 0.1)]
        let zoomed = plan(edit: edit, events: events, sources: sources)
        let zoomedImage = StudioCompositor.compose(plan: zoomed, screen: CIImage(cgImage: frame), camera: nil, outputTime: 1.0, frameDuration: 1.0 / 60)
        let zoomedPixels = pixels(of: zoomedImage, size: zoomed.layout.canvas)
        // Sampled above the pointer, which sits on the left edge at that moment.
        let zoomedLeft = color(zoomedPixels, x: Int(content.minX + content.width * 0.1), y: Int(content.minY + content.height * 0.2))
        #expect(zoomedLeft.2 > 150 && zoomedLeft.0 < 90)
    }

    @Test func drawsTheCursorWhereThePointerIs() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = try await StudioFixture.make(in: root)
        let sources = try await StudioSources.load(bundle)
        let events = try JSONDecoder().decode(RecordingEvents.self, from: Data(contentsOf: bundle.events))
        var edit = StudioEdit(sourceDuration: sources.duration)
        edit.cursor.smoothing = .off
        edit.cursor.clickEffect = false
        let renderPlan = plan(edit: edit, events: events, sources: sources)
        let frame = try await AVAssetImageGenerator(asset: sources.screenAsset).image(at: .zero).image
        // At t = 0 the pointer is at (0.25, 0.5): the sprite's top-left corner (hot spot).
        let image = StudioCompositor.compose(plan: renderPlan, screen: CIImage(cgImage: frame), camera: nil, outputTime: 0, frameDuration: 1.0 / 60)
        let rendered = pixels(of: image, size: renderPlan.layout.canvas)
        let content = renderPlan.layout.content
        let tip = color(rendered, x: Int(content.minX + content.width * 0.25) + 2, y: Int(content.midY) + 2)
        #expect(tip.0 > 220 && tip.1 > 220 && tip.2 > 220)

        edit.cursor.visible = false
        let hidden = plan(edit: edit, events: events, sources: sources)
        let hiddenPixels = pixels(of: StudioCompositor.compose(plan: hidden, screen: CIImage(cgImage: frame), camera: nil, outputTime: 0, frameDuration: 1.0 / 60), size: hidden.layout.canvas)
        let noTip = color(hiddenPixels, x: Int(content.minX + content.width * 0.25) + 2, y: Int(content.midY) + 2)
        #expect(noTip.1 < 120)
    }

    @Test func exportsCutsAndSpeedWithCamera() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = try await StudioFixture.make(in: root, camera: true)
        let sources = try await StudioSources.load(bundle)
        let events = try JSONDecoder().decode(RecordingEvents.self, from: Data(contentsOf: bundle.events))
        #expect(sources.cameraTrack != nil)

        var edit = StudioEdit(sourceDuration: sources.duration)
        edit.clips = [StudioEdit.Clip(start: 0, end: 1), StudioEdit.Clip(start: 1.5, end: 2, speed: 2)]
        edit.frame = .square
        let renderPlan = plan(edit: edit, events: events, sources: sources, shortSide: 300)
        #expect(renderPlan.camera != nil)
        let box = StudioPlanBox(renderPlan)
        let composition = try StudioComposition.build(
            sources: sources, timeline: renderPlan.timeline, audioOffset: 0,
            cameraOffset: events.camera?.offset, plan: box, frameRate: 30
        )
        #expect(abs(composition.asset.duration.seconds - 1.25) < 0.02)

        let output = root.appendingPathComponent("out.mp4")
        try await StudioExporter.exportMP4(composition, fps: 30, to: output) { _ in }
        let exported = AVURLAsset(url: output)
        let duration = try await exported.load(.duration).seconds
        #expect(abs(duration - 1.25) < 0.1)
        let track = try #require(try await exported.loadTracks(withMediaType: .video).first)
        let size = try await track.load(.naturalSize)
        #expect(size == CGSize(width: 300, height: 300))

        // The camera bubble (yellow) sits in its corner of the exported frame.
        let generator = AVAssetImageGenerator(asset: exported)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let frame = try await generator.image(at: CMTime(value: 1, timescale: 2)).image
        let rect = renderPlan.layout.cameraRect(edit.camera)
        let rendered = pixels(of: CIImage(cgImage: frame), size: CGSize(width: frame.width, height: frame.height))
        let bubble = color(rendered, x: Int(rect.midX), y: Int(rect.midY))
        #expect(bubble.0 > 180 && bubble.1 > 160 && bubble.2 < 90)
    }

    @Test func exportsAGIF() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = try await StudioFixture.make(in: root, duration: 1)
        let sources = try await StudioSources.load(bundle)
        let events = try JSONDecoder().decode(RecordingEvents.self, from: Data(contentsOf: bundle.events))
        let edit = StudioEdit(sourceDuration: sources.duration)
        let renderPlan = plan(edit: edit, events: events, sources: sources, shortSide: 180)
        let composition = try StudioComposition.build(
            sources: sources, timeline: renderPlan.timeline, audioOffset: 0, cameraOffset: nil,
            plan: StudioPlanBox(renderPlan), frameRate: Int(RecordingMath.gifFrameRate)
        )
        let output = root.appendingPathComponent("out.gif")
        try await StudioExporter.exportGIF(composition, to: output) { _ in }
        let data = try Data(contentsOf: output)
        #expect(data.starts(with: Data("GIF89a".utf8)))
        // Straight from the compositor at the frame's size: 320 × 180.
        #expect(data[6] == 0x40 && data[7] == 0x01 && data[8] == 0xB4 && data[9] == 0x00)
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        // Frames whose content didn't change are merged; never more than 15 per second.
        #expect(CGImageSourceGetCount(source) <= 16)
    }

    @Test func fillsAVerticalFrameWithALandscapeRecording() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = try await StudioFixture.make(in: root)
        let sources = try await StudioSources.load(bundle)
        let events = try JSONDecoder().decode(RecordingEvents.self, from: Data(contentsOf: bundle.events))
        var edit = StudioEdit(sourceDuration: sources.duration)
        edit.frame = .vertical
        edit.style.shadow = 0
        #expect(edit.resolvedFraming(source: events.pixelSize) == .fill)
        let renderPlan = plan(edit: edit, events: events, sources: sources)
        let layout = renderPlan.layout
        // The recording covers the padded frame, not a strip in its middle.
        let padding = (edit.style.padding * layout.canvas.width).rounded()
        #expect(abs(layout.content.width - (layout.canvas.width - 2 * padding)) <= 1)
        #expect(abs(layout.content.height - (layout.canvas.height - 2 * padding)) <= 1)
        #expect(layout.cropExtent.width < 0.5 && layout.cropExtent.height == 1)

        // The pointer sits on the left (red) half at t = 0: the crop window shows red
        // from edge to edge; later it has followed the pointer onto the blue half.
        let frame = try await AVAssetImageGenerator(asset: sources.screenAsset).image(at: .zero).image
        let early = pixels(of: StudioCompositor.compose(plan: renderPlan, screen: CIImage(cgImage: frame), camera: nil, outputTime: 0, frameDuration: 1.0 / 60), size: layout.canvas)
        let content = layout.content
        for fraction in [0.1, 0.9] {
            let sample = color(early, x: Int(content.minX + content.width * fraction), y: Int(content.minY + content.height * 0.2))
            #expect(sample.0 > 150 && sample.2 < 90)
        }
        let late = pixels(of: StudioCompositor.compose(plan: renderPlan, screen: CIImage(cgImage: frame), camera: nil, outputTime: 1.95, frameDuration: 1.0 / 60), size: layout.canvas)
        let right = color(late, x: Int(content.minX + content.width * 0.9), y: Int(content.minY + content.height * 0.2))
        #expect(right.2 > 150 && right.0 < 90)
    }

    @Test func emptyTimelineRefusesToBuild() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = try await StudioFixture.make(in: root, duration: 1)
        let sources = try await StudioSources.load(bundle)
        let events = try JSONDecoder().decode(RecordingEvents.self, from: Data(contentsOf: bundle.events))
        var timeline = StudioTimeline(clips: [], sourceDuration: sources.duration)
        timeline.trim(start: 0.5, end: 0.5)
        let renderPlan = plan(edit: StudioEdit(sourceDuration: sources.duration), events: events, sources: sources)
        #expect(throws: StudioComposition.Failure.self) {
            try StudioComposition.build(sources: sources, timeline: timeline, audioOffset: 0, cameraOffset: nil, plan: StudioPlanBox(renderPlan), frameRate: 30)
        }
    }
}
