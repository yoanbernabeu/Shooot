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
        let motion = Self.motion(from: frame.previousViewport, to: frame.viewport, size: rect.size)
        let cap = Self.cap(for: rect.size)
        switch motion {
        case .still:
            return content
        case let .pan(dx, dy):
            let length = min(hypot(dx, dy) * Self.shutter, cap)
            // Screen motion is top-left based; Core Image's y axis points up.
            return content.clampedToExtent().applyingFilter("CIMotionBlur", parameters: [
                kCIInputRadiusKey: length / 2,
                kCIInputAngleKey: atan2(-dy, dx),
            ]).cropped(to: rect)
        case let .zoom(center, amount):
            let point = CIVector(x: rect.minX + center.x * rect.width, y: rect.maxY - center.y * rect.height)
            return content.clampedToExtent().applyingFilter("CIZoomBlur", parameters: [
                kCIInputCenterKey: point,
                kCIInputAmountKey: min(amount * Self.shutter, cap),
            ]).cropped(to: rect)
        }
    }

    enum Motion: Equatable {
        case still
        /// Screen displacement in pixels (x right, y down).
        case pan(dx: CGFloat, dy: CGFloat)
        /// Zoom around `center` (normalised on screen, top-left origin); `amount` = pixels
        /// moved at the frame's edge.
        case zoom(center: CGPoint, amount: CGFloat)
    }

    /// Half of the motion between two frames is blurred (a 180° shutter).
    static let shutter: CGFloat = 0.5
    /// Below this many pixels of motion, nothing is blurred.
    static let threshold: CGFloat = 2

    /// Longest blur, in pixels: subtle even on a fast transition.
    static func cap(for size: CGSize) -> CGFloat {
        max(4, min(size.width, size.height) * 0.02)
    }

    /// How the recording moved on screen between two viewports shown in a `size` area.
    static func motion(from previous: Viewport, to current: Viewport, size: CGSize) -> Motion {
        let old = previous.rect, new = current.rect
        guard old.width > 0, new.width > 0 else { return .still }
        // Zoom: how far the frame's edge moves relative to the point that stays put.
        let zoom = abs(old.width / new.width - 1) * max(size.width, size.height) / 2
        let delta = new.width - old.width
        if zoom >= threshold, abs(delta) > 1e-9 {
            // The recording point that stays put on screen; a zoom when it is in view.
            let fixed = CGPoint(
                x: (old.minX * new.width - new.minX * old.width) / delta,
                y: (old.minY * new.height - new.minY * old.height) / delta
            )
            let projected = current.project(fixed)
            if (-0.25...1.25).contains(projected.x), (-0.25...1.25).contains(projected.y) {
                return .zoom(center: CGPoint(x: min(max(projected.x, 0), 1), y: min(max(projected.y, 0), 1)), amount: zoom)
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
