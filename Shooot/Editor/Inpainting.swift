import CoreGraphics

/// Fills the erased area of an image with its surroundings, on device.
///
/// Screenshots are mostly flat colours, gradients and text on solid backgrounds, so the fill is a
/// membrane (harmonic) interpolation: every erased pixel becomes the average of its neighbours, with
/// the pixels around the hole held fixed. That reproduces a flat colour or a linear gradient exactly,
/// with no seam. It is solved coarse to fine on an image pyramid (each level starts from the
/// upsampled level below, then a few relaxation sweeps), which makes it fast even for large holes.
///
/// A patch-based fill (copying texture from around the hole) was left out on purpose: on UI captures
/// it pastes fragments of neighbouring glyphs and icons into the erased area.
nonisolated enum Inpainter {
    /// Fills the masked pixels of `image`. Returns the image unchanged if the mask is empty,
    /// nil if the image could not be read.
    static func inpaint(_ image: CGImage, mask: [UInt8]) -> CGImage? {
        let width = image.width, height = image.height
        guard mask.count == width * height else { return nil }
        guard let box = RetouchMask.bounds(of: mask, width: width, height: height) else { return image }
        guard let context = rgbaContext(width: width, height: height, colorSpace: image.colorSpace),
              let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytesPerRow = context.bytesPerRow
        let bytes = data.bindMemory(to: UInt8.self, capacity: bytesPerRow * height)

        // Only the area around the hole is solved: a ring of known pixels is all the fill depends on.
        let region = box.expanded(by: 8, within: width, height)
        let count = region.width * region.height
        var pixels = [Float](repeating: 0, count: count * 4)
        var regionMask = [UInt8](repeating: 0, count: count)
        for y in 0..<region.height {
            let source = bytes + (region.y + y) * bytesPerRow + region.x * 4
            for x in 0..<region.width {
                let i = y * region.width + x
                regionMask[i] = mask[(region.y + y) * width + region.x + x]
                for c in 0..<4 { pixels[i * 4 + c] = Float(source[x * 4 + c]) }
            }
        }
        guard fill(&pixels, width: region.width, height: region.height, channels: 4, mask: regionMask) else { return image }
        for y in 0..<region.height {
            let target = bytes + (region.y + y) * bytesPerRow + region.x * 4
            for x in 0..<region.width where regionMask[y * region.width + x] != 0 {
                let i = (y * region.width + x) * 4
                // Premultiplied: a colour component never exceeds alpha.
                let alpha = min(255, max(0, pixels[i + 3].rounded()))
                for c in 0..<3 { target[x * 4 + c] = UInt8(min(alpha, max(0, pixels[i + c].rounded()))) }
                target[x * 4 + 3] = UInt8(alpha)
            }
        }
        return context.makeImage()
    }

    /// RGBA 8-bit premultiplied context, in the image's colour space when possible.
    static func rgbaContext(width: Int, height: Int, colorSpace: CGColorSpace?) -> CGContext? {
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        let space = colorSpace?.model == .rgb ? colorSpace! : sRGB
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info)
            ?? CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB, bitmapInfo: info)
    }

    // MARK: - Core

    /// Fills, in place, the pixels of an interleaved image whose mask byte is non-zero.
    /// Returns false if there is nothing to fill from (empty mask, or everything masked).
    @discardableResult
    static func fill(_ pixels: inout [Float], width: Int, height: Int, channels: Int, mask: [UInt8]) -> Bool {
        let count = width * height
        guard width > 0, height > 0, channels > 0, pixels.count == count * channels, mask.count == count else { return false }
        let known = mask.map { $0 == 0 }
        guard known.contains(false), known.contains(true) else { return false }

        // 1. Pyramid: each coarser pixel is the average of the known pixels it covers.
        var levels = [Level(width: width, height: height, channels: channels, pixels: pixels, known: known)]
        while let last = levels.last, last.known.contains(false), last.width > 1 || last.height > 1 {
            levels.append(last.downsampled())
        }

        // 2. Coarse to fine: start from the level below, then relax.
        if levels.count > 1 {
            for index in stride(from: levels.count - 2, through: 0, by: -1) {
                levels[index].initializeUnknown(from: levels[index + 1])
                levels[index].relax(maxSweeps: index == 0 ? 300 : 80)
            }
        } else {
            levels[0].relax(maxSweeps: 300)
        }
        pixels = levels[0].pixels
        return true
    }

    private struct Level {
        let width: Int
        let height: Int
        let channels: Int
        var pixels: [Float]
        let known: [Bool]

        func downsampled() -> Level {
            let w = (width + 1) / 2, h = (height + 1) / 2
            var coarse = [Float](repeating: 0, count: w * h * channels)
            var coarseKnown = [Bool](repeating: false, count: w * h)
            var sum = [Float](repeating: 0, count: channels)
            for y in 0..<h {
                for x in 0..<w {
                    for c in 0..<channels { sum[c] = 0 }
                    var n: Float = 0
                    for dy in 0..<2 {
                        let fy = y * 2 + dy
                        guard fy < height else { continue }
                        for dx in 0..<2 {
                            let fx = x * 2 + dx
                            guard fx < width, known[fy * width + fx] else { continue }
                            let i = (fy * width + fx) * channels
                            for c in 0..<channels { sum[c] += pixels[i + c] }
                            n += 1
                        }
                    }
                    guard n > 0 else { continue }
                    let o = (y * w + x) * channels
                    for c in 0..<channels { coarse[o + c] = sum[c] / n }
                    coarseKnown[y * w + x] = true
                }
            }
            return Level(width: w, height: h, channels: channels, pixels: coarse, known: coarseKnown)
        }

        /// Unknown pixels take the bilinear sample of the solved coarser level.
        mutating func initializeUnknown(from coarse: Level) {
            let cw = coarse.width, ch = coarse.height
            for y in 0..<height {
                let sy = min(max((Float(y) + 0.5) / 2 - 0.5, 0), Float(ch - 1))
                let y0 = Int(sy), y1 = min(y0 + 1, ch - 1), ty = sy - Float(y0)
                for x in 0..<width where !known[y * width + x] {
                    let sx = min(max((Float(x) + 0.5) / 2 - 0.5, 0), Float(cw - 1))
                    let x0 = Int(sx), x1 = min(x0 + 1, cw - 1), tx = sx - Float(x0)
                    let o = (y * width + x) * channels
                    for c in 0..<channels {
                        let a = coarse.pixels[(y0 * cw + x0) * channels + c]
                        let b = coarse.pixels[(y0 * cw + x1) * channels + c]
                        let d = coarse.pixels[(y1 * cw + x0) * channels + c]
                        let e = coarse.pixels[(y1 * cw + x1) * channels + c]
                        let top = a + (b - a) * tx, bottom = d + (e - d) * tx
                        pixels[o + c] = top + (bottom - top) * ty
                    }
                }
            }
        }

        /// Gauss-Seidel sweeps with over-relaxation on the unknown pixels (Laplace equation,
        /// mirrored at the image edges), until the largest change is negligible.
        mutating func relax(maxSweeps: Int) {
            let unknown = (0..<(width * height)).filter { !known[$0] }
            guard !unknown.isEmpty else { return }
            let w = width, h = height, channels = self.channels
            let omega: Float = 1.7
            pixels.withUnsafeMutableBufferPointer { p in
                for _ in 0..<maxSweeps {
                    var largest: Float = 0
                    for index in unknown {
                        let x = index % w, y = index / w
                        let left = x > 0 ? index - 1 : -1
                        let right = x < w - 1 ? index + 1 : -1
                        let up = y > 0 ? index - w : -1
                        let down = y < h - 1 ? index + w : -1
                        var n: Float = 0
                        if left >= 0 { n += 1 }
                        if right >= 0 { n += 1 }
                        if up >= 0 { n += 1 }
                        if down >= 0 { n += 1 }
                        guard n > 0 else { continue }
                        let o = index * channels
                        for c in 0..<channels {
                            var sum: Float = 0
                            if left >= 0 { sum += p[left * channels + c] }
                            if right >= 0 { sum += p[right * channels + c] }
                            if up >= 0 { sum += p[up * channels + c] }
                            if down >= 0 { sum += p[down * channels + c] }
                            let delta = omega * (sum / n - p[o + c])
                            p[o + c] += delta
                            largest = max(largest, abs(delta))
                        }
                    }
                    if largest < 0.01 { break }
                }
            }
        }
    }
}
