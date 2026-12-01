import CoreGraphics
import Foundation

/// Geometry of a studio frame, in output pixels with a top-left origin: canvas size,
/// where the recording sits, where the camera bubble sits. Shared by the preview and the
/// export so they always match.
nonisolated struct StudioLayout: Equatable, Sendable {
    /// Output size, even on both sides (H.264 requirement).
    var canvas: CGSize
    /// Recording area inside the canvas: the recording's aspect when it fits, the whole
    /// padded frame when it fills.
    var content: CGRect
    /// Corner radius of the recording area, in pixels.
    var cornerRadius: CGFloat
    /// Output pixels per point of a 1080-pixel short side: scales strokes and shadows.
    var unit: CGFloat
    /// Part of the recording the content area shows unzoomed, normalised: (1, 1) when it
    /// fits, a window of the content's aspect when it fills (moved by `ZoomPath`).
    var cropExtent: CGSize

    /// Layout for a frame whose shorter side is `shortSide` pixels.
    init(aspect: StudioEdit.FrameAspect, style: StudioEdit.Style, source: CGSize, shortSide: Int, framing: StudioEdit.Framing = .fit) {
        canvas = Self.canvasSize(aspect: aspect, style: style, source: source, shortSide: shortSide)
        let short = min(canvas.width, canvas.height)
        unit = short / 1080
        let padding = (CGFloat(style.padding) * short).rounded()
        let available = CGRect(origin: .zero, size: canvas).insetBy(dx: padding, dy: padding)
        let sourceRatio = source.width / max(source.height, 1)
        var size = available.size
        let fills = framing == .fill && aspect != .original
        if !fills {
            if size.width / max(size.height, 1) > sourceRatio {
                size.width = size.height * sourceRatio
            } else {
                size.height = size.width / sourceRatio
            }
        }
        content = CGRect(
            x: ((canvas.width - size.width) / 2).rounded(),
            y: ((canvas.height - size.height) / 2).rounded(),
            width: size.width.rounded(),
            height: size.height.rounded()
        )
        cornerRadius = min(CGFloat(style.cornerRadius) * unit, min(content.width, content.height) / 2)
        cropExtent = fills ? Self.cropExtent(content: content.size, source: source) : CGSize(width: 1, height: 1)
    }

    /// Layout for an edit, with its framing resolved.
    init(edit: StudioEdit, source: CGSize, shortSide: Int) {
        self.init(aspect: edit.frame, style: edit.style, source: source, shortSide: shortSide, framing: edit.resolvedFraming(source: source))
    }

    /// The largest window of the recording (normalised) with the aspect of `content`.
    static func cropExtent(content: CGSize, source: CGSize) -> CGSize {
        guard content.width > 0, content.height > 0, source.width > 0, source.height > 0 else { return CGSize(width: 1, height: 1) }
        let contentRatio = content.width / content.height, sourceRatio = source.width / source.height
        return contentRatio < sourceRatio
            ? CGSize(width: contentRatio / sourceRatio, height: 1)
            : CGSize(width: 1, height: sourceRatio / contentRatio)
    }

    /// Canvas size: the frame ratio at `shortSide`, or for "Original" the recording plus
    /// its padding, with the shorter side at `shortSide`.
    static func canvasSize(aspect: StudioEdit.FrameAspect, style: StudioEdit.Style, source: CGSize, shortSide: Int) -> CGSize {
        let short = Double(max(shortSide, 2))
        let ratio: Double
        if let fixed = aspect.ratio {
            ratio = fixed
        } else {
            // Padding is a fraction of the short side, added on both axes.
            let w = Double(max(source.width, 1)), h = Double(max(source.height, 1))
            let pad = style.padding * min(w, h) * 2
            ratio = (w + pad) / (h + pad)
        }
        let width = ratio >= 1 ? short * ratio : short
        let height = ratio >= 1 ? short : short / ratio
        return CGSize(width: even(width), height: even(height))
    }

    /// Short side giving a canvas whose recording area shows the source at 1:1 (capped).
    static func nativeShortSide(aspect: StudioEdit.FrameAspect, style: StudioEdit.Style, source: CGSize, framing: StudioEdit.Framing = .fit) -> Int {
        let probe = StudioLayout(aspect: aspect, style: style, source: source, shortSide: 1080, framing: framing)
        // Filling, the content area shows only part of the recording's width.
        let factor = source.width * probe.cropExtent.width / max(probe.content.width, 1)
        return max(2, Int((1080 * factor).rounded()))
    }

    /// Nearest even integer, at least 2.
    static func even(_ value: Double) -> CGFloat {
        CGFloat(max(2, Int((value / 2).rounded()) * 2))
    }

    // MARK: - Camera

    /// Camera bubble rectangle for the settings, kept inside the canvas with a margin.
    func cameraRect(_ camera: StudioEdit.CameraSettings) -> CGRect {
        let short = min(canvas.width, canvas.height)
        let side = (CGFloat(camera.size) * short).rounded()
        let margin = (short * 0.035).rounded()
        let x = min(max(CGFloat(camera.x) * canvas.width - side / 2, margin), canvas.width - side - margin)
        let y = min(max(CGFloat(camera.y) * canvas.height - side / 2, margin), canvas.height - side - margin)
        return CGRect(x: x.rounded(), y: y.rounded(), width: side, height: side)
    }

    /// Corner radius of the camera bubble.
    static func cameraCornerRadius(_ shape: StudioEdit.CameraShape, side: CGFloat) -> CGFloat {
        shape == .circle ? side / 2 : side * 0.22
    }

    /// Normalised centre of the corner nearest to `point` (normalised), for snapping.
    static func snappedCameraCenter(_ point: CGPoint, size: Double, canvas: CGSize) -> CGPoint {
        let short = min(canvas.width, canvas.height)
        let side = CGFloat(size) * short
        let margin = short * 0.035
        let left = (margin + side / 2) / canvas.width, right = 1 - left
        let top = (margin + side / 2) / canvas.height, bottom = 1 - top
        return CGPoint(x: point.x < 0.5 ? left : right, y: point.y < 0.5 ? top : bottom)
    }
}

/// Output choices of the export sheet, and their size estimates.
nonisolated struct StudioExportSettings: Codable, Equatable, Sendable {
    enum Format: String, Codable, CaseIterable, Identifiable, Sendable {
        case mp4, gif
        var id: String { rawValue }
    }

    enum Resolution: Int, Codable, CaseIterable, Identifiable, Sendable {
        case p720 = 720, p1080 = 1080, p2160 = 2160
        var id: Int { rawValue }

        var title: String {
            switch self {
            case .p720: "720p"
            case .p1080: "1080p"
            case .p2160: "4K"
            }
        }

        /// The GIF step whose 16:9 width is closest to `gifWidth` (the GIF recording setting).
        init(gifWidth: Int) {
            self = Self.allCases.min { abs($0.gifShortSide * 16 / 9 - gifWidth) < abs($1.gifShortSide * 16 / 9 - gifWidth) } ?? .p1080
        }

        /// GIFs are much heavier: the same choice means a smaller size (640, 960 and 1280
        /// pixels wide in 16:9, like the GIF recording sizes).
        var gifShortSide: Int {
            switch self {
            case .p720: 360
            case .p1080: 540
            case .p2160: 720
            }
        }
    }

    /// How captions leave the studio.
    enum CaptionMode: String, Codable, CaseIterable, Identifiable, Sendable {
        case burnedIn, srt, off
        var id: String { rawValue }
    }

    var format: Format = .mp4
    var resolution: Resolution = .p1080
    /// Resolution picked for GIFs; nil follows the GIF recording size setting.
    var gifResolution: Resolution?
    var fps = 60
    var captions: CaptionMode = .burnedIn

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = c.tolerant(Format.self, .format) ?? .mp4
        resolution = c.tolerant(Resolution.self, .resolution) ?? .p1080
        gifResolution = c.tolerant(Resolution.self, .gifResolution)
        fps = c.tolerant(Int.self, .fps) == 30 ? 30 : 60
        captions = c.tolerant(CaptionMode.self, .captions) ?? .burnedIn
    }

    /// Short side of the output for these settings.
    var shortSide: Int { format == .gif ? resolution.gifShortSide : resolution.rawValue }

    /// Resolutions worth offering for a source: never upscale past the next step.
    static func available(native: Int, format: Format = .mp4) -> [Resolution] {
        Resolution.allCases.filter { resolution in
            let side = format == .gif ? resolution.gifShortSide : resolution.rawValue
            return resolution == .p720 || Double(side) <= Double(native) * 1.1
        }
    }

    /// Average video bit rate for screen content, in bits per second.
    static func bitRate(canvas: CGSize, fps: Int) -> Int {
        // Screen content compresses well; more bits per frame at 30 fps keeps text crisp.
        let bitsPerPixel = fps > 30 ? 0.045 : 0.07
        return Int(Double(canvas.width * canvas.height) * bitsPerPixel * Double(fps))
    }

    static let audioBitRate = 160_000

    /// Average share of a full frame re-sent by each later GIF frame. Calibrated on studio
    /// exports at 960 × 540 with the camera on: from 0.025 (few zooms) to 0.15 (lots of
    /// motion); 0.06 sits in between, so the estimate stays within a factor of 2 to 3.
    static let gifChangedFraction = 0.06

    /// Rough file size in bytes.
    static func estimatedBytes(format: Format, canvas: CGSize, fps: Int, duration: Double, hasAudio: Bool) -> Int {
        switch format {
        case .mp4:
            let bits = Double(bitRate(canvas: canvas, fps: fps) + (hasAudio ? audioBitRate : 0)) * duration
            return Int(bits / 8 * 0.85)
        case .gif:
            // A full first frame (LZW on UI content: about half a byte per pixel), then
            // only what changed at 15 fps (pointer moves, zoom transitions, typing).
            let pixels = Double(canvas.width * canvas.height)
            let frames = max(0, duration * RecordingMath.gifFrameRate - 1)
            return Int(pixels * 0.5 + pixels * 0.5 * gifChangedFraction * frames)
        }
    }
}
