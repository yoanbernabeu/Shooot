import CoreGraphics
import Testing

/// Auto-balance margin detection, on synthetic captures.
@Suite struct ContentBoundsTests {
    typealias RGBA = (r: UInt8, g: UInt8, b: UInt8, a: UInt8)

    /// Buffer of `width`×`height` filled with `fill`, with a premultiplied writer.
    struct Canvas {
        let width: Int
        let height: Int
        var bytes: [UInt8]

        init(width: Int, height: Int, fill: RGBA) {
            self.width = width; self.height = height
            bytes = [UInt8](repeating: 0, count: width * height * 4)
            self.fill(CGRect(x: 0, y: 0, width: width, height: height), fill)
        }

        mutating func set(_ x: Int, _ y: Int, _ c: RGBA) {
            let o = (y * width + x) * 4
            let a = Int(c.a)
            bytes[o] = UInt8(Int(c.r) * a / 255); bytes[o + 1] = UInt8(Int(c.g) * a / 255)
            bytes[o + 2] = UInt8(Int(c.b) * a / 255); bytes[o + 3] = c.a
        }

        mutating func fill(_ rect: CGRect, _ c: RGBA) {
            for y in Int(rect.minY)..<Int(rect.maxY) { for x in Int(rect.minX)..<Int(rect.maxX) { set(x, y, c) } }
        }

        var pixels: ContentBounds.Pixels { ContentBounds.Pixels(width: width, height: height, bytes: bytes) }
    }

    static let white: RGBA = (255, 255, 255, 255)
    static let dark: RGBA = (30, 30, 34, 255)
    static let ink: RGBA = (20, 90, 200, 255)
    static let clear: RGBA = (0, 0, 0, 0)

    @Test func contentOnWhite() throws {
        var canvas = Canvas(width: 400, height: 300, fill: Self.white)
        canvas.fill(CGRect(x: 120, y: 80, width: 100, height: 60), Self.ink)
        let detection = try #require(ContentBounds.detect(canvas.pixels))
        #expect(detection.content == CGRect(x: 120, y: 80, width: 100, height: 60))
        #expect(!detection.isShadowedWindow)
        // Breathing room on every side, never cutting the content.
        let room = ContentBounds.breathing(for: detection.content.size, scale: 1)
        #expect(detection.rect == detection.content.insetBy(dx: -room, dy: -room))
        #expect(ContentBounds.trims(detection.rect, in: CGSize(width: 400, height: 300)))
    }

    @Test func contentOnDark() throws {
        var canvas = Canvas(width: 320, height: 240, fill: Self.dark)
        canvas.fill(CGRect(x: 3, y: 50, width: 200, height: 100), (230, 230, 235, 255))
        let detection = try #require(ContentBounds.detect(canvas.pixels))
        #expect(detection.content == CGRect(x: 3, y: 50, width: 200, height: 100))
        // The breathing room stops at the image edge.
        #expect(detection.rect.minX == 0)
    }

    @Test func antialiasedEdgesStayInside() throws {
        var canvas = Canvas(width: 300, height: 200, fill: Self.white)
        let solid = CGRect(x: 100, y: 60, width: 80, height: 50)
        canvas.fill(solid, Self.ink)
        // A 1px blended ring (half ink, half white) around the shape, like anti-aliased text or shapes.
        let blend: RGBA = (137, 172, 227, 255)
        for x in 99...180 { canvas.set(x, 59, blend); canvas.set(x, 110, blend) }
        for y in 59...110 { canvas.set(99, y, blend); canvas.set(180, y, blend) }
        let detection = try #require(ContentBounds.detect(canvas.pixels))
        #expect(detection.content == solid.insetBy(dx: -1, dy: -1))
        #expect(detection.rect.contains(solid.insetBy(dx: -1, dy: -1)))
    }

    @Test func faintAntialiasingIsCoveredByBreathingRoom() throws {
        var canvas = Canvas(width: 300, height: 200, fill: Self.white)
        let solid = CGRect(x: 100, y: 60, width: 80, height: 50)
        canvas.fill(solid, Self.ink)
        // A barely visible fringe (within tolerance) is trimmed as margin but stays in the kept area.
        let faint: RGBA = (245, 248, 252, 255)
        for x in 100..<180 { canvas.set(x, 59, faint) }
        let detection = try #require(ContentBounds.detect(canvas.pixels))
        #expect(detection.content == solid)
        #expect(detection.rect.contains(CGRect(x: 100, y: 59, width: 80, height: 1)))
    }

    @Test func subtleNoiseIsMargin() throws {
        var canvas = Canvas(width: 600, height: 400, fill: Self.white)
        var generator = SplitMix(seed: 42)
        for y in 0..<400 {
            for x in 0..<600 {
                let v = UInt8(255 - Int(generator.next() % 12))
                canvas.set(x, y, (v, v, UInt8(max(0, Int(v) - Int(generator.next() % 6))), 255))
            }
        }
        // Sparse dust: a few isolated, strongly different pixels in the margin.
        for (x, y) in [(15, 20), (500, 10), (580, 390), (40, 350)] { canvas.set(x, y, (0, 0, 0, 255)) }
        let content = CGRect(x: 200, y: 150, width: 150, height: 90)
        canvas.fill(content, Self.ink)
        let detection = try #require(ContentBounds.detect(canvas.pixels))
        #expect(detection.content == content)
    }

    @Test func uniformImageHasNoContent() {
        #expect(ContentBounds.detect(Canvas(width: 200, height: 120, fill: Self.white).pixels) == nil)
        #expect(ContentBounds.detect(Canvas(width: 200, height: 120, fill: Self.dark).pixels) == nil)
        #expect(ContentBounds.detect(Canvas(width: 200, height: 120, fill: Self.clear).pixels) == nil)
    }

    @Test func contentTouchingAnEdgeIsNotTrimmedThere() throws {
        var canvas = Canvas(width: 300, height: 200, fill: Self.white)
        let content = CGRect(x: 0, y: 40, width: 180, height: 160)
        canvas.fill(content, Self.ink)
        let detection = try #require(ContentBounds.detect(canvas.pixels))
        #expect(detection.content == content)
        #expect(detection.rect.minX == 0)
        #expect(detection.rect.maxY == 200)
    }

    @Test func contentFillingTheImageIsNotATrim() throws {
        var canvas = Canvas(width: 300, height: 200, fill: Self.ink)
        // A screenshot of a busy UI: every edge crosses content.
        for x in stride(from: 0, to: 300, by: 7) { canvas.fill(CGRect(x: x, y: 0, width: 2, height: 200), Self.white) }
        canvas.fill(CGRect(x: 0, y: 0, width: 300, height: 3), Self.white)
        canvas.fill(CGRect(x: 0, y: 0, width: 3, height: 200), Self.white)
        let detection = try #require(ContentBounds.detect(canvas.pixels))
        #expect(!ContentBounds.trims(detection.rect, in: CGSize(width: 300, height: 200)))
    }

    @Test func differentColorPerEdge() throws {
        // A top bar of another color: each edge is compared to its own color.
        var canvas = Canvas(width: 300, height: 200, fill: Self.white)
        canvas.fill(CGRect(x: 0, y: 0, width: 300, height: 20), (240, 240, 240, 255))
        let content = CGRect(x: 60, y: 70, width: 100, height: 40)
        canvas.fill(content, Self.ink)
        let detection = try #require(ContentBounds.detect(canvas.pixels))
        #expect(detection.content == content)
    }

    @Test func transparentMarginsCutOut() throws {
        var canvas = Canvas(width: 240, height: 180, fill: Self.clear)
        let logo = CGRect(x: 70, y: 50, width: 60, height: 40)
        canvas.fill(logo, Self.ink)
        // Soft anti-aliased edge, partly transparent.
        for x in 70..<130 { canvas.set(x, 49, (20, 90, 200, 90)) }
        let detection = try #require(ContentBounds.detect(canvas.pixels))
        #expect(!detection.isShadowedWindow)
        #expect(detection.content == CGRect(x: 70, y: 49, width: 60, height: 41))
        #expect(detection.rect.contains(detection.content))
    }

    @Test func windowWithShadowKeepsTheWindowOnly() throws {
        var canvas = Canvas(width: 400, height: 300, fill: Self.clear)
        let window = CGRect(x: 60, y: 40, width: 280, height: 200)
        // macOS-like shadow: a halo, deeper at the bottom, fading out.
        for ring in stride(from: 40, to: 0, by: -1) {
            let alpha = UInt8(max(8, 110 - ring * 2))
            let halo = CGRect(x: window.minX - CGFloat(ring), y: window.minY - CGFloat(ring) / 2,
                              width: window.width + CGFloat(ring * 2), height: window.height + CGFloat(ring) * 1.5)
                .intersection(CGRect(x: 0, y: 0, width: 400, height: 300))
            canvas.fill(halo, (0, 0, 0, alpha))
        }
        canvas.fill(window, (236, 236, 236, 255))
        // Rounded corners of radius 12: transparent outside the arc.
        let radius = 12
        for dy in 0..<radius {
            for dx in 0..<radius {
                let ddx = Double(radius - dx) - 0.5, ddy = Double(radius - dy) - 0.5
                guard ddx * ddx + ddy * ddy > Double(radius * radius) else { continue }
                for (x, y) in [(60 + dx, 40 + dy), (339 - dx, 40 + dy), (60 + dx, 239 - dy), (339 - dx, 239 - dy)] {
                    canvas.set(x, y, (0, 0, 0, 100))
                }
            }
        }
        let detection = try #require(ContentBounds.detect(canvas.pixels))
        #expect(detection.isShadowedWindow)
        #expect(detection.rect == window)
        #expect(abs(detection.cornerRadius - CGFloat(radius)) <= 3)
    }

    @Test func detectionInsideRegionReportsImageCoordinates() throws {
        var canvas = Canvas(width: 300, height: 200, fill: Self.white)
        canvas.fill(CGRect(x: 150, y: 100, width: 40, height: 30), Self.ink)
        let image = try #require(makeImage(canvas))
        let detection = try #require(ContentBounds.detect(in: image, region: CGRect(x: 100, y: 50, width: 200, height: 150)))
        #expect(detection.content == CGRect(x: 150, y: 100, width: 40, height: 30))
    }

    @Test func retinaBreathingRoomScales() {
        let content = CGSize(width: 100, height: 100)
        #expect(ContentBounds.breathing(for: content, scale: 2) == 12)
        #expect(ContentBounds.breathing(for: CGSize(width: 4000, height: 3000), scale: 2) == 48)
    }

    private func makeImage(_ canvas: Canvas) -> CGImage? {
        var bytes = canvas.bytes
        return bytes.withUnsafeMutableBytes { buffer in
            CGContext(data: buffer.baseAddress, width: canvas.width, height: canvas.height, bitsPerComponent: 8,
                      bytesPerRow: canvas.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
    }
}

/// Deterministic pseudo-random numbers, so noisy fixtures are reproducible.
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
