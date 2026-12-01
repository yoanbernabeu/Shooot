import CoreGraphics
import Foundation
import ImageIO
import Testing

@Suite struct GIFWriterTests {
    /// RGBA frame filled by `color(x, y)`.
    static func frame(_ width: Int, _ height: Int, _ color: (Int, Int) -> (UInt8, UInt8, UInt8)) -> [UInt8] {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b) = color(x, y)
                let p = (y * width + x) * 4
                pixels[p] = r; pixels[p + 1] = g; pixels[p + 2] = b
            }
        }
        return pixels
    }

    static func encode(_ frames: [([UInt8], Int)], width: Int, height: Int, tolerance: Int = GIFWriter.defaultTolerance) throws -> Data {
        var data = Data()
        let writer = GIFWriter(width: width, height: height, tolerance: tolerance) { data.append($0) }
        for (pixels, delay) in frames { try writer.addFrame(rgba: pixels, delay: delay) }
        try writer.finish()
        return data
    }

    /// Decoded frames (composited by ImageIO) as RGBA, with their delays.
    static func decode(_ data: Data) -> [(pixels: [UInt8], delay: Double)] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return [] }
        return (0..<CGImageSourceGetCount(source)).compactMap { index in
            guard let image = CGImageSourceCreateImageAtIndex(source, index, nil) else { return nil }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let delay = gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? gif?[kCGImagePropertyGIFDelayTime] as? Double ?? 0
            var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
            let context = CGContext(
                data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return (pixels, delay)
        }
    }

    static func maxError(_ a: [UInt8], _ b: [UInt8]) -> Int {
        var worst = 0
        for i in stride(from: 0, to: min(a.count, b.count), by: 4) {
            for c in 0..<3 { worst = max(worst, abs(Int(a[i + c]) - Int(b[i + c]))) }
        }
        return worst
    }

    @Test func flatColoursAreExact() throws {
        let palette: [(UInt8, UInt8, UInt8)] = [(255, 210, 64), (28, 28, 30), (255, 255, 255), (0, 122, 255)]
        let pixels = Self.frame(40, 30) { x, y in palette[(x / 10 + y / 10) % 4] }
        let frames = Self.decode(try Self.encode([(pixels, 10)], width: 40, height: 30))
        #expect(frames.count == 1)
        #expect(Self.maxError(frames[0].pixels, pixels) == 0)
    }

    @Test func noiseWithAFullPaletteSurvivesTableResets() throws {
        // 255 colours (the most a palette holds next to transparency) in random order:
        // thousands of LZW codes, several clear codes.
        var generator = SystemRandomNumberGenerator()
        let values = (0..<(200 * 150)).map { _ in UInt8.random(in: 0...254, using: &generator) }
        let pixels = Self.frame(200, 150) { x, y in let v = values[y * 200 + x]; return (v, 255 &- v, v / 2) }
        let frames = Self.decode(try Self.encode([(pixels, 10)], width: 200, height: 150))
        #expect(Self.maxError(frames[0].pixels, pixels) == 0)
    }

    @Test func gradientsAreQuantisedClosely() throws {
        // 4 096 colours: median cut into 255 entries (one index is kept for transparency),
        // a few levels off on average, a little more in the gradient's far corner.
        let pixels = Self.frame(64, 64) { x, y in (UInt8(x * 4), UInt8(y * 4), 128) }
        let frames = Self.decode(try Self.encode([(pixels, 10)], width: 64, height: 64))
        #expect(frames.count == 1)
        #expect(Self.maxError(frames[0].pixels, pixels) <= 16)
        let total = zip(frames[0].pixels, pixels).enumerated().reduce(0) { sum, item in
            item.offset % 4 == 3 ? sum : sum + abs(Int(item.element.0) - Int(item.element.1))
        }
        #expect(Double(total) / Double(64 * 64 * 3) < 3)
    }

    @Test func onlyTheChangedRectangleIsSent() throws {
        let base = Self.frame(120, 80) { _, _ in (240, 240, 245) }
        let moved = Self.frame(120, 80) { x, y in (50..<60).contains(x) && (20..<35).contains(y) ? (255, 210, 64) : (240, 240, 245) }
        let full = try Self.encode([(base, 7)], width: 120, height: 80)
        let both = try Self.encode([(base, 7), (moved, 7)], width: 120, height: 80)
        // The second frame costs only its 10 × 15 rectangle (+ a one-colour palette).
        #expect(both.count - full.count < 100)
        let frames = Self.decode(both)
        #expect(frames.count == 2)
        #expect(Self.maxError(frames[1].pixels, moved) == 0)
        #expect(GIFWriter.changes(moved, from: base, width: 120, height: 80, tolerance: 0)?.rect == GIFRect(x: 50, y: 20, width: 10, height: 15))
        #expect(GIFWriter.changes(base, from: base, width: 120, height: 80, tolerance: 0) == nil)
    }

    @Test func laterFramesReuseTheFirstPalette() throws {
        // 64 colours on the first frame; the second frame only shuffles them around.
        let colour: (Int) -> (UInt8, UInt8, UInt8) = { i in (UInt8(i * 4), UInt8(255 - i * 4), UInt8(i * 2)) }
        let first = Self.frame(160, 100) { x, y in colour((x / 20 + y / 20 * 8) % 64) }
        let second = Self.frame(160, 100) { x, y in
            (40..<120).contains(x) && (20..<80).contains(y) ? colour((x / 20 + y / 20 * 8 + 5) % 64) : colour((x / 20 + y / 20 * 8) % 64)
        }
        let two = try Self.encode([(first, 7), (second, 7)], width: 160, height: 100)
        // Second frame's image descriptor (40, 20, 80 × 60): no local colour table flag.
        let descriptor = Data([0x2C, 40, 0, 20, 0, 80, 0, 60, 0])
        let range = try #require(two.range(of: descriptor))
        #expect(two[range.upperBound] & 0x80 == 0)
        let frames = Self.decode(two)
        #expect(Self.maxError(frames[1].pixels, second) == 0)
    }

    @Test func unchangedPixelsInsideTheRectangleAreTransparent() throws {
        // Two opposite corners change: the rectangle is the whole frame, but the
        // pixels between them are sent as cheap transparent runs.
        let base = Self.frame(200, 150) { x, y in ((x * 7 + y * 3) % 2 == 0) ? (30, 30, 32) : (220, 220, 225) }
        var corners = base
        for (x, y) in [(0, 0), (199, 149)] {
            let p = (y * 200 + x) * 4
            corners[p] = 255; corners[p + 1] = 210; corners[p + 2] = 64
        }
        let one = try Self.encode([(base, 7)], width: 200, height: 150)
        let two = try Self.encode([(base, 7), (corners, 7)], width: 200, height: 150)
        #expect(GIFWriter.changes(corners, from: base, width: 200, height: 150, tolerance: 0)?.rect == GIFRect(x: 0, y: 0, width: 200, height: 150))
        #expect(two.count - one.count < 600)
        let frames = Self.decode(two)
        #expect(frames.count == 2)
        #expect(Self.maxError(frames[1].pixels, corners) == 0)
    }

    @Test func compressionNoiseIsNotAChange() throws {
        // Video frames of a still screen differ by a level or two here and there.
        let base = Self.frame(64, 48) { x, y in (UInt8(40 + x % 3), 44, UInt8(50 + y % 2)) }
        let noisy = Self.frame(64, 48) { x, y in (UInt8(40 + x % 3 + (x + y) % 3), 45, UInt8(50 + y % 2)) }
        #expect(Self.decode(try Self.encode([(base, 7), (noisy, 7)], width: 64, height: 48)).count == 1)
        #expect(Self.decode(try Self.encode([(base, 7), (noisy, 7)], width: 64, height: 48, tolerance: 0)).count == 2)
    }

    @Test func aSlowFadeIsWrittenOnceItAddsUp() throws {
        // One level per frame: each step is below the tolerance, the total is not.
        let frames: [([UInt8], Int)] = (0..<12).map { step in
            let level = UInt8(100 + step)
            return (Self.frame(32, 32) { _, _ in (level, level, level) }, 7)
        }
        let decoded = Self.decode(try Self.encode(frames, width: 32, height: 32))
        #expect(decoded.count > 1)
        #expect(Self.maxError(decoded.last!.pixels, frames.last!.0) <= GIFWriter.defaultTolerance)
    }

    @Test func darkBackgroundsStayEvenWithManyColours() throws {
        // A gradient forces a median-cut palette; the dark, slightly noisy area below must
        // map each shade to its nearest entry, not to a neighbouring histogram bin's.
        let pixels = Self.frame(128, 96) { x, y in
            y < 48 ? (UInt8(x * 2), UInt8(y * 5), UInt8(255 - x)) : (UInt8(23 + (x + y) % 3), UInt8(23 + (x + y) % 3), UInt8(24 + (x + y) % 3))
        }
        let frames = Self.decode(try Self.encode([(pixels, 10)], width: 128, height: 96))
        let bottom = 48 * 128 * 4
        #expect(Self.maxError(Array(frames[0].pixels[bottom...]), Array(pixels[bottom...])) <= 4)
    }

    @Test func identicalFramesBecomeOneLongerFrame() throws {
        let a = Self.frame(16, 16) { _, _ in (10, 20, 30) }
        let b = Self.frame(16, 16) { x, _ in x < 8 ? (10, 20, 30) : (200, 0, 0) }
        let frames = Self.decode(try Self.encode([(a, 7), (a, 7), (a, 6), (b, 7)], width: 16, height: 16))
        #expect(frames.count == 2)
        #expect(abs(frames[0].delay - 0.20) < 0.001)
        #expect(abs(frames[1].delay - 0.07) < 0.001)
    }

    @Test func emptyGIFIsStillAValidFile() throws {
        let data = try Self.encode([], width: 10, height: 10)
        #expect(data.starts(with: Data("GIF89a".utf8)))
        #expect(data.last == 0x3B)
    }
}
