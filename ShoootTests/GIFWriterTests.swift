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

    static func encode(_ frames: [([UInt8], Int)], width: Int, height: Int) throws -> Data {
        var data = Data()
        let writer = GIFWriter(width: width, height: height) { data.append($0) }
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
        // 256 colours in random order: thousands of LZW codes, several clear codes.
        var generator = SystemRandomNumberGenerator()
        let values = (0..<(200 * 150)).map { _ in UInt8.random(in: 0...255, using: &generator) }
        let pixels = Self.frame(200, 150) { x, y in let v = values[y * 200 + x]; return (v, 255 &- v, v / 2) }
        let frames = Self.decode(try Self.encode([(pixels, 10)], width: 200, height: 150))
        #expect(Self.maxError(frames[0].pixels, pixels) == 0)
    }

    @Test func gradientsAreQuantisedClosely() throws {
        // 4 096 colours: median cut, every pixel within a few levels.
        let pixels = Self.frame(64, 64) { x, y in (UInt8(x * 4), UInt8(y * 4), 128) }
        let frames = Self.decode(try Self.encode([(pixels, 10)], width: 64, height: 64))
        #expect(frames.count == 1)
        #expect(Self.maxError(frames[0].pixels, pixels) <= 12)
    }

    @Test func onlyTheChangedRectangleIsSent() throws {
        let base = Self.frame(120, 80) { _, _ in (240, 240, 245) }
        let moved = Self.frame(120, 80) { x, y in (50..<60).contains(x) && (20..<35).contains(y) ? (255, 210, 64) : (240, 240, 245) }
        let full = try Self.encode([(base, 7)], width: 120, height: 80)
        let both = try Self.encode([(base, 7), (moved, 7)], width: 120, height: 80)
        // The second frame costs only its 10 × 15 rectangle (+ its palette).
        #expect(both.count - full.count < 900)
        let frames = Self.decode(both)
        #expect(frames.count == 2)
        #expect(Self.maxError(frames[1].pixels, moved) == 0)
        #expect(GIFWriter.changedRect(base, moved, width: 120, height: 80) == GIFRect(x: 50, y: 20, width: 10, height: 15))
        #expect(GIFWriter.changedRect(base, base, width: 120, height: 80) == nil)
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
