import CoreGraphics
import CoreVideo
import Vision

/// “Remove background”: Vision finds the main subject (a person, a product, a logo), on device,
/// and everything else becomes transparent. The image keeps its size, so annotations stay in place.
nonisolated enum SubjectIsolation {
    /// The image with only its subject left, or nil if no subject was found.
    static func isolate(_ image: CGImage) -> CGImage? {
        guard let opacity = subjectMask(for: image), RetouchMask.coverage(opacity) > 0.001 else { return nil }
        let width = image.width, height = image.height
        guard let context = Inpainter.rgbaContext(width: width, height: height, colorSpace: image.colorSpace),
              let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = data.bindMemory(to: UInt8.self, capacity: context.bytesPerRow * height)
        RetouchMask.applyOpacity(opacity, to: pixels, width: width, height: height, bytesPerRow: context.bytesPerRow)
        return context.makeImage()
    }

    /// Soft subject mask (0…1 per pixel, rows top to bottom) at the image's pixel size.
    private static func subjectMask(for image: CGImage) -> [Float]? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do { try handler.perform([request]) } catch { return nil }
        guard let observation = request.results?.first, !observation.allInstances.isEmpty,
              let buffer = try? observation.generateScaledMaskForImage(forInstances: observation.allInstances, from: handler)
        else { return nil }

        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let maskWidth = CVPixelBufferGetWidth(buffer), maskHeight = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let format = CVPixelBufferGetPixelFormatType(buffer)
        guard maskWidth > 0, maskHeight > 0 else { return nil }

        func value(_ x: Int, _ y: Int) -> Float {
            let row = base + y * bytesPerRow
            switch format {
            case kCVPixelFormatType_OneComponent32Float: return row.assumingMemoryBound(to: Float.self)[x]
            case kCVPixelFormatType_OneComponent16Half: return halfToFloat(row.assumingMemoryBound(to: UInt16.self)[x])
            default: return Float(row.assumingMemoryBound(to: UInt8.self)[x]) / 255
            }
        }
        // The scaled mask normally matches the image; otherwise sample it (nearest).
        let width = image.width, height = image.height
        var opacity = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            let my = maskHeight == height ? y : min(maskHeight - 1, y * maskHeight / height)
            for x in 0..<width {
                let mx = maskWidth == width ? x : min(maskWidth - 1, x * maskWidth / width)
                opacity[y * width + x] = value(mx, my)
            }
        }
        return opacity
    }
}

/// IEEE 754 half → Float. `Float16` is unavailable on Intel Macs, and releases are universal.
nonisolated private func halfToFloat(_ half: UInt16) -> Float {
    let sign = UInt32(half & 0x8000) << 16
    var exponent = Int32((half >> 10) & 0x1F)
    var mantissa = UInt32(half & 0x3FF)
    if exponent == 31 { return Float(bitPattern: sign | 0x7F80_0000 | (mantissa << 13)) }  // inf / NaN
    if exponent == 0 {
        if mantissa == 0 { return Float(bitPattern: sign) }  // ±0
        // Subnormal: normalise the mantissa.
        exponent = 1
        while mantissa & 0x400 == 0 { mantissa <<= 1; exponent -= 1 }
        mantissa &= 0x3FF
    }
    return Float(bitPattern: sign | (UInt32(exponent + 112) << 23) | (mantissa << 13))
}
