import CoreGraphics

/// Grab points of a pending area: four corners and four edges.
///
/// View coordinates (origin at the bottom left): `top` is `maxY`.
nonisolated enum SelectionHandle: CaseIterable, Sendable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    /// Smallest area a handle can shrink to, in points.
    static let minimumSize: CGFloat = 8

    private var movesMinX: Bool { self == .topLeft || self == .left || self == .bottomLeft }
    private var movesMaxX: Bool { self == .topRight || self == .right || self == .bottomRight }
    private var movesMinY: Bool { self == .bottomLeft || self == .bottom || self == .bottomRight }
    private var movesMaxY: Bool { self == .topLeft || self == .top || self == .topRight }

    /// Handle under `point`, if any. Corners win over edges, and the grab zone
    /// straddles the frame so the AF brackets (drawn just outside) stay grabbable.
    /// On a small area the zone shrinks inward, so its middle third still moves it.
    static func hit(_ point: CGPoint, in rect: CGRect, tolerance: CGFloat = 8) -> SelectionHandle? {
        let tolX = Swift.min(tolerance, rect.width / 3), tolY = Swift.min(tolerance, rect.height / 3)
        // Full tolerance outside the frame, reduced tolerance inside it.
        let nearLeft = point.x >= rect.minX - tolerance && point.x <= rect.minX + tolX
        let nearRight = point.x <= rect.maxX + tolerance && point.x >= rect.maxX - tolX
        let nearBottom = point.y >= rect.minY - tolerance && point.y <= rect.minY + tolY
        let nearTop = point.y <= rect.maxY + tolerance && point.y >= rect.maxY - tolY
        let withinX = point.x >= rect.minX - tolerance && point.x <= rect.maxX + tolerance
        let withinY = point.y >= rect.minY - tolerance && point.y <= rect.maxY + tolerance
        guard withinX, withinY else { return nil }
        // On a tiny area both edges are "near": keep the closest one.
        let left = nearLeft && (!nearRight || abs(point.x - rect.minX) <= abs(point.x - rect.maxX))
        let right = nearRight && !left
        let bottom = nearBottom && (!nearTop || abs(point.y - rect.minY) <= abs(point.y - rect.maxY))
        let top = nearTop && !bottom
        switch (left, right, bottom, top) {
        case (true, _, _, true): return .topLeft
        case (_, true, _, true): return .topRight
        case (true, _, true, _): return .bottomLeft
        case (_, true, true, _): return .bottomRight
        case (true, _, _, _): return .left
        case (_, true, _, _): return .right
        case (_, _, true, _): return .bottom
        case (_, _, _, true): return .top
        default: return nil
        }
    }

    /// `rect` with this handle's edges moved by (`dx`, `dy`), kept inside `bounds`
    /// and never smaller than `minimumSize`: the opposite edges stay put.
    func resize(_ rect: CGRect, dx: CGFloat, dy: CGFloat, within bounds: CGRect) -> CGRect {
        let min = Self.minimumSize
        var minX = rect.minX, maxX = rect.maxX, minY = rect.minY, maxY = rect.maxY
        if movesMinX { minX = Swift.min(Swift.max(minX + dx, bounds.minX), maxX - min) }
        if movesMaxX { maxX = Swift.max(Swift.min(maxX + dx, bounds.maxX), minX + min) }
        if movesMinY { minY = Swift.min(Swift.max(minY + dy, bounds.minY), maxY - min) }
        if movesMaxY { maxY = Swift.max(Swift.min(maxY + dy, bounds.maxY), minY + min) }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}
