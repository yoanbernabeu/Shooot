import CoreGraphics

/// Fills the erased area of an image with its surroundings, on device.
///
/// Screenshots are mostly flat colours, gradients and text on solid backgrounds, so the fill is a
/// membrane (harmonic) interpolation: every erased pixel becomes the average of its neighbours, with
/// the pixels around the hole held fixed. That reproduces a flat colour or a linear gradient exactly,
/// with no seam. It is solved coarse to fine on an image pyramid (each level starts from the
/// upsampled level below, then a few relaxation sweeps), which makes it fast even for large holes.
///
/// Only the erased pixels and a thin band around them are stored and solved, at every level:
/// cost and memory follow the brushed area, not its bounding box (a diagonal stroke across a
/// 5K capture stays cheap).
///
/// A patch-based fill (copying texture from around the hole) was left out on purpose: on UI captures
/// it pastes fragments of neighbouring glyphs and icons into the erased area.
nonisolated enum Inpainter {
    struct Result: Sendable {
        let image: CGImage
        /// The changed pixels, before and after: enough to undo and redo without keeping full images.
        let patch: PixelPatch
    }

    /// Fills the masked pixels of `image`. Returns the image unchanged if the mask is empty,
    /// nil if the image could not be read.
    static func inpaint(_ image: CGImage, mask: [UInt8]) -> CGImage? {
        guard mask.count == image.width * image.height else { return nil }
        guard mask.contains(where: { $0 != 0 }) else { return image }
        return inpaintWithPatch(image, mask: mask)?.image
    }

    /// Fills the masked pixels and reports exactly what changed. Nil if there is nothing to fill
    /// (empty mask, everything masked) or the image could not be read.
    static func inpaintWithPatch(_ image: CGImage, mask: [UInt8]) -> Result? {
        let width = image.width, height = image.height
        guard mask.count == width * height,
              let context = rgbaContext(width: width, height: height, colorSpace: image.colorSpace),
              let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytesPerRow = context.bytesPerRow
        let bytes = data.bindMemory(to: UInt8.self, capacity: bytesPerRow * height)

        let sampler = ImageSampler(width: width, height: height, channels: 4) { x, y, c in
            Float(bytes[y * bytesPerRow + x * 4 + c])
        }
        guard let filled = solve(sampler, mask: mask) else { return nil }

        var indices: [UInt32] = [], before: [UInt32] = [], after: [UInt32] = []
        indices.reserveCapacity(filled.count); before.reserveCapacity(filled.count); after.reserveCapacity(filled.count)
        for (index, values) in filled {
            let x = index % width, y = index / width
            let p = bytes + y * bytesPerRow + x * 4
            let old = UnsafeRawPointer(p).loadUnaligned(as: UInt32.self)
            // Premultiplied: a colour component never exceeds alpha.
            let alpha = min(255, max(0, values.3.rounded()))
            p[0] = UInt8(min(alpha, max(0, values.0.rounded())))
            p[1] = UInt8(min(alpha, max(0, values.1.rounded())))
            p[2] = UInt8(min(alpha, max(0, values.2.rounded())))
            p[3] = UInt8(alpha)
            indices.append(UInt32(index))
            before.append(old)
            after.append(UnsafeRawPointer(p).loadUnaligned(as: UInt32.self))
        }
        guard let result = context.makeImage() else { return nil }
        return Result(image: result, patch: PixelPatch(width: width, height: height, indices: indices, before: before, after: after))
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
        guard width > 0, height > 0, channels == 4 || channels == 1, pixels.count == width * height * channels,
              mask.count == width * height else { return false }
        let solved: [(Int, (Float, Float, Float, Float))]? = pixels.withUnsafeBufferPointer { buffer in
            let sampler = ImageSampler(width: width, height: height, channels: channels) { x, y, c in
                buffer[(y * width + x) * channels + c]
            }
            return solve(sampler, mask: mask)
        }
        guard let solved else { return false }
        for (index, values) in solved {
            let o = index * channels
            pixels[o] = values.0
            if channels == 4 { pixels[o + 1] = values.1; pixels[o + 2] = values.2; pixels[o + 3] = values.3 }
        }
        return true
    }

    /// Reads a channel of the full-resolution image.
    struct ImageSampler {
        let width: Int
        let height: Int
        let channels: Int
        let value: (Int, Int, Int) -> Float
    }

    /// Solves the membrane fill over the masked pixels; returns each one's index and values.
    static func solve(_ image: ImageSampler, mask: [UInt8]) -> [(Int, (Float, Float, Float, Float))]? {
        let width = image.width, height = image.height
        // Level 0: the masked pixels (non-zero = unknown).
        let unknownCount = mask.reduce(0) { $0 + ($1 != 0 ? 1 : 0) }
        guard unknownCount > 0, unknownCount < width * height else { return nil }

        var levels: [SparseLevel] = []
        var unknownMap = mask
        var levelWidth = width, levelHeight = height, factor = 1
        while true {
            let level = SparseLevel(width: levelWidth, height: levelHeight, factor: factor, unknownMap: unknownMap,
                                    previous: levels.last, image: image, mask: mask)
            levels.append(level)
            // Next level: a coarse pixel is unknown only if all its children are.
            let coarseWidth = (levelWidth + 1) / 2, coarseHeight = (levelHeight + 1) / 2
            var coarse = [UInt8](repeating: 0, count: coarseWidth * coarseHeight)
            var any = false
            for slot in level.unknownSlots {
                let x = Int(level.xs[slot]) / 2, y = Int(level.ys[slot]) / 2
                guard coarse[y * coarseWidth + x] == 0 else { continue }
                var all = true
                for dy in 0..<2 where y * 2 + dy < levelHeight {
                    for dx in 0..<2 where x * 2 + dx < levelWidth && unknownMap[(y * 2 + dy) * levelWidth + x * 2 + dx] == 0 {
                        all = false
                    }
                }
                if all { coarse[y * coarseWidth + x] = 1; any = true }
            }
            guard any, levelWidth > 1 || levelHeight > 1 else { break }
            unknownMap = coarse
            levelWidth = coarseWidth; levelHeight = coarseHeight; factor *= 2
        }

        // Coarse to fine.
        let top = levels.count - 1
        if top > 0 {
            for index in stride(from: top, through: 0, by: -1) {
                if index < top { levels[index].initializeUnknown(from: levels[index + 1]) }
                levels[index].relax(maxSweeps: index == 0 ? 300 : 80)
            }
        } else {
            levels[0].relax(maxSweeps: 300)
        }
        let finest = levels[0]
        return finest.unknownSlots.map { slot in
            let o = slot * 4
            return (Int(finest.ys[slot]) * width + Int(finest.xs[slot]),
                    (finest.values[o], finest.values[o + 1], finest.values[o + 2], finest.values[o + 3]))
        }
    }

    /// One pyramid level, stored only over its unknown pixels and the band of known pixels
    /// around them. Rows are sorted, so a pixel's slot is found by binary search in its row.
    struct SparseLevel {
        let width: Int
        let height: Int
        let channels: Int
        var xs: [Int32] = []
        var ys: [Int32] = []
        var known: [Bool] = []
        /// Four values per slot (unused channels stay 0).
        var values: [Float] = []
        var unknownSlots: [Int] = []
        /// Left, right, up, down neighbour slots of each unknown slot (-1 outside the image).
        var neighbours: [Int32] = []
        /// First slot of each row, relative to `firstRow` (one extra entry at the end).
        private var rowStart: [Int] = []
        private var firstRow = 0

        init(width: Int, height: Int, factor: Int, unknownMap: [UInt8], previous: SparseLevel?, image: ImageSampler, mask: [UInt8]) {
            self.width = width
            self.height = height
            self.channels = image.channels

            // Active set: unknown pixels, their 4-neighbours and, for the bilinear start, the
            // 3×3 around them (the finer level samples it).
            var active = [UInt8](repeating: 0, count: width * height)
            var minY = height, maxY = -1
            func mark(_ x: Int, _ y: Int) {
                guard x >= 0, y >= 0, x < width, y < height else { return }
                active[y * width + x] = 1
                minY = min(minY, y); maxY = max(maxY, y)
            }
            if let previous {
                // Parents of the finer level's unknown pixels, grown by one.
                for slot in previous.unknownSlots {
                    let px = Int(previous.xs[slot]) / 2, py = Int(previous.ys[slot]) / 2
                    for dy in -1...1 { for dx in -1...1 { mark(px + dx, py + dy) } }
                }
            } else {
                for y in 0..<height {
                    for x in 0..<width where unknownMap[y * width + x] != 0 {
                        mark(x, y); mark(x - 1, y); mark(x + 1, y); mark(x, y - 1); mark(x, y + 1)
                    }
                }
            }
            // Unknown pixels of this level are always inside the active set.
            guard maxY >= 0 else { return }
            firstRow = minY
            rowStart = [Int](repeating: 0, count: maxY - minY + 2)
            for y in minY...maxY {
                rowStart[y - minY] = xs.count
                for x in 0..<width where active[y * width + x] != 0 {
                    let isUnknown = unknownMap[y * width + x] != 0
                    xs.append(Int32(x)); ys.append(Int32(y)); known.append(!isUnknown)
                    if isUnknown { unknownSlots.append(xs.count - 1) }
                }
            }
            rowStart[maxY - minY + 1] = xs.count

            // Known values: average of the known full-resolution pixels the pixel covers.
            values = [Float](repeating: 0, count: xs.count * 4)
            for slot in 0..<xs.count where known[slot] {
                let x0 = Int(xs[slot]) * factor, y0 = Int(ys[slot]) * factor
                var sum: (Float, Float, Float, Float) = (0, 0, 0, 0)
                var n: Float = 0
                for y in y0..<min(y0 + factor, image.height) {
                    for x in x0..<min(x0 + factor, image.width) where mask[y * image.width + x] == 0 {
                        sum.0 += image.value(x, y, 0)
                        if channels == 4 {
                            sum.1 += image.value(x, y, 1); sum.2 += image.value(x, y, 2); sum.3 += image.value(x, y, 3)
                        }
                        n += 1
                    }
                }
                guard n > 0 else { continue }
                let o = slot * 4
                values[o] = sum.0 / n; values[o + 1] = sum.1 / n; values[o + 2] = sum.2 / n; values[o + 3] = sum.3 / n
            }

            neighbours = [Int32](repeating: -1, count: unknownSlots.count * 4)
            for (k, slot) in unknownSlots.enumerated() {
                let x = Int(xs[slot]), y = Int(ys[slot])
                neighbours[k * 4] = Int32(self.slot(x - 1, y) ?? -1)
                neighbours[k * 4 + 1] = Int32(self.slot(x + 1, y) ?? -1)
                neighbours[k * 4 + 2] = Int32(self.slot(x, y - 1) ?? -1)
                neighbours[k * 4 + 3] = Int32(self.slot(x, y + 1) ?? -1)
            }
        }

        /// Slot of pixel (x, y), or nil if it is outside the image or not stored.
        func slot(_ x: Int, _ y: Int) -> Int? {
            guard x >= 0, y >= 0, x < width, y < height, y >= firstRow, y - firstRow + 1 < rowStart.count else { return nil }
            var low = rowStart[y - firstRow], high = rowStart[y - firstRow + 1] - 1
            while low <= high {
                let mid = (low + high) / 2
                let value = Int(xs[mid])
                if value == x { return mid }
                if value < x { low = mid + 1 } else { high = mid - 1 }
            }
            return nil
        }

        /// Unknown pixels take the bilinear sample of the solved coarser level.
        mutating func initializeUnknown(from coarse: SparseLevel) {
            let cw = coarse.width, ch = coarse.height
            for slot in unknownSlots {
                let x = Int(xs[slot]), y = Int(ys[slot])
                let sx = min(max((Float(x) + 0.5) / 2 - 0.5, 0), Float(cw - 1))
                let sy = min(max((Float(y) + 0.5) / 2 - 0.5, 0), Float(ch - 1))
                let x0 = Int(sx), y0 = Int(sy)
                let x1 = min(x0 + 1, cw - 1), y1 = min(y0 + 1, ch - 1)
                let tx = sx - Float(x0), ty = sy - Float(y0)
                guard let a = coarse.slot(x0, y0), let b = coarse.slot(x1, y0),
                      let d = coarse.slot(x0, y1), let e = coarse.slot(x1, y1) else { continue }
                for c in 0..<4 {
                    let top = coarse.values[a * 4 + c] + (coarse.values[b * 4 + c] - coarse.values[a * 4 + c]) * tx
                    let bottom = coarse.values[d * 4 + c] + (coarse.values[e * 4 + c] - coarse.values[d * 4 + c]) * tx
                    values[slot * 4 + c] = top + (bottom - top) * ty
                }
            }
        }

        /// Gauss-Seidel sweeps with over-relaxation on the unknown pixels (Laplace equation,
        /// mirrored at the image edges), until the largest change is negligible.
        mutating func relax(maxSweeps: Int) {
            guard !unknownSlots.isEmpty else { return }
            let omega: Float = 1.7
            let used = channels
            let slots = unknownSlots
            let links = neighbours
            values.withUnsafeMutableBufferPointer { v in
                for _ in 0..<maxSweeps {
                    var largest: Float = 0
                    for (k, slot) in slots.enumerated() {
                        var n: Float = 0
                        var sum: (Float, Float, Float, Float) = (0, 0, 0, 0)
                        for j in 0..<4 {
                            let neighbour = Int(links[k * 4 + j])
                            guard neighbour >= 0 else { continue }
                            let o = neighbour * 4
                            sum.0 += v[o]; sum.1 += v[o + 1]; sum.2 += v[o + 2]; sum.3 += v[o + 3]
                            n += 1
                        }
                        guard n > 0 else { continue }
                        let o = slot * 4
                        let d0 = omega * (sum.0 / n - v[o])
                        v[o] += d0
                        largest = max(largest, abs(d0))
                        if used == 4 {
                            let d1 = omega * (sum.1 / n - v[o + 1])
                            let d2 = omega * (sum.2 / n - v[o + 2])
                            let d3 = omega * (sum.3 / n - v[o + 3])
                            v[o + 1] += d1; v[o + 2] += d2; v[o + 3] += d3
                            largest = max(largest, abs(d1), abs(d2), abs(d3))
                        }
                    }
                    if largest < 0.01 { break }
                }
            }
        }
    }
}

/// Pixels changed by a retouch, before and after (32-bit premultiplied RGBA values):
/// undo and redo patch them back instead of keeping full images.
nonisolated struct PixelPatch: Sendable {
    let width: Int
    let height: Int
    let indices: [UInt32]
    let before: [UInt32]
    let after: [UInt32]

    var byteCount: Int { indices.count * 12 }

    /// `image` with the patched pixels set to their old (`undo`) or new values.
    func apply(to image: CGImage, undo: Bool) -> CGImage? {
        guard image.width == width, image.height == height,
              let context = Inpainter.rgbaContext(width: width, height: height, colorSpace: image.colorSpace),
              let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytesPerRow = context.bytesPerRow
        let values = undo ? before : after
        for (k, index) in indices.enumerated() {
            let i = Int(index)
            (data + (i / width) * bytesPerRow + (i % width) * 4).storeBytes(of: values[k], as: UInt32.self)
        }
        return context.makeImage()
    }
}
