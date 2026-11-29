import CoreGraphics
import Foundation

/// Shape of the live camera bubble.
nonisolated enum CameraBubbleShape: String, CaseIterable, Identifiable, Sendable {
    case circle, rounded

    var id: String { rawValue }

    /// Corner radius of the mask for a bubble of `side` points.
    func cornerRadius(side: CGFloat) -> CGFloat {
        self == .circle ? side / 2 : (side * 0.22).rounded()
    }
}

/// Size of the live camera bubble.
nonisolated enum CameraBubbleSize: String, CaseIterable, Identifiable, Sendable {
    case small, medium, large

    var id: String { rawValue }

    /// Side of the (square) bubble, in points.
    var side: CGFloat {
        switch self {
        case .small: 120
        case .medium: 170
        case .large: 240
        }
    }
}

/// Where the bubble sits relative to what is recorded: a corner of the recorded content
/// and the distance from that corner, so a position chosen once follows the next area,
/// window or screen.
nonisolated struct CameraBubbleAnchor: Equatable, Sendable {
    enum Corner: Sendable { case bottomLeft, bottomRight, topLeft, topRight }

    var corner: Corner
    /// Distance from the corner to the bubble's matching corner, in points, positive inward.
    var inset: CGSize

    /// Bottom-right, inside the recorded content.
    static let standard = CameraBubbleAnchor(corner: .bottomRight, inset: CGSize(width: 24, height: 24))

    /// Bubble frame (Cocoa coordinates, origin at the bottom-left) inside `reference`.
    func frame(side: CGFloat, in reference: CGRect) -> CGRect {
        let x = switch corner {
        case .bottomLeft, .topLeft: reference.minX + inset.width
        case .bottomRight, .topRight: reference.maxX - inset.width - side
        }
        let y = switch corner {
        case .bottomLeft, .bottomRight: reference.minY + inset.height
        case .topLeft, .topRight: reference.maxY - inset.height - side
        }
        return CGRect(x: x, y: y, width: side, height: side)
    }

    /// Anchor to the corner of `reference` nearest to the bubble's centre.
    static func nearest(to frame: CGRect, in reference: CGRect) -> CameraBubbleAnchor {
        let right = frame.midX > reference.midX
        let top = frame.midY > reference.midY
        let corner: Corner = switch (right, top) {
        case (false, false): .bottomLeft
        case (true, false): .bottomRight
        case (false, true): .topLeft
        case (true, true): .topRight
        }
        let insetX = right ? reference.maxX - frame.maxX : frame.minX - reference.minX
        let insetY = top ? reference.maxY - frame.maxY : frame.minY - reference.minY
        return CameraBubbleAnchor(corner: corner, inset: CGSize(width: insetX.rounded(), height: insetY.rounded()))
    }
}

/// Pure rules for the camera: device choice, bubble geometry, encoded size.
nonisolated enum CameraMath {
    /// Moves `frame` inside `bounds` (unchanged when it already fits; pinned to the
    /// bottom-left corner when it is larger).
    static func clamp(_ frame: CGRect, to bounds: CGRect) -> CGRect {
        var result = frame
        result.origin.x = max(bounds.minX, min(frame.minX, bounds.maxX - frame.width))
        result.origin.y = max(bounds.minY, min(frame.minY, bounds.maxY - frame.height))
        return result
    }

    /// Camera to use: the preferred one if still connected, otherwise the system's
    /// preferred camera, otherwise the first one. `nil` when there is no camera at all.
    static func deviceID(preferred: String?, available: [String], systemDefault: String?) -> String? {
        if let preferred, available.contains(preferred) { return preferred }
        if let systemDefault, available.contains(systemDefault) { return systemDefault }
        return available.first
    }

    /// Size written to `camera.mov`: native, scaled down to fit 1920 × 1080 (either
    /// orientation), with even dimensions.
    static func recordedSize(width: Int, height: Int) -> (width: Int, height: Int) {
        guard width > 0, height > 0 else { return (2, 2) }
        let landscape = width >= height
        let (maxWidth, maxHeight) = landscape ? (1920.0, 1080.0) : (1080.0, 1920.0)
        let factor = min(1, maxWidth / Double(width), maxHeight / Double(height))
        return (RecordingMath.even(Double(width) * factor), RecordingMath.even(Double(height) * factor))
    }
}
