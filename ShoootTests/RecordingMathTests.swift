import CoreGraphics
import Foundation
import Testing

@Suite struct RecordingMathTests {
    // MARK: Geometry

    @Test func sourceRectFlipsToTheDisplayTopLeft() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let global = CGRect(x: 100, y: 700, width: 400, height: 200)
        #expect(RecordingMath.sourceRect(global: global, screenFrame: screen) == CGRect(x: 100, y: 82, width: 400, height: 200))
    }

    @Test func sourceRectOnASecondaryDisplay() {
        // Display to the right of the main one, lower than it.
        let screen = CGRect(x: 1512, y: -300, width: 1920, height: 1080)
        let global = CGRect(x: 1612, y: 0, width: 800, height: 600)
        #expect(RecordingMath.sourceRect(global: global, screenFrame: screen) == CGRect(x: 100, y: 180, width: 800, height: 600))
    }

    @Test func sourceRectIsClippedToTheDisplay() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let global = CGRect(x: 900, y: -50, width: 300, height: 100)
        #expect(RecordingMath.sourceRect(global: global, screenFrame: screen) == CGRect(x: 900, y: 750, width: 100, height: 50))
        #expect(RecordingMath.sourceRect(global: CGRect(x: 2000, y: 0, width: 10, height: 10), screenFrame: screen) == .zero)
    }

    @Test func videoSizeIsNativeAndEven() {
        let size = RecordingMath.videoPixelSize(points: CGSize(width: 401.5, height: 300.5), scale: 2, maxDimension: 4096)
        #expect(size.width == 802 && size.height == 600)
        let odd = RecordingMath.videoPixelSize(points: CGSize(width: 333, height: 111), scale: 1, maxDimension: 4096)
        #expect(odd.width == 332 && odd.height == 110)
    }

    @Test func videoSizeFitsTheEncoderLimit() {
        // 5K display at 2x: too large for H.264, fine for HEVC.
        let h264 = RecordingMath.videoPixelSize(points: CGSize(width: 2560, height: 1440), scale: 2, maxDimension: VideoCodec.h264.maxDimension)
        #expect(h264.width == 4096 && h264.height == 2304)
        let hevc = RecordingMath.videoPixelSize(points: CGSize(width: 2560, height: 1440), scale: 2, maxDimension: VideoCodec.hevc.maxDimension)
        #expect(hevc.width == 5120 && hevc.height == 2880)
        // Tall area: the height is the limiting side.
        let tall = RecordingMath.videoPixelSize(points: CGSize(width: 500, height: 3000), scale: 2, maxDimension: 4096)
        #expect(tall.height == 4096 && tall.width == 682)
    }

    @Test func videoSizeNeverCollapses() {
        let tiny = RecordingMath.videoPixelSize(points: CGSize(width: 0.5, height: 1), scale: 1, maxDimension: 4096)
        #expect(tiny.width == 2 && tiny.height == 2)
    }

    @Test func gifSizeScalesDownOnly() {
        #expect(RecordingMath.gifPixelSize(width: 1920, height: 1080, maxWidth: 960) == (960, 540))
        #expect(RecordingMath.gifPixelSize(width: 800, height: 600, maxWidth: 960) == (800, 600))
        #expect(RecordingMath.gifPixelSize(width: 3000, height: 1, maxWidth: 640) == (640, 1))
        #expect(RecordingMath.gifPixelSize(width: 0, height: 100, maxWidth: 640) == (1, 1))
    }

    // MARK: GIF timing

    @Test func gifFramesAreSampledAtTheFrameRate() {
        let times = RecordingMath.gifFrameTimes(duration: 1, fps: 15)
        #expect(times.count == 15)
        #expect(times.first == 0)
        #expect(abs(times[1] - 1.0 / 15) < 1e-9)
        #expect(times.allSatisfy { $0 < 1 })
    }

    @Test func gifFramesCoverAPartialLastTick() {
        // 1.05 s at 15 fps: the 16th frame starts at 1.0 s, still inside the video.
        let times = RecordingMath.gifFrameTimes(duration: 1.05, fps: 15)
        #expect(times.count == 16)
        #expect(times.last! < 1.05)
    }

    @Test func gifAlwaysHasAFrame() {
        #expect(RecordingMath.gifFrameTimes(duration: 0.01, fps: 15) == [0])
        #expect(RecordingMath.gifFrameTimes(duration: 0, fps: 15) == [0])
    }

    @Test func gifDelaysKeepTheRealDuration() {
        let delays = RecordingMath.gifDelays(frameCount: 15, fps: 15)
        #expect(delays.reduce(0, +) == 100)
        #expect(Set(delays).isSubset(of: [6, 7]))
        #expect(RecordingMath.gifDelays(frameCount: 30, fps: 30).reduce(0, +) == 100)
        #expect(RecordingMath.gifDelays(frameCount: 4, fps: 10) == [10, 10, 10, 10])
    }

    @Test func gifDelaysNeverGoBelowTwoCentiseconds() {
        #expect(RecordingMath.gifDelays(frameCount: 10, fps: 100).allSatisfy { $0 >= 2 })
        #expect(RecordingMath.gifDelays(frameCount: 0, fps: 15).isEmpty)
    }

    // MARK: Readouts

    @Test func elapsedTimeReadout() {
        #expect(RecordingMath.formatElapsed(0) == "0:00")
        #expect(RecordingMath.formatElapsed(7.9) == "0:07")
        #expect(RecordingMath.formatElapsed(754) == "12:34")
        #expect(RecordingMath.formatElapsed(3723) == "1:02:03")
        #expect(RecordingMath.formatElapsed(-3) == "0:00")
        #expect(RecordingMath.formatElapsed(.nan) == "0:00")
    }

    // MARK: Files

    @Test func recordingFileNames() {
        #expect(RecordingMath.fileName(base: "Shooot 2026-03-07 at 09.05.03", format: .mp4) == "Shooot 2026-03-07 at 09.05.03.mp4")
        #expect(RecordingMath.fileName(base: "Demo", format: .gif, index: 3) == "Demo 3.gif")
    }

    @Test func recordingFileNamesSkipExistingFiles() {
        let existing: Set = ["Demo.mp4", "Demo 2.mp4", "Demo.gif"]
        #expect(RecordingMath.availableFileName(base: "Demo", format: .mp4) { existing.contains($0) } == "Demo 3.mp4")
        #expect(RecordingMath.availableFileName(base: "Demo", format: .gif) { existing.contains($0) } == "Demo 2.gif")
        #expect(RecordingMath.availableFileName(base: "Other", format: .gif) { existing.contains($0) } == "Other.gif")
    }

    @Test func recordingNamesUseTheFileTemplate() {
        let date = Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 9, minute: 5, second: 3))!
        let base = FileNaming.sanitize(FileNaming.expand("{date} {kind}", date: date, kind: "window", app: nil, window: nil) { 1 }, date: date)
        #expect(RecordingMath.fileName(base: base, format: .gif) == "2026-03-07 window.gif")
    }
}

@Suite struct GIFFrameSamplerTests {
    @Test func pairsEachSampleTimeWithTheFrameOnScreen() {
        // 30 fps video sampled at 15 fps: every other frame.
        var sampler = GIFFrameSampler(times: RecordingMath.gifFrameTimes(duration: 0.2, fps: 15))
        let frames = (0..<6).map { Double($0) / 30 }
        var covered: [Int] = []
        for pts in frames { covered.append(sampler.advance(to: pts)) }
        covered.append(sampler.finish())
        // Counted when the next frame arrives: frame 0 covers t = 0 (reported at frame 1),
        // frame 2 covers t = 1/15 (at frame 3), frame 4 covers t = 2/15 (at frame 5).
        #expect(covered == [0, 1, 0, 1, 0, 1, 0])
        #expect(covered.reduce(0, +) == 3)
    }

    @Test func aStillScreenRepeatsTheLastFrame() {
        // ScreenCaptureKit only sends frames when something changes.
        var sampler = GIFFrameSampler(times: RecordingMath.gifFrameTimes(duration: 2, fps: 15))
        #expect(sampler.advance(to: 0) == 0)
        #expect(sampler.advance(to: 1.5) == 23) // t = 0 … 22/15 show the first frame
        #expect(sampler.finish() == 7)
    }

    @Test func aLateFirstFrameStillCoversTheStart() {
        var sampler = GIFFrameSampler(times: [0, 0.1, 0.2])
        #expect(sampler.advance(to: 0.15) == 2)
        #expect(sampler.finish() == 1)
    }
}

@Suite struct MicrophoneChoiceTests {
    @Test func keepsTheChosenMicrophoneWhileConnected() {
        #expect(RecordingMath.microphoneID(preferred: "usb", available: ["built-in", "usb"], systemDefault: "built-in") == "usb")
    }

    @Test func fallsBackToTheDefaultWhenUnplugged() {
        #expect(RecordingMath.microphoneID(preferred: "usb", available: ["built-in"], systemDefault: "built-in") == "built-in")
        #expect(RecordingMath.microphoneID(preferred: nil, available: ["built-in"], systemDefault: "built-in") == "built-in")
        #expect(RecordingMath.microphoneID(preferred: "usb", available: [], systemDefault: nil) == nil)
    }
}
