import CoreGraphics

/// Finds the meaningful content of a capture by peeling off its uniform margins, edge by edge.
///
/// Each edge is compared to its own dominant color (the median of its outermost line), with a
/// tolerance that absorbs anti-aliasing and compression noise. A line stops being margin as soon as
/// more than a handful of its pixels differ: detection never cuts into content.
/// Captures with transparent margins (a macOS window with its shadow) are measured on the alpha
/// channel instead, so the window is kept and its soft shadow dropped.
enum ContentBounds {
    struct Detection: Equatable {
        /// Area to keep, breathing room included, in pixels (top-left origin) of the analyzed image.
        var rect: CGRect
        /// Exact content box, without breathing room.
        var content: CGRect
        /// The capture is a window with its macOS shadow: `rect` is the window itself.
        var isShadowedWindow: Bool
        /// Estimated corner radius of that window, in pixels (0 otherwise).
        var cornerRadius: CGFloat
    }

    /// RGBA pixels, premultiplied, 8 bits per channel, rows stored top to bottom.
    struct Pixels {
        let width: Int
        let height: Int
        let bytes: [UInt8]

        init(width: Int, height: Int, bytes: [UInt8]) {
            precondition(bytes.count == width * height * 4)
            self.width = width; self.height = height; self.bytes = bytes
        }

        /// Renders `image` into an sRGB buffer.
        init?(_ image: CGImage) {
            let w = image.width, h = image.height
            guard w > 0, h > 0 else { return nil }
            var bytes = [UInt8](repeating: 0, count: w * h * 4)
            let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(
                    data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { return false }
                context.interpolationQuality = .none
                context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            guard drawn else { return nil }
            self.init(width: w, height: h, bytes: bytes)
        }
    }

    /// Largest per-channel difference (0…255) still counted as margin.
    static let defaultTolerance = 24

    /// Detection inside `region` (pixels, top-left origin) of `image`; the result is in image pixels.
    /// `scale`: pixels per point, so the breathing room looks the same on Retina and non-Retina captures.
    static func detect(in image: CGImage, region: CGRect? = nil, scale: CGFloat = 1) -> Detection? {
        let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let area = (region ?? full).integral.intersection(full)
        guard !area.isEmpty,
              let source = area == full ? image : image.cropping(to: area),
              let pixels = Pixels(source),
              var detection = detect(pixels, scale: scale)
        else { return nil }
        detection.rect = detection.rect.offsetBy(dx: area.minX, dy: area.minY)
        detection.content = detection.content.offsetBy(dx: area.minX, dy: area.minY)
        return detection
    }

    /// Detection on a raw buffer. `nil` if the image is uniform (no content at all).
    static func detect(_ pixels: Pixels, tolerance: Int = defaultTolerance, scale: CGFloat = 1) -> Detection? {
        pixels.bytes.withUnsafeBufferPointer { bytes in
            let scanner = Scanner(bytes: bytes, width: pixels.width, height: pixels.height)
            return scanner.isTransparentFramed
                ? scanner.detectOnAlpha(scale: scale)
                : scanner.detectOnColor(tolerance: tolerance, scale: scale)
        }
    }

    /// Does keeping `rect` remove anything worth removing from an image of `size` (pixels)?
    /// Slivers of a pixel or two are not a trim: the capture is already balanced.
    static func trims(_ rect: CGRect, in size: CGSize) -> Bool {
        let threshold = max(2, min(size.width, size.height) * 0.005)
        return rect.minX >= threshold || rect.minY >= threshold
            || size.width - rect.maxX >= threshold || size.height - rect.maxY >= threshold
    }

    /// Room left around the content: proportional to it, within a few points.
    static func breathing(for content: CGSize, scale: CGFloat) -> CGFloat {
        let scale = max(scale, 1)
        return min(max((min(content.width, content.height) * 0.03).rounded(), 6 * scale), 24 * scale)
    }

    // MARK: - Scanning

    private enum Edge: CaseIterable { case top, bottom, left, right }

    private struct Scanner {
        let bytes: UnsafeBufferPointer<UInt8>
        let width: Int
        let height: Int

        func alpha(_ x: Int, _ y: Int) -> UInt8 { bytes[(y * width + x) * 4 + 3] }

        /// All four corners see through: a window captured with its shadow, or a cut-out.
        var isTransparentFramed: Bool {
            [(0, 0), (width - 1, 0), (0, height - 1), (width - 1, height - 1)].allSatisfy { alpha($0.0, $0.1) < 16 }
        }

        /// Pixels of line `index` along `edge` (a row for top/bottom, a column for left/right),
        /// limited to `span` across the line.
        func line(_ edge: Edge, _ index: Int, span: Range<Int>) -> (start: Int, stride: Int, count: Int) {
            switch edge {
            case .top: ((index * width + span.lowerBound) * 4, 4, span.count)
            case .bottom: (((height - 1 - index) * width + span.lowerBound) * 4, 4, span.count)
            case .left: ((span.lowerBound * width + index) * 4, width * 4, span.count)
            case .right: ((span.lowerBound * width + width - 1 - index) * 4, width * 4, span.count)
            }
        }

        /// Number of margin lines along `edge`: lines where at most `allowance` pixels fail `isMargin`.
        func inset(_ edge: Edge, span: Range<Int>, limit: Int, allowance: (Int) -> Int, isMargin: (Int) -> Bool) -> Int {
            guard !span.isEmpty else { return 0 }
            var depth = 0
            while depth < limit {
                let (start, stride, count) = line(edge, depth, span: span)
                let allowed = allowance(count)
                var misses = 0
                var offset = start
                for _ in 0..<count {
                    if !isMargin(offset) {
                        misses += 1
                        if misses > allowed { return depth }
                    }
                    offset += stride
                }
                depth += 1
            }
            return depth
        }

        /// Per-channel median of the outermost line: the margin's color, ignoring a few stray pixels.
        func referenceColor(_ edge: Edge, span: Range<Int>) -> (UInt8, UInt8, UInt8, UInt8) {
            var histograms = [[Int]](repeating: [Int](repeating: 0, count: 256), count: 4)
            let (start, stride, count) = line(edge, 0, span: span)
            var offset = start
            for _ in 0..<count {
                for channel in 0..<4 { histograms[channel][Int(bytes[offset + channel])] += 1 }
                offset += stride
            }
            func median(_ histogram: [Int]) -> UInt8 {
                var seen = 0
                for (value, n) in histogram.enumerated() {
                    seen += n
                    if seen * 2 >= count { return UInt8(value) }
                }
                return 0
            }
            return (median(histograms[0]), median(histograms[1]), median(histograms[2]), median(histograms[3]))
        }

        /// Opaque capture: each edge is peeled against its own dominant color.
        func detectOnColor(tolerance: Int, scale: CGFloat) -> Detection? {
            // Sparse noise (dust, dithering) is forgiven on long lines only: a thin line of content
            // on a short line is never mistaken for noise.
            let allowance: (Int) -> Int = { $0 / 500 }
            typealias Color = (r: Int, g: Int, b: Int, a: Int)
            func reference(_ edge: Edge, span: Range<Int>) -> Color {
                let (r, g, b, a) = referenceColor(edge, span: span)
                return (Int(r), Int(g), Int(b), Int(a))
            }
            func matches(_ o: Int, _ c: Color) -> Bool {
                abs(Int(bytes[o]) - c.r) <= tolerance && abs(Int(bytes[o + 1]) - c.g) <= tolerance
                    && abs(Int(bytes[o + 2]) - c.b) <= tolerance && abs(Int(bytes[o + 3]) - c.a) <= tolerance
            }
            func close(_ a: Color, _ b: Color) -> Bool {
                abs(a.r - b.r) <= tolerance && abs(a.g - b.g) <= tolerance && abs(a.b - b.b) <= tolerance && abs(a.a - b.a) <= tolerance
            }

            // The margin color is the one most of the image's border shares. An edge whose own color
            // differs is content touching that edge (a flat panel, a header): it is never peeled.
            let fullSpans: [(Edge, Range<Int>)] = [(.top, 0..<width), (.bottom, 0..<width), (.left, 0..<height), (.right, 0..<height)]
            let candidates = fullSpans.map { reference($0.0, span: $0.1) }
            let scores = candidates.map { candidate in
                fullSpans.reduce(0) { total, entry in
                    let (start, stride, count) = line(entry.0, 0, span: entry.1)
                    var hits = 0, offset = start
                    for _ in 0..<count {
                        if matches(offset, candidate) { hits += 1 }
                        offset += stride
                    }
                    return total + hits
                }
            }
            let margin = candidates[scores.indices.max { scores[$0] < scores[$1] } ?? 0]

            func peel(_ edge: Edge, span: Range<Int>, limit: Int) -> Int {
                let color = reference(edge, span: span)
                guard close(color, margin) else { return 0 }
                return inset(edge, span: span, limit: limit, allowance: allowance) { matches($0, color) }
            }
            let top = peel(.top, span: 0..<width, limit: height)
            guard top < height else { return nil }
            let bottom = peel(.bottom, span: 0..<width, limit: height - top)
            guard top + bottom < height else { return nil }
            // Columns only across the content's rows: the top and bottom margins may have another color.
            let rows = top..<(height - bottom)
            let left = peel(.left, span: rows, limit: width)
            guard left < width else { return nil }
            let right = peel(.right, span: rows, limit: width - left)
            guard left + right < width else { return nil }

            let content = CGRect(x: left, y: top, width: width - left - right, height: height - top - bottom)
            let room = breathing(for: content.size, scale: scale)
            let rect = content.insetBy(dx: -room, dy: -room).intersection(CGRect(x: 0, y: 0, width: width, height: height))
            return Detection(rect: rect, content: content, isShadowedWindow: false, cornerRadius: 0)
        }

        /// Transparent margins: the opaque core is the window, the faint halo around it its shadow.
        func detectOnAlpha(scale: CGFloat) -> Detection? {
            let none: (Int) -> Int = { _ in 0 }
            func box(minimumAlpha: UInt8) -> CGRect? {
                let isMargin: (Int) -> Bool = { bytes[$0 + 3] < minimumAlpha }
                let top = inset(.top, span: 0..<width, limit: height, allowance: none, isMargin: isMargin)
                guard top < height else { return nil }
                let bottom = inset(.bottom, span: 0..<width, limit: height - top, allowance: none, isMargin: isMargin)
                let rows = top..<(height - bottom)
                let left = inset(.left, span: rows, limit: width, allowance: none, isMargin: isMargin)
                let right = inset(.right, span: rows, limit: width - left, allowance: none, isMargin: isMargin)
                return CGRect(x: left, y: top, width: width - left - right, height: height - top - bottom)
            }
            guard let visible = box(minimumAlpha: 8) else { return nil }
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)

            // A window shadow surrounds an opaque core by several pixels on most sides.
            if let core = box(minimumAlpha: 217), core.width >= 16, core.height >= 16 {
                let halo = [core.minX - visible.minX, core.minY - visible.minY, visible.maxX - core.maxX, visible.maxY - core.maxY]
                if halo.filter({ $0 >= 4 }).count >= 3 {
                    return Detection(rect: core, content: core, isShadowedWindow: true, cornerRadius: cornerRadius(of: core))
                }
            }
            // Cut-out (logo, icon): keep everything visible, with a little room.
            let room = breathing(for: visible.size, scale: scale)
            return Detection(rect: visible.insetBy(dx: -room, dy: -room).intersection(bounds), content: visible, isShadowedWindow: false, cornerRadius: 0)
        }

        /// Rounded window corner, measured along the diagonals: the arc crosses the diagonal at
        /// r·(1 − 1/√2) from the corner of its bounding box.
        func cornerRadius(of core: CGRect) -> CGFloat {
            let x0 = Int(core.minX), y0 = Int(core.minY), x1 = Int(core.maxX) - 1, y1 = Int(core.maxY) - 1
            let reach = Int(min(core.width, core.height) / 2)
            let corners = [(x0, y0, 1, 1), (x1, y0, -1, 1), (x0, y1, 1, -1), (x1, y1, -1, -1)]
            let depths = corners.map { x, y, dx, dy in
                var step = 0
                while step < reach, alpha(x + step * dx, y + step * dy) < 128 { step += 1 }
                return CGFloat(step)
            }
            let average = depths.reduce(0, +) / CGFloat(depths.count)
            return (average / (1 - 1 / 2.0.squareRoot())).rounded()
        }
    }
}
