import CoreGraphics
import Testing

/// Synthetic scrolling capture: a long random page seen through a window
/// with a sticky header and footer, duplicated frames and irregular steps.
/// The stitched result must reproduce the page pixel for pixel.
@Suite struct StitcherTests {
    static let width = 600, pageHeight = 3000, header = 60, footer = 50, view = 500

    /// Deterministic generator (SplitMix64): a failure is reproducible.
    struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    static func context(height: Int) -> CGContext {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    /// Reference page: "text" lines of varying heights, grays and lengths.
    static func makePage(seed: UInt64) -> CGImage {
        var rng = SeededGenerator(state: seed)
        let ctx = context(height: pageHeight)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: pageHeight))
        var y = 0
        while y < pageHeight {
            let h = Int.random(in: 14...30, using: &rng)
            ctx.setFillColor(CGColor(gray: CGFloat(Int.random(in: 20...200, using: &rng)) / 255, alpha: 1))
            let w = Int.random(in: 100...560, using: &rng)
            ctx.fill(CGRect(x: 20, y: pageHeight - y - h, width: w, height: h - 6))
            y += h + Int.random(in: 0...20, using: &rng)
        }
        return ctx.makeImage()!
    }

    /// Visible frame: fixed header + content window shifted by `offset` + fixed footer.
    static func frame(of page: CGImage, offset: Int) -> CGImage {
        let ctx = context(height: view)
        let contentHeight = view - header - footer
        let content = page.cropping(to: CGRect(x: 0, y: offset, width: width, height: contentHeight))!
        ctx.draw(content, in: CGRect(x: 0, y: footer, width: width, height: contentHeight))
        ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.3, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: view - header, width: width, height: header))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 30, y: view - header + 20, width: 200, height: 20))
        ctx.setFillColor(CGColor(srgbRed: 0.8, green: 0.3, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: footer))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 400, y: 15, width: 150, height: 20))
        return ctx.makeImage()!
    }

    /// RGBA bytes, row 0 = top of the image.
    static func pixels(_ image: CGImage) -> [UInt8] {
        let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let count = image.width * image.height * 4
        return Array(UnsafeBufferPointer(start: ctx.data!.bindMemory(to: UInt8.self, capacity: count), count: count))
    }

    static let offsets = [0, 0, 70, 160, 160, 300, 420, 600, 760, 900, 1100, 1250, 1400, 1520]

    @Test(arguments: [1, 2, 3, 42, 2026] as [UInt64])
    func stitchesStickyHeaderAndFooterPixelExact(seed: UInt64) async throws {
        let page = Self.makePage(seed: seed)
        let stitcher = Stitcher()
        for offset in Self.offsets { _ = await stitcher.append(Self.frame(of: page, offset: offset)) }
        let result = try #require(await stitcher.makeImage())

        #expect(await stitcher.hadGap == false)
        #expect(await stitcher.lostTrack == false)
        let contentRows = Self.offsets.last! + Self.view - Self.header - Self.footer
        let expectedHeight = Self.header + contentRows + Self.footer
        try #require(result.height == expectedHeight)
        #expect(result.width == Self.width)

        let r = Self.pixels(result), p = Self.pixels(page)
        // Content: page row `row` = result row `header + row`.
        var mismatches = 0
        var firstBadRow: Int?
        for row in 0..<contentRows {
            for x in stride(from: 0, to: Self.width, by: 7) {
                let a = ((Self.header + row) * Self.width + x) * 4, b = (row * Self.width + x) * 4
                if r[a] != p[b] || r[a + 1] != p[b + 1] || r[a + 2] != p[b + 2] {
                    mismatches += 1
                    if firstBadRow == nil { firstBadRow = row }
                }
            }
        }
        #expect(mismatches == 0, "first mismatching content row: \(firstBadRow ?? -1)")

        // Header and footer present only once, at the top and bottom.
        let last = Self.pixels(Self.frame(of: page, offset: Self.offsets.last!))
        let resultTop = Array(r[0..<(Self.header * Self.width * 4)])
        let frameTop = Array(last[0..<(Self.header * Self.width * 4)])
        #expect(resultTop == frameTop)
        let resultBottom = Array(r[((expectedHeight - Self.footer) * Self.width * 4)...])
        let frameBottom = Array(last[((Self.view - Self.footer) * Self.width * 4)...])
        #expect(resultBottom == frameBottom)
    }

    @Test func identicalFramesDoNotGrow() async throws {
        let page = Self.makePage(seed: 7)
        let stitcher = Stitcher()
        for _ in 0..<4 { _ = await stitcher.append(Self.frame(of: page, offset: 200)) }
        let result = try #require(await stitcher.makeImage())
        #expect(result.height == Self.view)
    }

    @Test func ignoresTooSmallFrames() async {
        let stitcher = Stitcher()
        let tiny = CGContext(data: nil, width: 100, height: Stitcher.minimumRows - 1, bitsPerComponent: 8, bytesPerRow: 0,
                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        let state = await stitcher.append(tiny)
        #expect(state.height == 0)
        #expect(await stitcher.makeImage() == nil)
    }
}
