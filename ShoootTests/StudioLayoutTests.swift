import CoreGraphics
import Foundation
import Testing

@Suite struct StudioLayoutTests {
    private let retina1440 = CGSize(width: 2880, height: 1800)

    @Test func fixedRatiosAtTheShortSide() {
        let style = StudioEdit.Style()
        #expect(StudioLayout.canvasSize(aspect: .wide, style: style, source: retina1440, shortSide: 1080) == CGSize(width: 1920, height: 1080))
        #expect(StudioLayout.canvasSize(aspect: .vertical, style: style, source: retina1440, shortSide: 1080) == CGSize(width: 1080, height: 1920))
        #expect(StudioLayout.canvasSize(aspect: .square, style: style, source: retina1440, shortSide: 720) == CGSize(width: 720, height: 720))
        #expect(StudioLayout.canvasSize(aspect: .wide, style: style, source: retina1440, shortSide: 2160) == CGSize(width: 3840, height: 2160))
    }

    @Test func dimensionsAreAlwaysEven() {
        var style = StudioEdit.Style()
        style.padding = 0.033
        for short in [719, 721, 1001, 1080] {
            for aspect in StudioEdit.FrameAspect.allCases {
                let size = StudioLayout.canvasSize(aspect: aspect, style: style, source: CGSize(width: 1333, height: 777), shortSide: short)
                #expect(Int(size.width) % 2 == 0 && Int(size.height) % 2 == 0)
            }
        }
    }

    @Test func originalFollowsTheRecordingWithoutPadding() {
        var style = StudioEdit.Style()
        style.padding = 0
        let layout = StudioLayout(aspect: .original, style: style, source: retina1440, shortSide: 900)
        #expect(layout.canvas == CGSize(width: 1440, height: 900))
        #expect(layout.content == CGRect(x: 0, y: 0, width: 1440, height: 900))
    }

    @Test func contentKeepsTheRecordingAspectAndIsCentred() {
        let layout = StudioLayout(aspect: .vertical, style: StudioEdit.Style(), source: retina1440, shortSide: 1080)
        let ratio = layout.content.width / layout.content.height
        #expect(abs(ratio - 1.6) < 0.01)
        #expect(abs(layout.content.midX - layout.canvas.width / 2) <= 1)
        #expect(abs(layout.content.midY - layout.canvas.height / 2) <= 1)
        #expect(layout.content.minX >= 0 && layout.content.maxX <= layout.canvas.width)
    }

    @Test func cornerRadiusScalesWithTheOutput() {
        let style = StudioEdit.Style()
        let small = StudioLayout(aspect: .wide, style: style, source: retina1440, shortSide: 720)
        let large = StudioLayout(aspect: .wide, style: style, source: retina1440, shortSide: 2160)
        #expect(abs(large.cornerRadius / small.cornerRadius - 3) < 1e-6)
    }

    @Test func cameraStaysInsideWithAMargin() {
        let layout = StudioLayout(aspect: .wide, style: StudioEdit.Style(), source: retina1440, shortSide: 1080)
        var camera = StudioEdit.CameraSettings()
        camera.x = 0; camera.y = 1
        let rect = layout.cameraRect(camera)
        #expect(rect.minX > 0 && rect.maxY < layout.canvas.height)
        #expect(rect.width == rect.height)
        let snapped = StudioLayout.snappedCameraCenter(CGPoint(x: 0.8, y: 0.2), size: camera.size, canvas: layout.canvas)
        #expect(snapped.x > 0.5 && snapped.y < 0.5)
        camera.x = Double(snapped.x); camera.y = Double(snapped.y)
        let corner = layout.cameraRect(camera)
        #expect(abs((layout.canvas.width - corner.maxX) - corner.minY) <= 1)
    }

    @Test func availableResolutionsNeverUpscaleFar() {
        #expect(StudioExportSettings.available(native: 900) == [.p720])
        #expect(StudioExportSettings.available(native: 1000) == [.p720, .p1080])
        #expect(StudioExportSettings.available(native: 2000) == [.p720, .p1080, .p2160])
        // GIF sizes are smaller: all of them fit a 900-pixel recording.
        #expect(StudioExportSettings.available(native: 900, format: .gif) == [.p720, .p1080, .p2160])
    }

    @Test func estimatesGrowWithSizeAndDuration() {
        let hd = CGSize(width: 1920, height: 1080)
        let a = StudioExportSettings.estimatedBytes(format: .mp4, canvas: hd, fps: 60, duration: 38, hasAudio: true)
        #expect(a > 10_000_000 && a < 40_000_000)
        #expect(StudioExportSettings.estimatedBytes(format: .mp4, canvas: hd, fps: 60, duration: 76, hasAudio: true) > a)
        #expect(StudioExportSettings.bitRate(canvas: CGSize(width: 3840, height: 2160), fps: 30) > StudioExportSettings.bitRate(canvas: hd, fps: 30))
    }

    @Test func gifEstimateIsCloseToWhatTheEncoderWrites() {
        // Measured studio exports with the camera on: a busy 13.5 s at 960 × 540 weighs
        // 8.2 MB, a calm 67.3 s at 796 × 540 weighs 5.7 MB. Within a factor of 3 of both.
        let busy = Double(StudioExportSettings.estimatedBytes(format: .gif, canvas: CGSize(width: 960, height: 540), fps: 60, duration: 13.5, hasAudio: true))
        let calm = Double(StudioExportSettings.estimatedBytes(format: .gif, canvas: CGSize(width: 796, height: 540), fps: 60, duration: 67.3, hasAudio: true))
        #expect(busy > 8_200_000 / 3 && busy < 8_200_000 * 3)
        #expect(calm > 5_700_000 / 3 && calm < 5_700_000 * 3)
    }

    @Test func gifResolutionFollowsTheGIFRecordingSize() {
        #expect(StudioExportSettings.Resolution(gifWidth: 640) == .p720)
        #expect(StudioExportSettings.Resolution(gifWidth: 960) == .p1080)
        #expect(StudioExportSettings.Resolution(gifWidth: 1280) == .p2160)
        #expect(StudioExportSettings.Resolution.p1080.gifShortSide * 16 / 9 == 960)
        var settings = StudioExportSettings()
        settings.gifResolution = .p720
        let decoded = try? JSONDecoder().decode(StudioExportSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded?.gifResolution == .p720)
        #expect((try? JSONDecoder().decode(StudioExportSettings.self, from: Data("{}".utf8)))?.gifResolution == nil)
    }
}
