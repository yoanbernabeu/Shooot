import CoreGraphics
import Foundation

/// Stitches successive frames of an area that scrolls vertically.
///
/// For each new frame, we look for the vertical offset that best matches
/// its rows with those of the previous frame (row signatures), then only append
/// the truly new rows. Fixed footers at the bottom (toolbar, banner)
/// are detected and appended only once, at the end.
actor Stitcher {
    static let maxHeight = 40_000
    /// Minimum area height (in pixels) for reliable stitching.
    static let minimumRows = 120

    private struct Frame {
        let image: CGImage
        let signatures: [[Float]]
    }

    private static let samplesPerRow = 24

    private var previous: Frame?
    /// Chunks already copied (only new rows are kept in memory).
    private var slices: [CGImage] = []
    /// Height of the fixed footer at the bottom (0 = none). It is appended once, at the end,
    /// from the last frame: that way the content right above it is the one shown last.
    private var footerRows = 0
    private var lastImage: CGImage?
    private var failures = 0
    /// Useful rows (excluding the fixed footer) of the previous frame.
    private var previousUsable = 0
    /// Fixed header at the top (navigation bar, sticky header), excluded from the offset search.
    private var fixedTop: Int?
    private(set) var height = 0
    private(set) var lostTrack = false
    /// Some content may have been skipped (scrolling too fast).
    private(set) var hadGap = false

    /// Adds a frame; returns the total height in pixels and the tracking state.
    func append(_ image: CGImage) -> (height: Int, lostTrack: Bool) {
        guard image.height >= Self.minimumRows, let signatures = Self.signatures(of: image) else {
            return (height, lostTrack)
        }
        let frame = Frame(image: image, signatures: signatures)

        guard let previous else {
            self.previous = frame
            if let copy = Self.copyRows(of: image, from: 0, count: image.height) { slices = [copy] }
            height = image.height
            previousUsable = image.height
            return (height, false)
        }
        guard previous.image.width == image.width, previous.image.height == image.height else {
            return (height, lostTrack)
        }

        // Fixed footer: only detected on the first scroll (otherwise we would keep
        // a footer that appeared midway, or blank rows mistaken for a footer).
        let fixedBottom = slices.count == 1 && footerRows == 0
            ? Self.fixedBottomRows(previous.signatures, signatures)
            : image.height - previousUsable
        let usable = image.height - fixedBottom
        // Sticky header: detected once, on the first real movement (not on two identical frames).
        if fixedTop == nil, slices.count == 1,
           Self.error(previous.signatures, signatures, shift: 0, rowStep: 4) >= 1.5 {
            fixedTop = Self.fixedTopRows(previous.signatures, signatures, limit: usable / 3)
        }
        let top = min(fixedTop ?? 0, max(0, usable - 2 * Stitcher.minimumRows / 3))

        switch Self.shift(from: Array(previous.signatures[top..<usable]), to: Array(signatures[top..<usable])) {
        case .some(0):
            // Nothing moved, but the frame is recognized: tracking is restored.
            failures = 0
            lostTrack = false
        case let .some(shift):
            failures = 0
            lostTrack = false
            // Remove the fixed footer already included in the first frame.
            if fixedBottom > 0, footerRows == 0, slices.count == 1, let first = slices.first {
                footerRows = fixedBottom
                slices[0] = Self.copyRows(of: first, from: 0, count: first.height - fixedBottom) ?? first
                height -= fixedBottom
            }
            if let rows = Self.copyRows(of: image, from: usable - shift, count: shift) {
                slices.append(rows)
                height += shift
            }
            previousUsable = usable
            lastImage = image
            self.previous = frame
        case .none:
            // Scrolling too fast: resync on the current frame to avoid getting stuck.
            failures += 1
            if failures >= 2 {
                lostTrack = true
                hadGap = true
                self.previous = frame
                failures = 0
            }
        }
        return (height + footerRows, lostTrack)
    }

    func makeImage() -> CGImage? {
        let footer = footerRows > 0 ? lastImage.flatMap { Self.copyRows(of: $0, from: $0.height - footerRows, count: footerRows) } : nil
        let parts = slices + (footer.map { [$0] } ?? [])
        guard let first = parts.first else { return nil }
        let width = first.width
        let total = parts.reduce(0) { $0 + $1.height }
        guard total > 0, let context = CGContext(
            data: nil, width: width, height: total, bitsPerComponent: 8, bytesPerRow: 0,
            space: first.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // Stack top to bottom; the context has its origin at the bottom.
        var top = 0
        for part in parts {
            context.draw(part, in: CGRect(x: 0, y: total - top - part.height, width: width, height: part.height))
            top += part.height
        }
        return context.makeImage()
    }

    // MARK: - Analysis

    /// Copies rows into a standalone image (avoids retaining the whole source image).
    private static func copyRows(of image: CGImage, from row: Int, count: Int) -> CGImage? {
        guard count > 0, row >= 0, row + count <= image.height,
              let slice = image.cropping(to: CGRect(x: 0, y: row, width: image.width, height: count)),
              let context = CGContext(
                data: nil, width: image.width, height: count, bitsPerComponent: 8, bytesPerRow: 0,
                space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.draw(slice, in: CGRect(x: 0, y: 0, width: image.width, height: count))
        return context.makeImage()
    }

    /// Signature of each row: luminance over a few spread-out columns.
    private static func signatures(of image: CGImage) -> [[Float]]? {
        let width = image.width, height = image.height
        guard width > 0, height > 0,
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return nil }
        let bytes = data.bindMemory(to: UInt8.self, capacity: width * height * 4)

        let step = max(1, width / samplesPerRow)
        var rows: [[Float]] = []
        rows.reserveCapacity(height)
        for y in 0..<height {
            var row = [Float](repeating: 0, count: samplesPerRow)
            let base = y * width * 4
            for i in 0..<samplesPerRow {
                let x = min(width - 1, i * step + step / 2)
                let o = base + x * 4
                row[i] = 0.299 * Float(bytes[o]) + 0.587 * Float(bytes[o + 1]) + 0.114 * Float(bytes[o + 2])
            }
            rows.append(row)
        }
        return rows
    }

    /// Number of identical top rows with content between two frames (sticky header).
    private static func fixedTopRows(_ old: [[Float]], _ new: [[Float]], limit: Int) -> Int {
        var count = 0
        var hasDetail = false
        while count < limit {
            let a = old[count], b = new[count]
            var diff: Float = 0
            for i in 0..<a.count { diff += abs(a[i] - b[i]) }
            if diff / Float(a.count) > 0.5 { break }
            if let minimum = a.min(), let maximum = a.max(), maximum - minimum > 12 { hasDetail = true }
            count += 1
        }
        return count >= 16 && hasDetail ? count : 0
    }

    /// Number of strictly identical bottom rows between two frames (fixed footer).
    /// A footer has content: uniform rows (empty background) don't count.
    private static func fixedBottomRows(_ old: [[Float]], _ new: [[Float]]) -> Int {
        var count = 0
        var hasDetail = false
        let limit = old.count / 3
        while count < limit {
            let a = old[old.count - 1 - count], b = new[new.count - 1 - count]
            var diff: Float = 0
            for i in 0..<a.count { diff += abs(a[i] - b[i]) }
            if diff / Float(a.count) > 0.5 { break }
            if let minimum = a.min(), let maximum = a.max(), maximum - minimum > 12 { hasDetail = true }
            count += 1
        }
        return count >= 16 && hasDetail ? count : 0
    }

    /// Offset (in rows) by which the content scrolled up, 0 if it is still,
    /// or `nil` if there is no reliable match.
    private static func shift(from old: [[Float]], to new: [[Float]]) -> Int? {
        let height = old.count
        let minOverlap = max(24, height / 6)
        guard height - minOverlap >= 1 else { return nil }

        if error(old, new, shift: 0, rowStep: 4) < 1.5 { return 0 }

        var best: (shift: Int, error: Float) = (0, .greatestFiniteMagnitude)
        for shift in 1...(height - minOverlap) {
            let e = error(old, new, shift: shift, rowStep: 3)
            if e < best.error { best = (shift, e) }
        }
        // Refine around the best candidate, row by row.
        let lower = max(1, best.shift - 2), upper = min(height - minOverlap, best.shift + 2)
        var refined = (shift: best.shift, error: error(old, new, shift: best.shift, rowStep: 1))
        for shift in lower...upper where shift != best.shift {
            let e = error(old, new, shift: shift, rowStep: 1)
            if e < refined.error { refined = (shift, e) }
        }
        return refined.error < 6 ? refined.shift : nil
    }

    /// Mean difference between rows `old[shift...]` and `new[0...]`.
    private static func error(_ old: [[Float]], _ new: [[Float]], shift: Int, rowStep: Int) -> Float {
        let overlap = old.count - shift
        guard overlap > 0 else { return .greatestFiniteMagnitude }
        var total: Float = 0
        var count = 0
        var y = 0
        while y < overlap {
            let a = old[y + shift], b = new[y]
            for i in 0..<a.count { total += abs(a[i] - b[i]) }
            count += a.count
            y += rowStep
        }
        return count > 0 ? total / Float(count) : .greatestFiniteMagnitude
    }
}
