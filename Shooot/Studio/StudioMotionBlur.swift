import CoreGraphics
import CoreImage
import Foundation

/// Motion blur of the recording while the camera moves (zoom transitions, pans following
/// the pointer), like a real camera's shutter: proportional to the motion between two
/// frames, capped so text stays readable, and skipped entirely when nearly still (most
/// frames), so the preview keeps its frame rate.
nonisolated struct StudioMotionBlur: StudioContentEffect {
    func apply(to content: CIImage, frame: StudioFrameContext) -> CIImage {
        guard frame.isContinuous else { return content }
        let rect = frame.contentRect
        switch Self.blur(from: frame.previousViewport, to: frame.viewport, size: rect.size) {
        case nil:
            return content
        case let .linear(length, angle):
            return content.clampedToExtent().applyingFilter("CIMotionBlur", parameters: [
                // CIMotionBlur spreads a pixel over about twice its radius.
                kCIInputRadiusKey: length / 2,
                kCIInputAngleKey: angle,
            ]).cropped(to: rect)
        case let .radial(center, amount, _):
            let point = CIVector(x: rect.minX + center.x * rect.width, y: rect.maxY - center.y * rect.height)
            return content.clampedToExtent().applyingFilter("CIZoomBlur", parameters: [
                kCIInputCenterKey: point,
                kCIInputAmountKey: amount,
            ]).cropped(to: rect)
        }
    }

    enum Motion: Equatable {
        case still
        /// Screen displacement in pixels (x right, y down).
        case pan(dx: CGFloat, dy: CGFloat)
        /// Zoom around `center` (normalised on screen, top-left origin); `amount` = pixels
        /// moved by the frame corner farthest from it.
        case zoom(center: CGPoint, amount: CGFloat)
    }

    /// The filter to apply, in Core Image's own units.
    enum Blur: Equatable {
        /// CIMotionBlur: `length` in pixels, `angle` in radians (Core Image, y up).
        case linear(length: CGFloat, angle: CGFloat)
        /// CIZoomBlur around `center` (normalised, top-left origin). `amount` is the filter's
        /// `inputAmount`, which is *not* pixels; `length` is the resulting smear, in pixels,
        /// at the frame corner farthest from the centre (the longest one in the frame).
        case radial(center: CGPoint, amount: CGFloat, length: CGFloat)

        var length: CGFloat {
            switch self {
            case let .linear(length, _), let .radial(_, _, length): length
            }
        }
    }

    /// Half of the motion between two frames is blurred (a 180° shutter).
    static let shutter: CGFloat = 0.5
    /// Below this many pixels of motion, nothing is blurred.
    static let threshold: CGFloat = 2
    /// CIZoomBlur smears a pixel lying `d` pixels from its centre over about
    /// `zoomBlurSpread × inputAmount × d` pixels (measured): an amount of 10 already
    /// streaks the frame edge over a fifth of the frame, so pixels must be converted.
    static let zoomBlurSpread: CGFloat = 0.02

    /// Longest blur, in pixels: subtle even on a fast transition.
    static func cap(for size: CGSize) -> CGFloat {
        max(4, min(size.width, size.height) * 0.02)
    }

    /// The blur for a move between two viewports shown in a `size` area, or nil when still.
    static func blur(from previous: Viewport, to current: Viewport, size: CGSize) -> Blur? {
        let cap = cap(for: size)
        switch motion(from: previous, to: current, size: size) {
        case .still:
            return nil
        case let .pan(dx, dy):
            // Screen motion is top-left based; Core Image's y axis points up.
            return .linear(length: min(hypot(dx, dy) * shutter, cap), angle: atan2(-dy, dx))
        case let .zoom(center, amount):
            let length = min(amount * shutter, cap)
            let distance = max(farthestCorner(from: center, size: size), 1)
            return .radial(center: center, amount: length / (zoomBlurSpread * distance), length: length)
        }
    }

    /// Distance in pixels from a normalised point to the farthest corner of a `size` area.
    static func farthestCorner(from point: CGPoint, size: CGSize) -> CGFloat {
        let x = max(point.x, 1 - point.x) * size.width
        let y = max(point.y, 1 - point.y) * size.height
        return hypot(x, y)
    }

    /// How the recording moved on screen between two viewports shown in a `size` area.
    static func motion(from previous: Viewport, to current: Viewport, size: CGSize) -> Motion {
        let old = previous.rect, new = current.rect
        guard old.width > 0, new.width > 0 else { return .still }
        let delta = new.width - old.width
        if abs(delta) > 1e-9 {
            // The recording point that stays put on screen; a zoom when it is in view.
            let fixed = CGPoint(
                x: (old.minX * new.width - new.minX * old.width) / delta,
                y: (old.minY * new.height - new.minY * old.height) / delta
            )
            let projected = current.project(fixed)
            if (-0.25...1.25).contains(projected.x), (-0.25...1.25).contains(projected.y) {
                let center = CGPoint(x: min(max(projected.x, 0), 1), y: min(max(projected.y, 0), 1))
                // A pixel `d` from the fixed point was `d × new / old` from it a frame ago.
                let amount = abs(1 - new.width / old.width) * farthestCorner(from: center, size: size)
                if amount >= threshold { return .zoom(center: center, amount: amount) }
            }
        }
        // Pan: where the point now at the centre of the screen was one frame earlier.
        let before = previous.project(current.center)
        let dx = (0.5 - before.x) * size.width, dy = (0.5 - before.y) * size.height
        return hypot(dx, dy) >= threshold ? .pan(dx: dx, dy: dy) : .still
    }

    /// Blurs the cursor along its motion on screen (`from` → `to`, Core Image pixels).
    static func cursor(_ image: CIImage, from: CGPoint, to: CGPoint, size: CGSize) -> CIImage {
        let dx = to.x - from.x, dy = to.y - from.y
        let distance = hypot(dx, dy)
        guard distance >= threshold * 4 else { return image }
        let length = min(distance * shutter, cap(for: size) * 1.5)
        return image.applyingFilter("CIMotionBlur", parameters: [
            kCIInputRadiusKey: length / 2,
            kCIInputAngleKey: atan2(dy, dx),
        ])
    }
}
