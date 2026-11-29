import CoreGraphics
import Foundation

/// Pure rules of the event recorder: coordinates, thinning, deduplication and the shift
/// from host-clock times to source time. No AppKit, so it can be tested.
nonisolated enum RecordingEventMath {
    /// Position of `point` in `content`, both in global Cocoa coordinates (origin at the
    /// bottom-left), normalised with (0, 0) at the top-left and (1, 1) at the bottom-right.
    static func normalise(_ point: CGPoint, in content: CGRect) -> CGPoint {
        guard content.width > 0, content.height > 0 else { return .zero }
        return CGPoint(
            x: (point.x - content.minX) / content.width,
            y: (content.maxY - point.y) / content.height
        )
    }

    /// Position of `point` in a recorded window that may have been resized since the
    /// recording started (`window` is its current frame, `recordedSize` its size at the
    /// start, the size of the video). ScreenCaptureKit scales the window to fit the video
    /// and centres it (letterboxing), so the position is mapped into that fitted rect.
    static func normalise(_ point: CGPoint, inWindow window: CGRect, recordedSize: CGSize) -> CGPoint {
        let local = normalise(point, in: window)
        let fitted = fittedRect(window.size, in: recordedSize)
        guard recordedSize.width > 0, recordedSize.height > 0, !fitted.isEmpty else { return local }
        return CGPoint(
            x: (fitted.minX + local.x * fitted.width) / recordedSize.width,
            y: (fitted.minY + local.y * fitted.height) / recordedSize.height
        )
    }

    /// `size` scaled to fit `container` (aspect ratio kept) and centred in it.
    static func fittedRect(_ size: CGSize, in container: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0 else { return .zero }
        let scale = min(container.width / size.width, container.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(x: (container.width - fitted.width) / 2, y: (container.height - fitted.height) / 2, width: fitted.width, height: fitted.height)
    }

    /// A Core Graphics window rect (global, origin at the top-left of the main display)
    /// in Cocoa coordinates (origin at its bottom-left).
    static func cocoaRect(fromQuartz rect: CGRect, mainDisplayHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: mainDisplayHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Mouse-up time to store for a click: only for a drag (moved at least `dragDistance`
    /// points) or a press held at least `holdDuration`; `nil` for a plain click.
    static func clickEnd(down: Double, up: Double, distance: CGFloat) -> Double? {
        guard up >= down else { return nil }
        return distance >= dragDistance || up - down >= holdDuration ? up : nil
    }

    static let dragDistance: CGFloat = 4
    static let holdDuration: Double = 0.3

    /// Shifts pointer samples from host time to source time (`origin` = host time of the
    /// studio video's first frame). Samples before it are dropped, except the last one,
    /// which becomes the position at 0 and keeps the cursor shape known at that moment.
    static func rebase(_ samples: [RecordingEvents.CursorSample], origin: Double) -> [RecordingEvents.CursorSample] {
        var result: [RecordingEvents.CursorSample] = []
        var pending: RecordingEvents.CursorSample?
        var image: Int?
        for sample in samples {
            var shifted = sample
            shifted.t = sample.t - origin
            guard shifted.t >= 0 else {
                if let index = sample.image { image = index }
                pending = shifted
                continue
            }
            if var first = pending {
                // The position held at 0 is the last one seen before the video started.
                first.t = 0
                first.image = image
                if shifted.t > 0 { result.append(first) } else if shifted.image == nil { shifted.image = image }
                pending = nil
            }
            result.append(shifted)
        }
        if var first = pending {
            first.t = 0
            first.image = image
            result.append(first)
        }
        return result
    }

    /// Shifts clicks to source time; clicks before the video started are dropped.
    static func rebase(_ clicks: [RecordingEvents.Click], origin: Double) -> [RecordingEvents.Click] {
        clicks.compactMap { click in
            var shifted = click
            shifted.t = click.t - origin
            shifted.end = click.end.map { $0 - origin }
            return shifted.t >= 0 ? shifted : nil
        }
    }
}

/// Pointer samples kept only when something changed: the pointer moved (in the recorded
/// content, which may itself move) or its shape changed. The first sample is always kept.
nonisolated struct PointerTrack: Sendable {
    private(set) var samples: [RecordingEvents.CursorSample] = []
    private var lastImage: Int?

    /// Smallest change kept, in normalised units (well below a pixel on any display).
    static let epsilon = 1e-5

    /// `image`: index of the current cursor shape, `nil` when unknown.
    mutating func add(t: Double, position: CGPoint, image: Int?) {
        let imageChanged = image != nil && image != lastImage
        if let last = samples.last, !imageChanged,
           abs(last.x - position.x) < Self.epsilon, abs(last.y - position.y) < Self.epsilon {
            return
        }
        samples.append(RecordingEvents.CursorSample(t: t, x: position.x, y: position.y, image: imageChanged ? image : nil))
        if imageChanged { lastImage = image }
    }
}

/// Distinct cursor shapes: the same shape seen again reuses its index.
nonisolated struct CursorImageCatalog<Key: Hashable> {
    private var indices: [Key: Int] = [:]

    var count: Int { indices.count }

    /// Index of a shape already seen, without adding it.
    func existingIndex(for key: Key) -> Int? { indices[key] }

    /// Index of the shape, and whether it is new (its image must be written once).
    mutating func index(for key: Key) -> (index: Int, isNew: Bool) {
        if let index = indices[key] { return (index, false) }
        let index = indices.count
        indices[key] = index
        return (index, true)
    }
}
