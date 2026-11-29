import CoreGraphics
import Testing

/// The eraser must leave no trace on the backgrounds screenshots are made of:
/// flat colours, gradients, text on a solid background.
@Suite struct InpaintingTests {
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    // MARK: Helpers

    /// Opaque RGBA image whose pixel colour is given by `color(x, y)` (top-left origin, 0…255).
    private func image(width: Int, height: Int, color: (Int, Int) -> (UInt8, UInt8, UInt8)) -> CGImage {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b) = color(x, y)
                let o = (y * width + x) * 4
                bytes[o] = r; bytes[o + 1] = g; bytes[o + 2] = b
            }
        }
        let context = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: Self.space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return context.makeImage()!
    }

    private func pixels(_ image: CGImage) -> [UInt8] {
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let context = CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: Self.space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return bytes
    }

    /// Largest channel difference between `result` and the expected colour, over the masked pixels.
    private func maxError(_ result: CGImage, mask: [UInt8], expected: (Int, Int) -> (UInt8, UInt8, UInt8)) -> Int {
        let w = result.width
        let data = pixels(result)
        var worst = 0
        for (i, selected) in mask.enumerated() where selected != 0 {
            let (r, g, b) = expected(i % w, i / w)
            worst = max(worst, abs(Int(data[i * 4]) - Int(r)), abs(Int(data[i * 4 + 1]) - Int(g)), abs(Int(data[i * 4 + 2]) - Int(b)))
            worst = max(worst, abs(Int(data[i * 4 + 3]) - 255))
        }
        return worst
    }

    private func rectMask(width: Int, height: Int, _ rect: PixelRect) -> [UInt8] {
        var mask = [UInt8](repeating: 0, count: width * height)
        for y in rect.y..<rect.maxY { for x in rect.x..<rect.maxX { mask[y * width + x] = 255 } }
        return mask
    }

    // MARK: Fill quality

    @Test func flatColourIsRestoredExactly() throws {
        let (w, h) = (80, 40)
        let background: (Int, Int) -> (UInt8, UInt8, UInt8) = { _, _ in (240, 242, 245) }
        // A dark "word" painted in the middle, then erased.
        let source = image(width: w, height: h) { x, y in
            (20..<60).contains(x) && (15..<25).contains(y) ? (20, 20, 20) : background(x, y)
        }
        let mask = rectMask(width: w, height: h, PixelRect(x: 18, y: 13, width: 44, height: 14))
        let result = try #require(Inpainter.inpaint(source, mask: mask))
        #expect(maxError(result, mask: mask, expected: background) <= 1)
    }

    @Test func horizontalGradientIsContinued() throws {
        let (w, h) = (120, 40)
        let gradient: (Int, Int) -> (UInt8, UInt8, UInt8) = { x, _ in
            (UInt8(30 + x), UInt8(200 - x), 128)
        }
        let source = image(width: w, height: h) { x, y in
            (30..<90).contains(x) && (12..<28).contains(y) ? (255, 0, 0) : gradient(x, y)
        }
        let mask = rectMask(width: w, height: h, PixelRect(x: 28, y: 10, width: 64, height: 20))
        let result = try #require(Inpainter.inpaint(source, mask: mask))
        #expect(maxError(result, mask: mask, expected: gradient) <= 2)
    }

    @Test func verticalGradientIsContinued() throws {
        let (w, h) = (60, 100)
        let gradient: (Int, Int) -> (UInt8, UInt8, UInt8) = { _, y in (UInt8(50 + y), UInt8(50 + y), UInt8(250 - y)) }
        let source = image(width: w, height: h) { x, y in
            (20..<40).contains(x) && (30..<70).contains(y) ? (0, 0, 0) : gradient(x, y)
        }
        let mask = rectMask(width: w, height: h, PixelRect(x: 18, y: 28, width: 24, height: 44))
        let result = try #require(Inpainter.inpaint(source, mask: mask))
        #expect(maxError(result, mask: mask, expected: gradient) <= 2)
    }

    @Test func textLikeStripesVanish() throws {
        let (w, h) = (100, 50)
        let background: (Int, Int) -> (UInt8, UInt8, UInt8) = { _, _ in (255, 255, 255) }
        // Thin vertical strokes, like glyph stems; the mask hugs each stroke.
        var mask = [UInt8](repeating: 0, count: w * h)
        let stems = stride(from: 20, to: 80, by: 6)
        for x0 in stems {
            for y in 18..<32 { for x in (x0 - 1)..<(x0 + 3) { mask[y * w + x] = 255 } }
        }
        let source = image(width: w, height: h) { x, y in
            stems.contains { (x - $0) >= 0 && (x - $0) < 2 } && (19..<31).contains(y) ? (30, 30, 30) : background(x, y)
        }
        let result = try #require(Inpainter.inpaint(source, mask: mask))
        #expect(maxError(result, mask: mask, expected: background) <= 1)
    }

    @Test func pixelsOutsideTheMaskAreUntouched() throws {
        let (w, h) = (40, 30)
        let source = image(width: w, height: h) { x, y in (UInt8(x * 5), UInt8(y * 7), UInt8((x + y) % 256)) }
        let mask = rectMask(width: w, height: h, PixelRect(x: 10, y: 10, width: 8, height: 6))
        let result = try #require(Inpainter.inpaint(source, mask: mask))
        let before = pixels(source), after = pixels(result)
        for i in 0..<(w * h) where mask[i] == 0 {
            #expect(before[(i * 4)..<(i * 4 + 4)] == after[(i * 4)..<(i * 4 + 4)])
        }
    }

    @Test func holeTouchingTheEdgeIsFilled() throws {
        let (w, h) = (50, 30)
        let background: (Int, Int) -> (UInt8, UInt8, UInt8) = { _, _ in (40, 90, 160) }
        let source = image(width: w, height: h) { x, y in x < 12 && y < 10 ? (250, 250, 0) : background(x, y) }
        let mask = rectMask(width: w, height: h, PixelRect(x: 0, y: 0, width: 14, height: 12))
        let result = try #require(Inpainter.inpaint(source, mask: mask))
        #expect(maxError(result, mask: mask, expected: background) <= 1)
    }

    @Test func diagonalStrokeOnAGradientLeavesNoTrace() throws {
        // A long diagonal stroke: only the brushed band is solved, the result must still be exact.
        let (w, h) = (300, 200)
        let gradient: (Int, Int) -> (UInt8, UInt8, UInt8) = { x, y in (UInt8(20 + x * 2 / 3), UInt8(40 + y), 90) }
        let source = image(width: w, height: h, color: gradient)
        let mask = RetouchMask.stroke([CGPoint(x: 10, y: 10), CGPoint(x: 290, y: 190)], diameter: 14, scale: 1, width: w, height: h)
        let result = try #require(Inpainter.inpaintWithPatch(source, mask: mask))
        #expect(maxError(result.image, mask: mask, expected: gradient) <= 2)
        #expect(result.patch.indices.count == mask.filter { $0 != 0 }.count)
    }

    @Test func patchUndoesAndRedoesExactly() throws {
        let (w, h) = (60, 40)
        let source = image(width: w, height: h) { x, y in (UInt8(x * 4), UInt8(y * 6), 200) }
        let mask = rectMask(width: w, height: h, PixelRect(x: 20, y: 10, width: 15, height: 12))
        let result = try #require(Inpainter.inpaintWithPatch(source, mask: mask))
        let undone = try #require(result.patch.apply(to: result.image, undo: true))
        #expect(pixels(undone) == pixels(source))
        let redone = try #require(result.patch.apply(to: undone, undo: false))
        #expect(pixels(redone) == pixels(result.image))
        #expect(result.patch.byteCount == 15 * 12 * 12)
    }

    @Test func emptyMaskReturnsTheSameImage() throws {
        let source = image(width: 10, height: 10) { _, _ in (1, 2, 3) }
        let result = try #require(Inpainter.inpaint(source, mask: [UInt8](repeating: 0, count: 100)))
        #expect(result === source)
    }

    @Test func fillRefusesAFullyMaskedImage() {
        var values = [Float](repeating: 7, count: 16)
        #expect(!Inpainter.fill(&values, width: 4, height: 4, channels: 1, mask: [UInt8](repeating: 1, count: 16)))
        #expect(values.allSatisfy { $0 == 7 })
    }

    @Test func fillOnAPlaneIsExact() {
        // Single channel: f(x, y) = 3x + 2y + 10, a harmonic function, must come back exactly.
        let (w, h) = (64, 48)
        var values = [Float](repeating: 0, count: w * h)
        var mask = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let inside = (10..<54).contains(x) && (8..<40).contains(y)
                values[y * w + x] = inside ? 0 : Float(3 * x + 2 * y + 10)
                mask[y * w + x] = inside ? 1 : 0
            }
        }
        #expect(Inpainter.fill(&values, width: w, height: h, channels: 1, mask: mask))
        var worst: Float = 0
        for y in 0..<h { for x in 0..<w { worst = max(worst, abs(values[y * w + x] - Float(3 * x + 2 * y + 10))) } }
        #expect(worst < 0.5)
    }
}

@Suite struct RetouchMaskTests {
    @Test func strokeCoversTheBrushedPixels() {
        // 2x image: a horizontal stroke 10 pt thick from (5, 10) to (25, 10).
        let mask = RetouchMask.stroke([CGPoint(x: 5, y: 10), CGPoint(x: 25, y: 10)], diameter: 10, scale: 2, width: 80, height: 40)
        func at(_ x: Int, _ y: Int) -> Bool { mask[y * 80 + x] != 0 }
        #expect(at(30, 20))   // on the stroke (15 pt, 10 pt)
        #expect(at(10, 12))   // top edge, inside the round cap area
        #expect(!at(30, 2))   // above the stroke
        #expect(!at(70, 20))  // past its end
        let box = RetouchMask.bounds(of: mask, width: 80, height: 40)
        // Round caps: 5 pt beyond the end points, plus the 1 px growth.
        #expect(box.map { abs($0.x - 0) <= 1 && abs($0.maxX - 60) <= 2 && abs($0.y - 10) <= 2 && abs($0.maxY - 30) <= 2 } == true)
    }

    @Test func singleClickMakesADisc() {
        let mask = RetouchMask.stroke([CGPoint(x: 20, y: 20)], diameter: 10, scale: 1, width: 40, height: 40)
        #expect(mask[20 * 40 + 20] != 0)
        #expect(mask[20 * 40 + 30] == 0)
        #expect(mask[0] == 0)
    }

    @Test func emptyStrokeSelectsNothing() {
        let mask = RetouchMask.stroke([], diameter: 10, scale: 1, width: 8, height: 8)
        #expect(mask.count == 64)
        #expect(RetouchMask.bounds(of: mask, width: 8, height: 8) == nil)
    }

    @Test func dilateGrowsBySquareRadius() {
        var mask = [UInt8](repeating: 0, count: 25)
        mask[12] = 255  // center of 5×5
        let grown = RetouchMask.dilate(mask, width: 5, height: 5, radius: 1)
        #expect(grown.filter { $0 != 0 }.count == 9)
        #expect(grown[6] != 0 && grown[18] != 0 && grown[0] == 0)
    }

    @Test func clipKeepsOnlyTheCrop() {
        var mask = [UInt8](repeating: 255, count: 10 * 6)
        RetouchMask.clip(&mask, width: 10, height: 6, to: PixelRect(x: 2, y: 1, width: 5, height: 3))
        #expect(RetouchMask.bounds(of: mask, width: 10, height: 6) == PixelRect(x: 2, y: 1, width: 5, height: 3))
        #expect(mask.filter { $0 != 0 }.count == 15)
        RetouchMask.clip(&mask, width: 10, height: 6, to: PixelRect(x: 20, y: 0, width: 5, height: 5))
        #expect(mask.allSatisfy { $0 == 0 })
    }

    @Test func boundsAndExpansion() {
        var mask = [UInt8](repeating: 0, count: 100)
        mask[3 * 10 + 2] = 1
        mask[6 * 10 + 7] = 1
        let box = RetouchMask.bounds(of: mask, width: 10, height: 10)
        #expect(box == PixelRect(x: 2, y: 3, width: 6, height: 4))
        #expect(box?.expanded(by: 3, within: 10, 10) == PixelRect(x: 0, y: 0, width: 10, height: 10))
        #expect(box?.expanded(by: 1, within: 10, 10) == PixelRect(x: 1, y: 2, width: 8, height: 6))
    }

    @Test func opacityMakesBackgroundTransparent() {
        var pixels: [UInt8] = [200, 100, 50, 255, 200, 100, 50, 255]
        pixels.withUnsafeMutableBufferPointer { buffer in
            RetouchMask.applyOpacity([1, 0], to: buffer.baseAddress!, width: 2, height: 1, bytesPerRow: 8)
        }
        #expect(pixels == [200, 100, 50, 255, 0, 0, 0, 0])
        var half: [UInt8] = [200, 100, 50, 255]
        half.withUnsafeMutableBufferPointer { RetouchMask.applyOpacity([0.5], to: $0.baseAddress!, width: 1, height: 1, bytesPerRow: 4) }
        #expect(half == [100, 50, 25, 128])
    }

    @Test func coverageIsTheMeanOpacity() {
        #expect(RetouchMask.coverage([1, 0, 0.5, 0.5]) == 0.5)
        #expect(RetouchMask.coverage([]) == 0)
    }
}
