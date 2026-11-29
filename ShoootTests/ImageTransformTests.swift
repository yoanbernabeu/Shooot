import CoreGraphics
import Testing

/// The image and annotations must move together: a marked pixel must end up
/// exactly where `map` sends its center.
@Suite struct ImageTransformTests {
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Transparent w×h image with a single red pixel at (x, y), top-left origin.
    private func image(width: Int, height: Int, marked: (x: Int, y: Int)) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: Self.space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: marked.x, y: height - 1 - marked.y, width: 1, height: 1))
        return context.makeImage()!
    }

    private func redPixels(_ image: CGImage) -> [(x: Int, y: Int)] {
        let w = image.width, h = image.height
        let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: Self.space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let data = context.data!.assumingMemoryBound(to: UInt8.self)
        var found: [(Int, Int)] = []
        // The buffer is stored top to bottom in memory.
        for y in 0..<h { for x in 0..<w where data[(y * w + x) * 4] > 128 { found.append((x, y)) } }
        return found
    }

    @Test(arguments: ImageTransform.allCases)
    func pixelFollowsMappedPoint(_ transform: ImageTransform) throws {
        let (w, h) = (7, 4)
        for marked in [(0, 0), (6, 0), (2, 1), (6, 3), (0, 3)] {
            let source = image(width: w, height: h, marked: marked)
            let result = try #require(transform.apply(to: source))
            #expect(result.width == (transform.swapsAxes ? h : w))
            #expect(result.height == (transform.swapsAxes ? w : h))
            let center = CGPoint(x: Double(marked.0) + 0.5, y: Double(marked.1) + 0.5)
            let mapped = transform.map(center, in: CGSize(width: w, height: h))
            let pixels = redPixels(result)
            #expect(pixels.count == 1)
            #expect(pixels.first?.x == Int(mapped.x.rounded(.down)))
            #expect(pixels.first?.y == Int(mapped.y.rounded(.down)))
        }
    }

    @Test func fourClockwiseTurnsAreIdentity() {
        let size = CGSize(width: 300, height: 120)
        var p = CGPoint(x: 42, y: 17)
        var s = size
        for _ in 0..<4 {
            p = ImageTransform.rotateClockwise.map(p, in: s)
            s = CGSize(width: s.height, height: s.width)
        }
        #expect(p == CGPoint(x: 42, y: 17))
        #expect(s == size)
    }

    @Test func clockwiseThenCounterclockwiseIsIdentity() {
        let size = CGSize(width: 300, height: 120)
        let p = CGPoint(x: 42, y: 17)
        let turned = ImageTransform.rotateClockwise.map(p, in: size)
        let back = ImageTransform.rotateCounterclockwise.map(turned, in: CGSize(width: size.height, height: size.width))
        #expect(back == p)
    }
}
