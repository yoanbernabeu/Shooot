import AppKit
import AVFoundation
import CoreImage
import ImageIO

/// Builds render plans for a project, keeping what is expensive and rarely changes:
/// cursor sprites, the smoothed cursor path, the rasterised backdrop.
///
/// Main actor: the backdrop is drawn with the editor's `BackgroundRenderer`, so captures
/// and videos share exactly the same backgrounds.
final class StudioPlanBuilder {
    let events: RecordingEvents
    let sourceDuration: Double
    let hasCamera: Bool
    /// First frame of the recording: "Blurred capture" background and "Auto" colour.
    let firstFrame: CGImage?
    let sampledColor: RGBColor?

    private let sprites: [StudioCursorSprite?]
    private let defaultCursor: StudioCursorSprite?
    private var cursorPaths: [StudioEdit.Smoothing: CursorPath] = [:]
    /// Rendered keycaps and captions, shared by every plan (preview and export).
    private let textImages = StudioTextImages()
    /// Most recent backdrops first (preview and export sizes alternate).
    private var backdrops: [(key: BackdropKey, image: CIImage)] = []

    private struct BackdropKey: Equatable {
        var layout: StudioLayout
        var style: StudioEdit.Style
    }

    init(events: RecordingEvents, bundle: StudioBundle, sourceDuration: Double, hasCamera: Bool, firstFrame: CGImage?) {
        self.events = events
        self.sourceDuration = sourceDuration
        self.hasCamera = hasCamera
        self.firstFrame = firstFrame
        sampledColor = firstFrame.flatMap(BackgroundRenderer.sampleEdgeColor(of:))
        sprites = events.cursorImages.map { image in
            let url = bundle.cursors.appendingPathComponent(image.file)
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { return nil }
            return StudioCursorSprite(image: cgImage, size: image.size, hotSpot: image.hotSpot)
        }
        defaultCursor = Self.arrowSprite()
    }

    /// The system arrow, for recordings without cursor images (or unreadable ones).
    private static func arrowSprite() -> StudioCursorSprite? {
        let cursor = NSCursor.arrow
        let size = cursor.image.size
        var rect = CGRect(origin: .zero, size: CGSize(width: size.width * 4, height: size.height * 4))
        guard size.width > 0, let image = cursor.image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        return StudioCursorSprite(image: image, size: size, hotSpot: cursor.hotSpot)
    }

    /// Plan for `edit` at `shortSide` pixels.
    func plan(for edit: StudioEdit, shortSide: Int) -> StudioRenderPlan {
        let layout = StudioLayout(aspect: edit.frame, style: edit.style, source: events.pixelSize, shortSide: shortSide)
        let plan = StudioRenderPlan(
            layout: layout,
            edit: edit,
            events: events,
            sourceDuration: sourceDuration,
            backdrop: backdrop(layout: layout, style: edit.style),
            cursor: events.cursor.isEmpty ? nil : cursorPath(edit.cursor.smoothing),
            cursorSprites: sprites,
            defaultCursor: defaultCursor,
            hasCamera: hasCamera
        )
        if edit.motionBlur {
            plan.effects = [StudioMotionBlur()]
            plan.cursorMotionBlur = true
        }
        plan.overlays = overlays(for: edit, plan: plan)
        return plan
    }

    /// Keystroke pill and captions, as the edit asks for them.
    private func overlays(for edit: StudioEdit, plan: StudioRenderPlan) -> [any StudioOverlay] {
        let canvas = plan.layout.canvas
        let avoid = plan.camera?.rect
        var overlays: [any StudioOverlay] = []
        let items = edit.keystrokes.visible
            ? KeystrokeDisplay.items(events.keys, hidden: Set(edit.keystrokes.hidden), showTyping: edit.keystrokes.showTyping)
            : []
        let keyFont = StudioOverlayMetrics.keystrokeFontSize(edit.keystrokes.size, canvas: canvas)
        if !items.isEmpty {
            overlays.append(KeystrokeOverlay(items: items, position: edit.keystrokes.position, fontSize: keyFont, avoid: avoid, images: textImages))
        }
        if edit.captions.visible, !edit.captions.segments.isEmpty {
            // Captions sit above the keystroke pill when both share an edge, so neither jumps.
            let sharesEdge = !items.isEmpty && edit.keystrokes.position == edit.captions.position
            let offset = sharesEdge ? StudioOverlayMetrics.pillHeight(fontSize: keyFont) + StudioOverlayPlacement.margin(plan.contentRect) / 2 : 0
            overlays.append(CaptionOverlay(
                captions: edit.captions.segments, position: edit.captions.position,
                fontSize: StudioOverlayMetrics.captionFontSize(edit.captions.size, canvas: canvas),
                offset: offset, avoid: avoid, images: textImages
            ))
        }
        return overlays
    }

    func cursorPath(_ smoothing: StudioEdit.Smoothing) -> CursorPath {
        if let cached = cursorPaths[smoothing] { return cached }
        let path = CursorPath(events: events, smoothing: smoothing)
        cursorPaths[smoothing] = path
        return path
    }

    private func backdrop(layout: StudioLayout, style: StudioEdit.Style) -> CIImage {
        let key = BackdropKey(layout: layout, style: style)
        if let index = backdrops.firstIndex(where: { $0.key == key }) {
            let entry = backdrops.remove(at: index)
            backdrops.insert(entry, at: 0)
            return entry.image
        }
        let image = StudioRenderPlan.makeBackdrop(layout: layout, style: style, background: background(style, size: layout.canvas))
        backdrops.insert((key, image), at: 0)
        if backdrops.count > 3 { backdrops.removeLast() }
        return image
    }

    /// The editor's background for this style, at canvas size.
    func background(_ style: StudioEdit.Style, size: CGSize) -> CGImage? {
        let width = Int(size.width), height = Int(size.height)
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        // The renderer expects flipped coordinates (origin at the top left).
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        BackgroundRenderer.drawFill(
            Self.backgroundStyle(style), sampled: sampledColor, backdrop: firstFrame,
            in: CGRect(x: 0, y: 0, width: width, height: height), context: context
        )
        return context.makeImage()
    }

    static func backgroundStyle(_ style: StudioEdit.Style) -> BackgroundStyle {
        var background = BackgroundStyle()
        background.preset = BackgroundPreset(rawValue: style.background) ?? .graphite
        background.customColor = style.customColor.map { RGBColor(red: $0.red, green: $0.green, blue: $0.blue) }
        return background
    }
}
