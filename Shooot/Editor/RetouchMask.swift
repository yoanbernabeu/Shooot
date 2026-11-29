import CoreGraphics

/// A rectangle of whole pixels (origin at top left).
nonisolated struct PixelRect: Equatable, Sendable {
    var x: Int
    var y: Int
    var width: Int
    var height: Int

    var maxX: Int { x + width }
    var maxY: Int { y + height }

    /// Grown by `margin` on every side, clamped to a `width`×`height` image.
    func expanded(by margin: Int, within imageWidth: Int, _ imageHeight: Int) -> PixelRect {
        let minX = max(0, x - margin), minY = max(0, y - margin)
        let maxX = min(imageWidth, self.maxX + margin), maxY = min(imageHeight, self.maxY + margin)
        return PixelRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

/// Pixel masks for the retouching tools (eraser, background removal).
/// A mask is one byte per pixel, rows top to bottom, non-zero = selected.
nonisolated enum RetouchMask {
    /// Rasterizes a brush stroke (points in image points, top-left origin) at the image's pixel size.
    /// Partially covered pixels count as selected, then the mask grows by one pixel so the
    /// anti-aliased fringe of what was brushed goes too.
    static func stroke(_ points: [CGPoint], diameter: CGFloat, scale: CGFloat, width: Int, height: Int) -> [UInt8] {
        guard width > 0, height > 0, let first = points.first, diameter > 0 else {
            return [UInt8](repeating: 0, count: max(0, width * height))
        }
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return [UInt8](repeating: 0, count: width * height) }
        // Points, origin at top left (memory row 0 is the top row).
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        context.setFillColor(gray: 1, alpha: 1)
        context.setStrokeColor(gray: 1, alpha: 1)
        context.setLineWidth(diameter)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        if points.count == 1 {
            context.fillEllipse(in: CGRect(x: first.x - diameter / 2, y: first.y - diameter / 2, width: diameter, height: diameter))
        } else {
            context.move(to: first)
            for point in points.dropFirst() { context.addLine(to: point) }
            context.strokePath()
        }
        guard let data = context.data else { return [UInt8](repeating: 0, count: width * height) }
        let bytes = data.bindMemory(to: UInt8.self, capacity: width * height)
        var mask = [UInt8](repeating: 0, count: width * height)
        for i in 0..<(width * height) where bytes[i] >= 32 { mask[i] = 255 }
        return dilate(mask, width: width, height: height, radius: 1)
    }

    /// Grows the selection by `radius` pixels (square neighbourhood, separable).
    static func dilate(_ mask: [UInt8], width: Int, height: Int, radius: Int) -> [UInt8] {
        guard radius > 0, mask.count == width * height else { return mask }
        var horizontal = [UInt8](repeating: 0, count: mask.count)
        for y in 0..<height {
            let row = y * width
            for x in 0..<width where mask[row + x] != 0 {
                for nx in max(0, x - radius)...min(width - 1, x + radius) { horizontal[row + nx] = 255 }
            }
        }
        var result = [UInt8](repeating: 0, count: mask.count)
        for y in 0..<height {
            for x in 0..<width where horizontal[y * width + x] != 0 {
                for ny in max(0, y - radius)...min(height - 1, y + radius) { result[ny * width + x] = 255 }
            }
        }
        return result
    }

    /// Deselects every pixel outside `rect` (the crop, in pixels).
    static func clip(_ mask: inout [UInt8], width: Int, height: Int, to rect: PixelRect) {
        guard mask.count == width * height else { return }
        let minX = max(0, rect.x), minY = max(0, rect.y)
        let maxX = min(width, rect.maxX), maxY = min(height, rect.maxY)
        for y in 0..<height {
            let row = y * width
            guard y >= minY, y < maxY, minX < maxX else {
                for x in 0..<width { mask[row + x] = 0 }
                continue
            }
            for x in 0..<minX { mask[row + x] = 0 }
            for x in maxX..<width { mask[row + x] = 0 }
        }
    }

    /// Smallest rectangle containing every selected pixel, or nil if the mask is empty.
    static func bounds(of mask: [UInt8], width: Int, height: Int) -> PixelRect? {
        guard mask.count == width * height else { return nil }
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            let row = y * width
            for x in 0..<width where mask[row + x] != 0 {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= 0 else { return nil }
        return PixelRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    /// Multiplies premultiplied RGBA pixels by a per-pixel opacity (0…1): what is outside the subject becomes transparent.
    static func applyOpacity(_ opacity: [Float], to pixels: UnsafeMutablePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int) {
        guard opacity.count == width * height else { return }
        for y in 0..<height {
            let row = pixels + y * bytesPerRow
            for x in 0..<width {
                let a = min(1, max(0, opacity[y * width + x]))
                guard a < 1 else { continue }
                let p = row + x * 4
                for c in 0..<4 { p[c] = UInt8((Float(p[c]) * a).rounded()) }
            }
        }
    }

    /// Share of the image covered by a soft mask (0…1).
    static func coverage(_ opacity: [Float]) -> Float {
        guard !opacity.isEmpty else { return 0 }
        return opacity.reduce(0) { $0 + min(1, max(0, $1)) } / Float(opacity.count)
    }
}
