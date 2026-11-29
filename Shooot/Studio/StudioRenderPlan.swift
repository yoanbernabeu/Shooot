import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Synchronization

/// Something drawn on top of a studio frame (keystrokes, captions), listed in
/// `StudioRenderPlan.overlays`; the compositor draws them in order.
nonisolated protocol StudioOverlay: Sendable {
    /// `.content`: inside the recording area, under the camera (moves with nothing, clipped
    /// to the rounded frame). `.canvas`: above everything, anywhere in the frame.
    var layer: StudioOverlayLayer { get }
    /// The overlay at this moment, in canvas pixels (Core Image coordinates, bottom-left
    /// origin), or nil when there is nothing to show.
    func image(for frame: StudioFrameContext) -> CIImage?
}

nonisolated enum StudioOverlayLayer: Sendable { case content, canvas }

/// A filter applied to the zoomed recording before the cursor is drawn (e.g. motion blur,
/// which needs the viewport's motion: compare `viewport` with `previousViewport`).
nonisolated protocol StudioContentEffect: Sendable {
    func apply(to content: CIImage, frame: StudioFrameContext) -> CIImage
}

/// What overlays and effects know about the frame being drawn.
nonisolated struct StudioFrameContext: Sendable {
    var sourceTime: Double
    var outputTime: Double
    /// Source time about one output frame earlier.
    var previousSourceTime: Double
    /// False when a cut lies between the previous frame and this one: motion measured
    /// across it is a jump, not movement.
    var isContinuous: Bool
    /// Viewport about one output frame earlier (for motion-based effects).
    var previousViewport: Viewport
    var viewport: Viewport
    var layout: StudioLayout
    /// Recording area in Core Image coordinates (bottom-left origin).
    var contentRect: CGRect
    /// Output pixels per recorded point, zoom included.
    var pixelsPerPoint: CGFloat
}

/// A cursor shape ready to draw.
nonisolated struct StudioCursorSprite: @unchecked Sendable {
    let image: CIImage
    /// Size in points.
    let size: CGSize
    /// Hot spot in points from the top-left corner.
    let hotSpot: CGPoint

    init(image: CGImage, size: CGSize, hotSpot: CGPoint) {
        self.image = CIImage(cgImage: image)
        self.size = size
        self.hotSpot = hotSpot
    }
}

/// Everything the compositor needs to draw any frame, immutable and prepared up front
/// (backdrop rasterised once, masks as generators, paths precomputed), so a frame costs a
/// handful of GPU passes and no large allocation.
nonisolated final class StudioRenderPlan: @unchecked Sendable {
    let layout: StudioLayout
    let timeline: StudioTimeline
    let zoom: ZoomPath
    let cursor: CursorPath?
    let cursorSettings: StudioEdit.CursorSettings
    /// Indexed like `RecordingEvents.cursorImages`; nil entries fall back to `defaultCursor`.
    let cursorSprites: [StudioCursorSprite?]
    let defaultCursor: StudioCursorSprite?
    /// Recorded content size in points (cursor sizes are in points).
    let pointSize: CGSize
    let camera: CameraPlan?
    /// Extension points (keystrokes, captions, motion blur): set right after creating the
    /// plan, before it is handed to a `StudioPlanBox` (the compositor reads it concurrently).
    var overlays: [any StudioOverlay] = []
    var effects: [any StudioContentEffect] = []
    /// Blurs the cursor along fast moves.
    var cursorMotionBlur = false

    /// Background, padding and the recording's shadow, at canvas size.
    let backdrop: CIImage
    /// White rounded rectangle where the recording shows.
    let contentMask: CIImage
    /// Recording area in Core Image coordinates.
    let contentRect: CGRect

    struct CameraPlan: @unchecked Sendable {
        let settings: StudioEdit.CameraSettings
        /// Bubble in Core Image coordinates.
        let rect: CGRect
        let mirrored: Bool
        let mask: CIImage
        let border: CIImage
        let shadow: CIImage
    }

    init(
        layout: StudioLayout,
        edit: StudioEdit,
        events: RecordingEvents,
        sourceDuration: Double,
        backdrop: CIImage,
        cursor: CursorPath?,
        cursorSprites: [StudioCursorSprite?],
        defaultCursor: StudioCursorSprite?,
        hasCamera: Bool
    ) {
        self.layout = layout
        timeline = StudioTimeline(clips: edit.clips, sourceDuration: sourceDuration)
        self.cursor = cursor
        cursorSettings = edit.cursor
        self.cursorSprites = cursorSprites
        self.defaultCursor = defaultCursor
        pointSize = events.pointSize.width > 0 ? events.pointSize : events.pixelSize
        let samples = events.cursor
        zoom = ZoomPath(segments: edit.zoom.segments, extent: layout.cropExtent, duration: sourceDuration) { CursorPath.rawPosition(samples, at: $0) }

        let canvas = layout.canvas
        contentRect = CGRect(
            x: layout.content.minX, y: canvas.height - layout.content.maxY,
            width: layout.content.width, height: layout.content.height
        )
        contentMask = Self.roundedRect(contentRect, radius: layout.cornerRadius)
        self.backdrop = backdrop

        if hasCamera, edit.camera.visible {
            let topLeft = layout.cameraRect(edit.camera)
            let rect = CGRect(x: topLeft.minX, y: canvas.height - topLeft.maxY, width: topLeft.width, height: topLeft.height)
            let radius = StudioLayout.cameraCornerRadius(edit.camera.shape, side: rect.width)
            let border = CIFilter.roundedRectangleStrokeGenerator()
            border.extent = rect
            border.radius = Float(radius)
            border.width = Float(max(2, 3 * layout.unit))
            border.color = CIColor(red: 1, green: 1, blue: 1, alpha: 0.92)
            camera = CameraPlan(
                settings: edit.camera,
                rect: rect,
                mirrored: events.camera?.mirrored ?? false,
                mask: Self.roundedRect(rect, radius: radius),
                border: border.outputImage ?? CIImage.empty(),
                shadow: Self.cameraShadow(rect: rect, radius: radius, unit: layout.unit)
            )
        } else {
            camera = nil
        }
    }

    /// Whether the chosen background is light (the shadow is then a dark one only).
    private static func isLight(_ style: StudioEdit.Style) -> Bool {
        if let color = style.customColor { return 0.299 * color.red + 0.587 * color.green + 0.114 * color.blue > 0.6 }
        return ["mist", "white", "signal", "sky"].contains(style.background)
    }

    static func roundedRect(_ rect: CGRect, radius: CGFloat) -> CIImage {
        let generator = CIFilter.roundedRectangleGenerator()
        generator.extent = rect
        generator.radius = Float(radius)
        generator.color = CIColor(red: 1, green: 1, blue: 1)
        return generator.outputImage ?? CIImage.empty()
    }

    /// Background (drawn by the app at canvas size) plus the recording's drop shadow,
    /// rasterised once. Cached by the studio: it only changes with the style or the frame.
    static func makeBackdrop(layout: StudioLayout, style: StudioEdit.Style, background: CGImage?) -> CIImage {
        let shadow = style.shadow, lightBackground = isLight(style)
        let width = Int(layout.canvas.width), height = Int(layout.canvas.height)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: layout.canvas)) }
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(gray: 0.1, alpha: 1))
        context.fill(canvas)
        if let background { context.draw(background, in: canvas) }

        // Same shadow as the editor's captures, scaled with the output size.
        let intensity = CGFloat(shadow)
        if intensity > 0 {
            let unit = layout.unit
            let content = CGRect(x: layout.content.minX, y: CGFloat(height) - layout.content.maxY, width: layout.content.width, height: layout.content.height)
            let path = CGPath(roundedRect: content, cornerWidth: layout.cornerRadius, cornerHeight: layout.cornerRadius, transform: nil)
            if !lightBackground {
                context.saveGState()
                context.setFillColor(CGColor(gray: 1, alpha: 0.01))
                context.setShadow(offset: .zero, blur: 44 * intensity * unit, color: CGColor(gray: 1, alpha: 0.28 * intensity))
                context.addPath(path)
                context.fillPath()
                context.restoreGState()
            }
            context.saveGState()
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.setShadow(offset: CGSize(width: 0, height: -2 * unit), blur: 4 * unit, color: CGColor(gray: 0, alpha: 0.25 * intensity))
            context.addPath(path)
            context.fillPath()
            context.setShadow(offset: CGSize(width: 0, height: -18 * intensity * unit), blur: 48 * intensity * unit, color: CGColor(gray: 0, alpha: 0.45 * intensity))
            context.addPath(path)
            context.fillPath()
            context.restoreGState()
        }
        guard let image = context.makeImage() else { return CIImage(color: .black).cropped(to: canvas) }
        return CIImage(cgImage: image)
    }

    /// Soft shadow under the camera bubble, rasterised once (it fades with the bubble).
    private static func cameraShadow(rect: CGRect, radius: CGFloat, unit: CGFloat) -> CIImage {
        let blur = 24 * unit, offset = 8 * unit
        let margin = (blur * 2 + offset).rounded(.up)
        let width = Int(rect.width + margin * 2), height = Int(rect.height + margin * 2)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return CIImage.empty() }
        let local = CGRect(x: margin, y: margin, width: rect.width, height: rect.height)
        context.setShadow(offset: CGSize(width: 0, height: -offset), blur: blur, color: CGColor(gray: 0, alpha: 0.4))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.addPath(CGPath(roundedRect: local, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.fillPath()
        guard let image = context.makeImage() else { return CIImage.empty() }
        return CIImage(cgImage: image).transformed(by: CGAffineTransform(translationX: rect.minX - margin, y: rect.minY - margin))
    }

    /// Ring drawn for clicks, white-yellow, at 256 px (scaled per frame).
    static let ringSprite: CIImage = {
        let size = 256
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return CIImage.empty() }
        let line: CGFloat = 14
        context.setStrokeColor(CGColor(srgbRed: 1, green: 0.824, blue: 0.251, alpha: 0.95))
        context.setLineWidth(line)
        context.strokeEllipse(in: CGRect(x: line / 2, y: line / 2, width: CGFloat(size) - line, height: CGFloat(size) - line))
        guard let image = context.makeImage() else { return CIImage.empty() }
        return CIImage(cgImage: image)
    }()
}

/// The current plan, swapped by the studio while the compositor reads it from its own queue.
nonisolated final class StudioPlanBox: Sendable {
    private let state: Mutex<StudioRenderPlan>

    init(_ plan: StudioRenderPlan) { state = Mutex(plan) }

    var plan: StudioRenderPlan {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}
