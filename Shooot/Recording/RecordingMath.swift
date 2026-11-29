import CoreGraphics
import Foundation

/// Output format of a screen recording.
nonisolated enum RecordingFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case mp4, gif

    var id: String { rawValue }
    var fileExtension: String { rawValue }
}

/// Video codec of MP4 recordings.
nonisolated enum VideoCodec: String, CaseIterable, Identifiable, Sendable {
    case h264, hevc

    var id: String { rawValue }

    /// Longest side the hardware encoder accepts: H.264 tops out at 4096 pixels.
    var maxDimension: Int { self == .h264 ? 4096 : 8192 }
}

/// Maximum width of GIF recordings, in pixels.
nonisolated enum GIFSize: Int, CaseIterable, Identifiable, Sendable {
    case small = 640, medium = 960, large = 1280

    var id: Int { rawValue }
}

/// Pure rules (no ScreenCaptureKit, no disk) for recordings: sizes, frame timing,
/// readouts and file names, isolated so they can be tested.
nonisolated enum RecordingMath {
    /// GIF frame rate: smooth enough for UI, small enough to share.
    static let gifFrameRate: Double = 15

    // MARK: - Geometry

    /// Area in a display's coordinates, as ScreenCaptureKit expects it for `sourceRect`:
    /// points, origin at the top-left of the display. `global` and `screenFrame` are Cocoa
    /// rects (origin at the bottom-left of the main screen).
    static func sourceRect(global: CGRect, screenFrame: CGRect) -> CGRect {
        let local = global.intersection(screenFrame)
        guard !local.isNull else { return .zero }
        return CGRect(
            x: local.minX - screenFrame.minX,
            y: screenFrame.maxY - local.maxY,
            width: local.width,
            height: local.height
        )
    }

    /// Encoded video size: native pixels, scaled down to fit `maxDimension` on the long side,
    /// with even dimensions (required by H.264 and HEVC).
    static func videoPixelSize(points: CGSize, scale: CGFloat, maxDimension: Int) -> (width: Int, height: Int) {
        var width = Double(points.width * scale)
        var height = Double(points.height * scale)
        let longest = max(width, height)
        if longest > Double(maxDimension) {
            let factor = Double(maxDimension) / longest
            width *= factor
            height *= factor
        }
        return (even(width), even(height))
    }

    /// GIF size: never upscaled, at most `maxWidth` wide, aspect ratio kept.
    static func gifPixelSize(width: Int, height: Int, maxWidth: Int) -> (width: Int, height: Int) {
        guard width > 0, height > 0 else { return (1, 1) }
        guard maxWidth > 0, width > maxWidth else { return (width, height) }
        let scaled = (Double(height) * Double(maxWidth) / Double(width)).rounded()
        return (maxWidth, max(1, Int(scaled)))
    }

    /// Rounds down to an even number, at least 2.
    static func even(_ value: Double) -> Int {
        max(2, Int(value.rounded(.down)) / 2 * 2)
    }

    // MARK: - GIF timing

    /// Times (seconds) of the frames to sample from a video of `duration` at `fps`.
    /// Always at least one frame, even for a very short recording.
    static func gifFrameTimes(duration: Double, fps: Double) -> [Double] {
        guard duration > 0, fps > 0 else { return [0] }
        let count = max(1, Int((duration * fps).rounded(.up)))
        // i < ceil(duration × fps), so every time falls inside the video.
        return (0..<count).map { Double($0) / fps }
    }

    /// Per-frame GIF delays in hundredths of a second. GIF delays are whole centiseconds:
    /// the rounding error is carried over so the total stays true (15 fps -> 7, 7, 6, 7, 7, 6…).
    /// Never below 2: browsers slow down shorter delays to 10.
    static func gifDelays(frameCount: Int, fps: Double) -> [Int] {
        guard frameCount > 0, fps > 0 else { return [] }
        let ideal = 100 / fps
        var delays: [Int] = []
        var elapsed = 0.0
        var emitted = 0
        for _ in 0..<frameCount {
            elapsed += ideal
            let delay = max(2, Int(elapsed.rounded()) - emitted)
            delays.append(delay)
            emitted += delay
        }
        return delays
    }

    // MARK: - Readouts

    /// Elapsed time readout: "0:07", "12:34", "1:02:03".
    static func formatElapsed(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.isFinite ? seconds.rounded(.down) : 0))
        let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, secs) }
        return String(format: "%d:%02d", minutes, secs)
    }

    // MARK: - Audio

    /// Microphone to record: the preferred one if it is still connected, otherwise the
    /// system default (`nil` lets ScreenCaptureKit pick it).
    static func microphoneID(preferred: String?, available: [String], systemDefault: String?) -> String? {
        if let preferred, available.contains(preferred) { return preferred }
        return systemDefault
    }

    // MARK: - Click highlight

    /// Ring drawn at a click: grows from `startScale` to full size while fading out.
    static let clickRingRadius: CGFloat = 22
    static let clickRingDuration: Double = 0.35
    static let clickRingStartScale: CGFloat = 0.35

    // MARK: - Files

    /// File name for a recording, `index` >= 2 for the next free name ("Name 2.mp4").
    static func fileName(base: String, format: RecordingFormat, index: Int = 1) -> String {
        index > 1 ? "\(base) \(index).\(format.fileExtension)" : "\(base).\(format.fileExtension)"
    }

    /// First free file name in a folder, given a way to check existence.
    static func availableFileName(base: String, format: RecordingFormat, exists: (String) -> Bool) -> String {
        var index = 1
        while exists(fileName(base: base, format: format, index: index)) { index += 1 }
        return fileName(base: base, format: format, index: index)
    }
}

/// Picks, for each GIF sample time, the last video frame shown at that moment, while the
/// video is decoded in order (one frame kept at a time).
nonisolated struct GIFFrameSampler {
    let times: [Double]
    private var next = 0

    init(times: [Double]) { self.times = times }

    /// A new frame starts at `timestamp`: returns how many sample times the previous
    /// frame covers (those strictly before this new frame).
    mutating func advance(to timestamp: Double) -> Int {
        var count = 0
        while next < times.count && times[next] < timestamp - 1e-6 {
            count += 1
            next += 1
        }
        return count
    }

    /// End of the video: the last frame covers every remaining sample time.
    mutating func finish() -> Int {
        defer { next = times.count }
        return times.count - next
    }
}
