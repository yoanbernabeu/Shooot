import CoreGraphics
import Testing

@Suite struct ColorFormattingTests {
    private let signal = SRGBColor(red: 1, green: 210.0 / 255, blue: 64.0 / 255)

    @Test func signalYellowInEveryFormat() {
        #expect(signal.formatted(.hex) == "#FFD240")
        #expect(signal.formatted(.rgb) == "rgb(255, 210, 64)")
        #expect(signal.formatted(.hsl) == "hsl(46, 100%, 63%)")
    }

    @Test func hexIsUppercaseAndZeroPadded() {
        let color = SRGBColor(red: 171.0 / 255, green: 205.0 / 255, blue: 10.0 / 255)
        #expect(color.formatted(.hex) == "#ABCD0A")
    }

    @Test func blackWhiteAndGrey() {
        #expect(SRGBColor(red: 0, green: 0, blue: 0).formatted(.hex) == "#000000")
        #expect(SRGBColor(red: 1, green: 1, blue: 1).formatted(.rgb) == "rgb(255, 255, 255)")
        #expect(SRGBColor(red: 1, green: 1, blue: 1).formatted(.hsl) == "hsl(0, 0%, 100%)")
        let grey = SRGBColor(red: 128.0 / 255, green: 128.0 / 255, blue: 128.0 / 255)
        #expect(grey.formatted(.hsl) == "hsl(0, 0%, 50%)")
    }

    @Test func primaryHues() {
        #expect(SRGBColor(red: 1, green: 0, blue: 0).formatted(.hsl) == "hsl(0, 100%, 50%)")
        #expect(SRGBColor(red: 0, green: 1, blue: 0).formatted(.hsl) == "hsl(120, 100%, 50%)")
        #expect(SRGBColor(red: 0, green: 0, blue: 1).formatted(.hsl) == "hsl(240, 100%, 50%)")
        #expect(SRGBColor(red: 1, green: 0, blue: 1).formatted(.hsl) == "hsl(300, 100%, 50%)")
    }

    @Test func hueJustBelow360WrapsToZero() {
        // Hue 359.76° rounds to 360°, written as 0°.
        let color = SRGBColor(red: 1, green: 0, blue: 1.0 / 255)
        #expect(color.formatted(.hsl) == "hsl(0, 100%, 50%)")
    }

    @Test func roundsToNearestByte() {
        // 127.5 rounds up, 127.49 rounds down.
        #expect(SRGBColor(red: 127.5 / 255, green: 127.49 / 255, blue: 0.1).formatted(.rgb) == "rgb(128, 127, 26)")
    }

    @Test func clampsOutOfRangeComponents() {
        let color = SRGBColor(red: 1.2, green: -0.1, blue: .nan, alpha: 3)
        #expect(color.formatted(.hex) == "#FF0000")
        #expect(color.isOpaque)
    }

    @Test func translucentColorsCarryAlpha() {
        let color = SRGBColor(red: 1, green: 210.0 / 255, blue: 64.0 / 255, alpha: 0.5)
        #expect(color.formatted(.hex) == "#FFD24080")
        #expect(color.formatted(.rgb) == "rgba(255, 210, 64, 0.5)")
        #expect(color.formatted(.hsl) == "hsla(46, 100%, 63%, 0.5)")
        #expect(SRGBColor(red: 0, green: 0, blue: 0, alpha: 1.0 / 3).formatted(.rgb) == "rgba(0, 0, 0, 0.33)")
    }

    @Test func nearlyOpaqueIsWrittenAsOpaque() {
        // 0.999 × 255 rounds to 255: no alpha suffix.
        let color = SRGBColor(red: 0, green: 0, blue: 0, alpha: 0.999)
        #expect(color.formatted(.hex) == "#000000")
        #expect(color.formatted(.rgb) == "rgb(0, 0, 0)")
    }

    @Test func formatsCycleBothWays() {
        #expect(ColorFormat.hex.next == .rgb)
        #expect(ColorFormat.hsl.next == .hex)
        #expect(ColorFormat.hex.previous == .hsl)
        for format in ColorFormat.allCases { #expect(format.next.previous == format) }
    }
}

@Suite struct ColorSamplerTests {
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let displayP3 = CGColorSpace(name: CGColorSpace.displayP3)!

    /// 8-bit image whose pixels are given in `space`, row by row from the top.
    private func image(_ pixels: [[(Int, Int, Int)]], space: CGColorSpace) -> CGImage {
        let height = pixels.count, width = pixels[0].count
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for (row, line) in pixels.enumerated() {
            for (column, (r, g, b)) in line.enumerated() {
                let components = [CGFloat(r) / 255, CGFloat(g) / 255, CGFloat(b) / 255, 1]
                context.setFillColor(CGColor(colorSpace: space, components: components)!)
                // The context's origin is at the bottom.
                context.fill(CGRect(x: column, y: height - 1 - row, width: 1, height: 1))
            }
        }
        return context.makeImage()!
    }

    /// Reference Display P3 → sRGB conversion (both D65, same transfer curve), from CSS Color 4.
    private func p3ToSRGB(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        func encode(_ c: Double) -> Double { c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055 }
        let (lr, lg, lb) = (linear(r), linear(g), linear(b))
        return (
            encode(1.2249401 * lr - 0.2249404 * lg),
            encode(-0.0420569 * lr + 1.0420571 * lg),
            encode(-0.0196376 * lr - 0.0786361 * lg + 1.0982735 * lb)
        )
    }

    @Test func sRGBPixelIsReadExactly() throws {
        let source = image([[(255, 210, 64)]], space: Self.sRGB)
        let color = try #require(ColorSampler.sample(source, x: 0, y: 0))
        #expect(color.formatted(.hex) == "#FFD240")
    }

    @Test func coordinatesStartAtTopLeft() throws {
        let source = image([
            [(255, 0, 0), (0, 255, 0)],
            [(0, 0, 255), (255, 255, 255)],
        ], space: Self.sRGB)
        #expect(try #require(ColorSampler.sample(source, x: 0, y: 0)).formatted(.hex) == "#FF0000")
        #expect(try #require(ColorSampler.sample(source, x: 1, y: 0)).formatted(.hex) == "#00FF00")
        #expect(try #require(ColorSampler.sample(source, x: 0, y: 1)).formatted(.hex) == "#0000FF")
        #expect(try #require(ColorSampler.sample(source, x: 1, y: 1)).formatted(.hex) == "#FFFFFF")
    }

    @Test func outOfBoundsReturnsNil() {
        let source = image([[(0, 0, 0)]], space: Self.sRGB)
        #expect(ColorSampler.sample(source, x: 1, y: 0) == nil)
        #expect(ColorSampler.sample(source, x: 0, y: -1) == nil)
    }

    @Test(arguments: [(200, 100, 50), (40, 160, 220), (128, 128, 128), (250, 215, 80)])
    func displayP3PixelIsConvertedToSRGB(_ p3: (Int, Int, Int)) throws {
        let source = image([[p3]], space: Self.displayP3)
        let color = try #require(ColorSampler.sample(source, x: 0, y: 0))
        let expected = p3ToSRGB(Double(p3.0) / 255, Double(p3.1) / 255, Double(p3.2) / 255)
        #expect(abs(color.red - min(max(expected.0, 0), 1)) < 0.003)
        #expect(abs(color.green - min(max(expected.1, 0), 1)) < 0.003)
        #expect(abs(color.blue - min(max(expected.2, 0), 1)) < 0.003)
    }

    @Test func displayP3PixelDiffersFromItsRawBytes() throws {
        // A raw-byte copy would give #C86432; the sRGB equivalent is redder.
        let source = image([[(200, 100, 50)]], space: Self.displayP3)
        let color = try #require(ColorSampler.sample(source, x: 0, y: 0))
        #expect(color.formatted(.hex) != "#C86432")
        #expect(color.bytes.red > 200)
    }

    @Test func outOfGamutP3RedIsClippedToPureRed() throws {
        let source = image([[(255, 0, 0)]], space: Self.displayP3)
        let color = try #require(ColorSampler.sample(source, x: 0, y: 0))
        #expect(color.formatted(.hex) == "#FF0000")
    }
}
