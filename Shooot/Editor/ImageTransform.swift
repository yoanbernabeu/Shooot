import CoreGraphics

/// Quarter-turn rotation or flip of the image (and of the points that relate to it).
enum ImageTransform: CaseIterable {
    case rotateClockwise, rotateCounterclockwise, flipHorizontal, flipVertical

    var swapsAxes: Bool { self == .rotateClockwise || self == .rotateCounterclockwise }

    /// Position of a point (top-left origin) in an image of size `size` after the transform.
    func map(_ p: CGPoint, in size: CGSize) -> CGPoint {
        switch self {
        case .rotateClockwise: CGPoint(x: size.height - p.y, y: p.x)
        case .rotateCounterclockwise: CGPoint(x: p.y, y: size.width - p.x)
        case .flipHorizontal: CGPoint(x: size.width - p.x, y: p.y)
        case .flipVertical: CGPoint(x: p.x, y: size.height - p.y)
        }
    }

    /// Transformed image, pixel for pixel (no resampling).
    func apply(to image: CGImage) -> CGImage? {
        let w = image.width, h = image.height
        let width = swapsAxes ? h : w, height = swapsAxes ? w : h
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: image.colorSpace ?? sRGB, bitmapInfo: bitmapInfo
        ) ?? CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: sRGB, bitmapInfo: bitmapInfo
        ) else { return nil }
        context.interpolationQuality = .none
        // Core Graphics coordinates (origin at bottom left).
        switch self {
        case .rotateClockwise:
            context.translateBy(x: 0, y: CGFloat(w))
            context.rotate(by: -.pi / 2)
        case .rotateCounterclockwise:
            context.translateBy(x: CGFloat(h), y: 0)
            context.rotate(by: .pi / 2)
        case .flipHorizontal:
            context.translateBy(x: CGFloat(w), y: 0)
            context.scaleBy(x: -1, y: 1)
        case .flipVertical:
            context.translateBy(x: 0, y: CGFloat(h))
            context.scaleBy(x: 1, y: -1)
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return context.makeImage()
    }
}
