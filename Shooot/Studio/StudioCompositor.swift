import AVFoundation
import CoreImage
import CoreVideo
import Metal

/// The single instruction of a studio composition: carries the plan and the track IDs.
nonisolated final class StudioInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid

    let screenTrackID: CMPersistentTrackID
    let cameraTrackID: CMPersistentTrackID?
    let plan: StudioPlanBox

    init(timeRange: CMTimeRange, screenTrackID: CMPersistentTrackID, cameraTrackID: CMPersistentTrackID?, plan: StudioPlanBox) {
        self.timeRange = timeRange
        self.screenTrackID = screenTrackID
        self.cameraTrackID = cameraTrackID
        self.plan = plan
        requiredSourceTrackIDs = ([screenTrackID] + (cameraTrackID.map { [$0] } ?? [])).map { NSNumber(value: $0) }
    }
}

/// Draws every studio frame, for the preview and the export alike (what you see is what
/// you get): background, zoomed recording in its rounded frame, cursor, click rings,
/// camera bubble, overlays. Core Image on a Metal-backed context.
nonisolated final class StudioCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    /// Shared GPU context: creating one per compositor would reload every kernel.
    static let context: CIContext = {
        let options: [CIContextOption: Any] = [.cacheIntermediates: false, .name: "Shooot Studio"]
        if let device = MTLCreateSystemDefaultDevice() { return CIContext(mtlDevice: device, options: options) }
        return CIContext(options: options)
    }()

    static let outputColorSpace = CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpaceCreateDeviceRGB()

    private let queue = DispatchQueue(label: "app.shooot.studio.compositor", qos: .userInteractive)
    private let renderContextLock = NSLock()
    private var renderContext: AVVideoCompositionRenderContext?
    /// Bumped by `cancelAllPendingVideoCompositionRequests`: queued requests from before are dropped.
    private var generation = 0

    let sourcePixelBufferAttributes: [String: any Sendable]? = [
        kCVPixelBufferPixelFormatTypeKey as String: [
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelFormatType_32BGRA,
        ],
        kCVPixelBufferMetalCompatibilityKey as String: true,
    ]

    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferMetalCompatibilityKey as String: true,
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: String](),
    ]

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {
        renderContextLock.withLock { renderContext = newRenderContext }
    }

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        let expected = renderContextLock.withLock { generation }
        queue.async { [self] in
            let current = renderContextLock.withLock { generation }
            guard current == expected else { return request.finishCancelledRequest() }
            autoreleasepool {
                if let buffer = render(request) {
                    request.finish(withComposedVideoFrame: buffer)
                } else {
                    request.finish(with: NSError(domain: AVFoundationErrorDomain, code: AVError.Code.unknown.rawValue))
                }
            }
        }
    }

    func cancelAllPendingVideoCompositionRequests() {
        renderContextLock.withLock { generation += 1 }
    }

    // MARK: - Frame

    private func render(_ request: AVAsynchronousVideoCompositionRequest) -> CVPixelBuffer? {
        guard let instruction = request.videoCompositionInstruction as? StudioInstruction,
              let output = renderContextLock.withLock({ renderContext })?.newPixelBuffer()
        else { return nil }
        let plan = instruction.plan.plan
        let outputTime = request.compositionTime.seconds
        let screen = request.sourceFrame(byTrackID: instruction.screenTrackID).map { CIImage(cvPixelBuffer: $0) }
        let camera = instruction.cameraTrackID.flatMap { request.sourceFrame(byTrackID: $0) }.map { CIImage(cvPixelBuffer: $0) }
        let frameDuration = request.renderContext.videoComposition.frameDuration.seconds
        var image = Self.compose(plan: plan, screen: screen, camera: camera, outputTime: outputTime, frameDuration: frameDuration.isFinite ? frameDuration : 1.0 / 60)

        // A plan built for another frame shape (edit in flight): fit it rather than crop.
        let target = CGSize(width: CVPixelBufferGetWidth(output), height: CVPixelBufferGetHeight(output))
        if target != plan.layout.canvas {
            let scale = min(target.width / plan.layout.canvas.width, target.height / plan.layout.canvas.height)
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        Self.context.render(image, to: output, bounds: CGRect(origin: .zero, size: target), colorSpace: Self.outputColorSpace)
        return output
    }

    /// One frame as a Core Image graph (no rendering): shared with tests and thumbnails.
    static func compose(plan: StudioRenderPlan, screen: CIImage?, camera: CIImage?, outputTime: Double, frameDuration: Double) -> CIImage {
        let sourceTime = plan.timeline.sourceTime(forOutput: outputTime)
        let previousSourceTime = plan.timeline.sourceTime(forOutput: max(0, outputTime - frameDuration))
        let viewport = plan.zoom.viewport(at: sourceTime)
        let previousViewport = plan.zoom.viewport(at: previousSourceTime)
        let contentRect = plan.contentRect
        // The visible part of the recording, in points, spans the content area.
        let pixelsPerPoint = contentRect.width / max(plan.pointSize.width * viewport.rect.width, 1e-6)
        let frame = StudioFrameContext(
            sourceTime: sourceTime,
            outputTime: outputTime,
            previousSourceTime: previousSourceTime,
            isContinuous: plan.timeline.clipIndex(atSource: previousSourceTime) == plan.timeline.clipIndex(atSource: sourceTime),
            previousViewport: previousViewport,
            viewport: viewport,
            layout: plan.layout,
            contentRect: contentRect,
            pixelsPerPoint: pixelsPerPoint
        )

        // 1. The recording, cropped to the viewport and scaled into the frame.
        var content = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: contentRect)
        if let screen {
            content = zoomed(screen, viewport: viewport, into: contentRect).composited(over: content)
        }
        for effect in plan.effects { content = effect.apply(to: content, frame: frame) }

        // 2. Click rings, then the cursor, scaled with the zoom.
        if plan.cursorSettings.visible, let cursor = plan.cursor {
            if plan.cursorSettings.clickEffect {
                for ring in cursor.rings(at: sourceTime) {
                    content = drawRing(ring, viewport: viewport, contentRect: contentRect, pixelsPerPoint: pixelsPerPoint).composited(over: content)
                }
            }
            if let state = cursor.state(at: sourceTime, hideWhenIdle: plan.cursorSettings.hideWhenIdle), state.opacity > 0.001,
               let sprite = state.imageIndex.flatMap({ $0 < plan.cursorSprites.count ? plan.cursorSprites[$0] : nil }) ?? plan.defaultCursor {
                var image = drawCursor(sprite, state: state, size: plan.cursorSettings.size, viewport: viewport, contentRect: contentRect, pixelsPerPoint: pixelsPerPoint)
                if plan.cursorMotionBlur, frame.isContinuous, let previous = cursor.state(at: previousSourceTime, hideWhenIdle: false) {
                    let from = canvasPoint(previous.position, viewport: previousViewport, contentRect: contentRect)
                    let to = canvasPoint(state.position, viewport: viewport, contentRect: contentRect)
                    image = StudioMotionBlur.cursor(image, from: from, to: to, size: contentRect.size)
                }
                content = image.composited(over: content)
            }
        }
        for overlay in plan.overlays where overlay.layer == .content {
            if let image = overlay.image(for: frame) { content = image.composited(over: content) }
        }

        // 3. Into the rounded frame, over the backdrop.
        var image = content.cropped(to: contentRect).applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: plan.backdrop,
            kCIInputMaskImageKey: plan.contentMask,
        ])

        // 4. Camera bubble.
        if let cameraPlan = plan.camera, let camera {
            let opacity = cameraOpacity(cameraPlan.settings, at: sourceTime)
            if opacity > 0.001 {
                image = drawCamera(camera, plan: cameraPlan, opacity: opacity, over: image)
            }
        }
        for overlay in plan.overlays where overlay.layer == .canvas {
            if let overlayImage = overlay.image(for: frame) { image = overlayImage.composited(over: image) }
        }
        return image.cropped(to: CGRect(origin: .zero, size: plan.layout.canvas))
    }

    /// The viewport's part of the recording, scaled into `rect` (Core Image coordinates).
    static func zoomed(_ screen: CIImage, viewport: Viewport, into rect: CGRect) -> CIImage {
        let extent = screen.extent
        let visible = viewport.rect
        let crop = CGRect(
            x: extent.minX + visible.minX * extent.width,
            y: extent.minY + (1 - visible.maxY) * extent.height,
            width: visible.width * extent.width,
            height: visible.height * extent.height
        )
        let scaleX = rect.width / max(crop.width, 1), scaleY = rect.height / max(crop.height, 1)
        // Clamped so edge pixels don't blend with transparency when filtered.
        var image = screen.clampedToExtent().cropped(to: crop)
            .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
        if scaleX < 0.75 {
            // Strong downscale (Retina source into a small frame): Lanczos keeps text legible.
            image = image.applyingFilter("CILanczosScaleTransform", parameters: [
                kCIInputScaleKey: scaleY,
                kCIInputAspectRatioKey: scaleX / max(scaleY, 1e-6),
            ])
        } else {
            image = image.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        }
        return image.transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY)).cropped(to: rect)
    }

    /// Where a normalised recording point lands on the canvas (Core Image coordinates).
    static func canvasPoint(_ point: CGPoint, viewport: Viewport, contentRect: CGRect) -> CGPoint {
        let projected = viewport.project(point)
        return CGPoint(x: contentRect.minX + projected.x * contentRect.width, y: contentRect.maxY - projected.y * contentRect.height)
    }

    private static func drawCursor(_ sprite: StudioCursorSprite, state: CursorPath.State, size: Double, viewport: Viewport, contentRect: CGRect, pixelsPerPoint: CGFloat) -> CIImage {
        let point = canvasPoint(state.position, viewport: viewport, contentRect: contentRect)
        let press = 1 - 0.12 * CGFloat(state.press)
        let pointsToPixels = pixelsPerPoint * CGFloat(size) * press
        let width = sprite.size.width * pointsToPixels
        let height = sprite.size.height * pointsToPixels
        let extent = sprite.image.extent
        guard extent.width > 0, extent.height > 0, width > 0.5 else { return CIImage.empty() }
        let hotX = sprite.hotSpot.x * pointsToPixels, hotY = sprite.hotSpot.y * pointsToPixels
        var image = sprite.image
            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: width / extent.width, y: height / extent.height))
            .transformed(by: CGAffineTransform(translationX: point.x - hotX, y: point.y + hotY - height))
        if state.opacity < 0.999 { image = withOpacity(image, state.opacity) }
        return image
    }

    private static func drawRing(_ ring: CursorPath.Ring, viewport: Viewport, contentRect: CGRect, pixelsPerPoint: CGFloat) -> CIImage {
        let point = canvasPoint(ring.point, viewport: viewport, contentRect: contentRect)
        let eased = 1 - pow(1 - ring.progress, 3)
        let diameter = (14 + 30 * CGFloat(eased)) * pixelsPerPoint
        let sprite = StudioRenderPlan.ringSprite
        let scale = diameter / max(sprite.extent.width, 1)
        let image = sprite
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .transformed(by: CGAffineTransform(translationX: point.x - diameter / 2, y: point.y - diameter / 2))
        return withOpacity(image, 1 - ring.progress)
    }

    /// Fades the bubble in and out around hidden ranges.
    static func cameraOpacity(_ settings: StudioEdit.CameraSettings, at time: Double) -> Double {
        let fade = 0.25
        var opacity = 1.0
        for range in settings.hidden {
            if time >= range.start, time < range.end { return 0 }
            let distance = time < range.start ? range.start - time : time - range.end
            opacity = min(opacity, min(1, distance / fade))
        }
        return opacity
    }

    private static func drawCamera(_ camera: CIImage, plan: StudioRenderPlan.CameraPlan, opacity: Double, over image: CIImage) -> CIImage {
        var source = camera.transformed(by: CGAffineTransform(translationX: -camera.extent.minX, y: -camera.extent.minY))
        let width = source.extent.width, height = source.extent.height
        guard width > 0, height > 0 else { return image }
        if plan.mirrored {
            // The person framed themselves in a mirrored preview: show them the same way.
            source = source.transformed(by: CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -width, y: 0))
        }
        // Aspect-fill the square bubble, centred.
        let rect = plan.rect
        let scale = max(rect.width / width, rect.height / height)
        source = source
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .transformed(by: CGAffineTransform(translationX: rect.midX - width * scale / 2, y: rect.midY - height * scale / 2))
            .cropped(to: rect)
        let bubble = source.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty(),
            kCIInputMaskImageKey: plan.mask,
        ])
        let layered = plan.border.composited(over: bubble.composited(over: plan.shadow))
        return (opacity < 0.999 ? withOpacity(layered, opacity) : layered).composited(over: image)
    }

    static func withOpacity(_ image: CIImage, _ opacity: Double) -> CIImage {
        image.applyingFilter("CIColorMatrix", parameters: [
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(max(0, min(1, opacity)))),
        ])
    }
}
