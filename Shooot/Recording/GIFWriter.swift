import Foundation

/// Streaming GIF89a writer with bounded memory: frames are quantised and LZW-compressed
/// one by one and written out right away.
///
/// To keep files small:
/// - the first frame's palette is the GIF's global palette, reused by every later frame
///   whose new colours it already covers (no 768-byte table per frame);
/// - each later frame only covers the rectangle that changed, and inside it the pixels
///   that did not change are transparent (the frame below shows through), which LZW
///   turns into long cheap runs;
/// - frames with few colours get a smaller palette and shorter LZW codes;
/// - identical frames merge into one longer frame.
///
/// Pure (no ImageIO, no disk): bytes go to `sink`, frames come in as RGBA pixels.
nonisolated final class GIFWriter {
    /// Largest channel difference that still counts as "unchanged". Video frames carry
    /// compression noise that would otherwise make still areas look changed; a pixel
    /// that drifts slowly is rewritten once the total drift goes past it.
    static let defaultTolerance = 3

    let width: Int
    let height: Int
    let tolerance: Int
    private let sink: (Data) throws -> Void
    /// What each pixel was last written from (RGBA): the reference for changes.
    private var reference: [UInt8]?
    private var global: GIFPalette?
    /// Last encoded frame, held until its delay is final (identical frames lengthen it).
    private var pending: (block: Data, delay: Int, transparent: UInt8?)?
    private var started = false

    init(width: Int, height: Int, tolerance: Int = GIFWriter.defaultTolerance, sink: @escaping (Data) throws -> Void) {
        self.width = max(1, min(width, 65_535))
        self.height = max(1, min(height, 65_535))
        self.tolerance = max(0, tolerance)
        self.sink = sink
    }

    /// Adds a frame: `rgba` holds `width × height × 4` bytes, top row first (alpha ignored).
    /// `delay` in hundredths of a second.
    func addFrame(rgba: [UInt8], delay: Int) throws {
        precondition(rgba.count >= width * height * 4, "Frame smaller than the GIF")
        guard var reference else { return try addFirstFrame(rgba, delay: delay) }
        guard let changes = Self.changes(rgba, from: reference, width: width, height: height, tolerance: tolerance) else {
            // Nothing moved: the frame on screen simply stays longer.
            pending?.delay += delay
            return
        }
        try flushPending()
        let rect = changes.rect

        // Colours of the changed pixels, in rectangle order.
        var colors: [UInt32] = []
        colors.reserveCapacity(changes.count)
        for y in rect.y..<(rect.y + rect.height) {
            for x in rect.x..<(rect.x + rect.width) where changes.mask[(y - rect.y) * rect.width + (x - rect.x)] {
                colors.append(Self.color(rgba, at: y * width + x))
            }
        }
        // The global palette when it already covers every new colour, else a palette of their own.
        let local: GIFPalette? = global.map { $0.covers(colors) } == true ? nil : GIFPalette.make(colors)
        let palette = local ?? global!
        let transparent = UInt8(palette.count)

        var indices = [UInt8](repeating: transparent, count: rect.width * rect.height)
        var next = 0
        var lastColor: UInt32 = .max, lastIndex: UInt8 = 0
        for (i, changed) in changes.mask.enumerated() where changed {
            let color = colors[next]
            next += 1
            if color != lastColor { lastColor = color; lastIndex = palette.index(of: color) ?? 0 }
            indices[i] = lastIndex
            // The pixel now shows this colour: later changes are measured against it.
            let p = ((rect.y + i / rect.width) * width + rect.x + i % rect.width) * 4
            reference[p] = rgba[p]; reference[p + 1] = rgba[p + 1]; reference[p + 2] = rgba[p + 2]
        }
        self.reference = reference
        let data = GIFLZW.encode(indices, minCodeSize: palette.codeSize)
        pending = (Self.imageBlock(rect: rect, palette: local, codeSize: palette.codeSize, lzw: data), delay, transparent)
    }

    /// Writes the last frame and the trailer. The file is complete after this.
    func finish() throws {
        if !started { try writeHeader(palette: nil) }
        try flushPending()
        try sink(Data([0x3B]))
    }

    // MARK: - Frames

    /// The whole first frame, whose palette becomes the global one.
    private func addFirstFrame(_ rgba: [UInt8], delay: Int) throws {
        let count = width * height
        var colors = [UInt32](repeating: 0, count: count)
        for i in 0..<count { colors[i] = Self.color(rgba, at: i) }
        let palette = GIFPalette.make(colors)
        global = palette
        try writeHeader(palette: palette)

        var indices = [UInt8](repeating: 0, count: count)
        var lastColor: UInt32 = .max, lastIndex: UInt8 = 0
        for i in 0..<count {
            let color = colors[i]
            if color != lastColor { lastColor = color; lastIndex = palette.index(of: color) ?? 0 }
            indices[i] = lastIndex
        }
        let data = GIFLZW.encode(indices, minCodeSize: palette.codeSize)
        let rect = GIFRect(x: 0, y: 0, width: width, height: height)
        pending = (Self.imageBlock(rect: rect, palette: nil, codeSize: palette.codeSize, lzw: data), delay, nil)
        reference = rgba
    }

    /// Pixels that differ from `reference` by more than `tolerance` on a channel: their
    /// bounding rectangle, and inside it which pixels changed (row by row). `nil` if none.
    static func changes(_ frame: [UInt8], from reference: [UInt8], width: Int, height: Int, tolerance: Int)
        -> (rect: GIFRect, mask: [Bool], count: Int)? {
        var changed = [Bool](repeating: false, count: width * height)
        var minX = width, minY = height, maxX = -1, maxY = -1
        frame.withUnsafeBufferPointer { pf in
            reference.withUnsafeBufferPointer { pr in
                pf.withMemoryRebound(to: UInt32.self) { wf in
                    pr.withMemoryRebound(to: UInt32.self) { wr in
                        for y in 0..<height {
                            let row = y * width
                            var first = -1, last = -1
                            for x in 0..<width where (wf[row + x] ^ wr[row + x]) & rgbMask != 0 {
                                let p = (row + x) * 4
                                guard abs(Int(pf[p]) - Int(pr[p])) > tolerance
                                    || abs(Int(pf[p + 1]) - Int(pr[p + 1])) > tolerance
                                    || abs(Int(pf[p + 2]) - Int(pr[p + 2])) > tolerance
                                else { continue }
                                changed[row + x] = true
                                if first < 0 { first = x }
                                last = x
                            }
                            guard first >= 0 else { continue }
                            minX = min(minX, first); maxX = max(maxX, last)
                            minY = min(minY, y); maxY = y
                        }
                    }
                }
            }
        }
        guard maxX >= 0 else { return nil }
        let rect = GIFRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        var mask = [Bool](repeating: false, count: rect.width * rect.height)
        var count = 0
        for y in 0..<rect.height {
            for x in 0..<rect.width where changed[(rect.y + y) * width + rect.x + x] {
                mask[y * rect.width + x] = true
                count += 1
            }
        }
        return (rect, mask, count)
    }

    /// RGB bytes of an RGBA pixel read as a little-endian UInt32 (alpha ignored).
    private static let rgbMask: UInt32 = 0x00FF_FFFF

    private static func color(_ rgba: [UInt8], at pixel: Int) -> UInt32 {
        let p = pixel * 4
        return UInt32(rgba[p]) << 16 | UInt32(rgba[p + 1]) << 8 | UInt32(rgba[p + 2])
    }

    // MARK: - Blocks

    private func writeHeader(palette: GIFPalette?) throws {
        started = true
        var data = Data("GIF89a".utf8)
        data.appendUInt16(width)
        data.appendUInt16(height)
        if let palette {
            // Global color table, 8-bit colour resolution.
            data.append(contentsOf: [0xF0 | UInt8(palette.tableBits - 1), 0x00, 0x00])
            data.append(palette.table)
        } else {
            data.append(contentsOf: [0x00, 0x00, 0x00])
        }
        // NETSCAPE2.0: loop forever.
        data.append(contentsOf: [0x21, 0xFF, 0x0B])
        data.append(contentsOf: Array("NETSCAPE2.0".utf8))
        data.append(contentsOf: [0x03, 0x01, 0x00, 0x00, 0x00])
        try sink(data)
    }

    private func flushPending() throws {
        guard let pending else { return }
        self.pending = nil
        var data = Data()
        // Graphic control: "do not dispose" so the next frame draws over this one, and its
        // transparent pixels let this one show through.
        data.append(contentsOf: [0x21, 0xF9, 0x04, pending.transparent == nil ? 0x04 : 0x05])
        data.appendUInt16(min(max(2, pending.delay), 65_535))
        data.append(contentsOf: [pending.transparent ?? 0, 0x00])
        data.append(pending.block)
        try sink(data)
    }

    /// Image descriptor, local palette if any (otherwise the global one applies), then LZW data.
    private static func imageBlock(rect: GIFRect, palette: GIFPalette?, codeSize: Int, lzw: Data) -> Data {
        var data = Data([0x2C])
        data.appendUInt16(rect.x)
        data.appendUInt16(rect.y)
        data.appendUInt16(rect.width)
        data.appendUInt16(rect.height)
        if let palette {
            data.append(0x80 | UInt8(palette.tableBits - 1))
            data.append(palette.table)
        } else {
            data.append(0x00)
        }
        data.append(UInt8(codeSize))
        // Sub-blocks of at most 255 bytes, then a terminator.
        var offset = lzw.startIndex
        while offset < lzw.endIndex {
            let end = min(offset + 255, lzw.endIndex)
            data.append(UInt8(end - offset))
            data.append(lzw[offset..<end])
            offset = end
        }
        data.append(0x00)
        return data
    }
}

nonisolated struct GIFRect: Equatable, Sendable {
    var x: Int, y: Int, width: Int, height: Int
}

// MARK: - Palette

/// A palette of at most 255 colours: one index stays free for transparency. Flat UI
/// usually has fewer colours, kept exact. Otherwise, median cut on a 5-bit histogram,
/// each colour mapped to the entry nearest its exact value (no dithering: crisper text
/// and flat areas; mapping by histogram bin instead made blotches in dark backgrounds).
nonisolated final class GIFPalette {
    static let maxColors = 255

    /// RGB triplets.
    let rgb: [UInt8]
    /// Exact colours → index, when there are few enough.
    private let exact: [UInt32: UInt8]?
    /// Histogram bins the median cut was built from: the colours it represents well.
    private let coveredBins: [Bool]?
    /// Nearest entry of each colour met so far (median cut only).
    private var nearest: [UInt32: UInt8] = [:]

    private init(rgb: [UInt8], exact: [UInt32: UInt8]?, coveredBins: [Bool]?) {
        self.rgb = rgb
        self.exact = exact
        self.coveredBins = coveredBins
    }

    var count: Int { rgb.count / 3 }

    /// Bits per index for the colours plus the transparent index (GIF tables hold 2^bits entries).
    var tableBits: Int {
        var bits = 1
        while 1 << bits < count + 1 { bits += 1 }
        return bits
    }

    /// LZW minimum code size: GIF needs at least 2.
    var codeSize: Int { max(2, tableBits) }

    /// The colour table as written in the file, padded to its 2^bits entries.
    var table: Data {
        var data = Data(rgb)
        data.append(contentsOf: [UInt8](repeating: 0, count: (1 << tableBits) * 3 - rgb.count))
        return data
    }

    func index(of color: UInt32) -> UInt8? {
        if let exact { return exact[color] }
        guard let coveredBins, coveredBins[Self.bin(color)] else { return nil }
        if let index = nearest[color] { return index }
        let r = Int(color >> 16), g = Int((color >> 8) & 0xFF), b = Int(color & 0xFF)
        var best = 0, bestDistance = Int.max
        for i in 0..<count {
            let dr = r - Int(rgb[i * 3]), dg = g - Int(rgb[i * 3 + 1]), db = b - Int(rgb[i * 3 + 2])
            // Perceptual-ish weights: green matters most, blue least.
            let distance = 3 * dr * dr + 4 * dg * dg + 2 * db * db
            if distance < bestDistance { bestDistance = distance; best = i }
        }
        nearest[color] = UInt8(best)
        return UInt8(best)
    }

    /// Whether every colour maps onto this palette as well as the colours it was built from.
    func covers(_ colors: [UInt32]) -> Bool {
        var last: UInt32 = .max
        for color in colors where color != last {
            guard index(of: color) != nil else { return false }
            last = color
        }
        return true
    }

    static func make(_ colors: [UInt32]) -> GIFPalette {
        exactPalette(colors) ?? medianCut(colors)
    }

    /// Exact colours if there are `maxColors` or fewer.
    static func exactPalette(_ colors: [UInt32]) -> GIFPalette? {
        var lookup: [UInt32: UInt8] = [:]
        var rgb: [UInt8] = []
        var last: UInt32 = .max
        for color in colors where color != last {
            last = color
            guard lookup[color] == nil else { continue }
            guard lookup.count < maxColors else { return nil }
            lookup[color] = UInt8(lookup.count)
            rgb.append(contentsOf: [UInt8(color >> 16), UInt8((color >> 8) & 0xFF), UInt8(color & 0xFF)])
        }
        return GIFPalette(rgb: rgb, exact: lookup, coveredBins: nil)
    }

    private struct Box {
        var bins: [Int]
        var count: Int
    }

    static func medianCut(_ colors: [UInt32]) -> GIFPalette {
        // 5 bits per channel: 32 768 bins with their pixel count and colour sums.
        var counts = [Int](repeating: 0, count: 32_768)
        var sums = [Int](repeating: 0, count: 32_768 * 3)
        for color in colors {
            let bin = bin(color)
            counts[bin] += 1
            sums[bin * 3] += Int(color >> 16)
            sums[bin * 3 + 1] += Int((color >> 8) & 0xFF)
            sums[bin * 3 + 2] += Int(color & 0xFF)
        }
        let used = (0..<32_768).filter { counts[$0] > 0 }
        var boxes = [Box(bins: used, count: used.reduce(0) { $0 + counts[$1] })]

        while boxes.count < maxColors {
            // Split the box with the most pixels × widest channel range.
            var best = -1, bestScore = 0, bestChannel = 0
            for (i, box) in boxes.enumerated() where box.bins.count > 1 {
                let (channel, range) = widestChannel(box.bins)
                let score = range * box.count
                if score > bestScore { best = i; bestScore = score; bestChannel = channel }
            }
            guard best >= 0 else { break }
            var bins = boxes[best].bins
            bins.sort { component($0, bestChannel) < component($1, bestChannel) }
            // Median by pixel count.
            let half = boxes[best].count / 2
            var running = 0, cut = 1
            for (i, bin) in bins.enumerated() {
                running += counts[bin]
                if running >= half { cut = min(max(1, i + 1), bins.count - 1); break }
            }
            let low = Array(bins[..<cut]), high = Array(bins[cut...])
            boxes[best] = Box(bins: low, count: low.reduce(0) { $0 + counts[$1] })
            boxes.append(Box(bins: high, count: high.reduce(0) { $0 + counts[$1] }))
        }

        var rgb: [UInt8] = []
        for box in boxes {
            var r = 0, g = 0, b = 0
            for bin in box.bins { r += sums[bin * 3]; g += sums[bin * 3 + 1]; b += sums[bin * 3 + 2] }
            let n = max(1, box.count)
            rgb.append(contentsOf: [UInt8((r + n / 2) / n), UInt8((g + n / 2) / n), UInt8((b + n / 2) / n)])
        }
        var covered = [Bool](repeating: false, count: 32_768)
        for bin in used { covered[bin] = true }
        return GIFPalette(rgb: rgb, exact: nil, coveredBins: covered)
    }

    private static func bin(_ color: UInt32) -> Int {
        Int((color >> 19) & 31) << 10 | Int((color >> 11) & 31) << 5 | Int((color >> 3) & 31)
    }

    private static func component(_ bin: Int, _ channel: Int) -> Int {
        switch channel {
        case 0: bin >> 10
        case 1: (bin >> 5) & 31
        default: bin & 31
        }
    }

    private static func widestChannel(_ bins: [Int]) -> (channel: Int, range: Int) {
        var lo = [31, 31, 31], hi = [0, 0, 0]
        for bin in bins {
            for c in 0..<3 {
                let v = component(bin, c)
                lo[c] = min(lo[c], v); hi[c] = max(hi[c], v)
            }
        }
        let ranges = (0..<3).map { hi[$0] - lo[$0] }
        let channel = ranges.firstIndex(of: ranges.max()!)!
        return (channel, ranges[channel])
    }
}

// MARK: - LZW

/// GIF variant of LZW (variable code size up to 12 bits, clear code when the table is full).
nonisolated enum GIFLZW {
    static func encode(_ indices: [UInt8], minCodeSize: Int) -> Data {
        let clearCode = 1 << minCodeSize
        let endCode = clearCode + 1
        var output = [UInt8]()
        output.reserveCapacity(indices.count / 2)
        var accumulator = 0, bitCount = 0
        var codeSize = minCodeSize + 1
        var nextCode = endCode + 1

        func emit(_ code: Int) {
            accumulator |= code << bitCount
            bitCount += codeSize
            while bitCount >= 8 {
                output.append(UInt8(accumulator & 0xFF))
                accumulator >>= 8
                bitCount -= 8
            }
        }

        // Dictionary: (prefix code, byte) -> code, in a flat table reset on each clear.
        var table = [Int32](repeating: -1, count: 4096 * 256)
        var used: [Int] = []
        used.reserveCapacity(4096)

        emit(clearCode)
        guard var prefix = indices.first.map(Int.init) else {
            emit(endCode)
            if bitCount > 0 { output.append(UInt8(accumulator & 0xFF)) }
            return Data(output)
        }
        for i in 1..<max(1, indices.count) where i < indices.count {
            let byte = Int(indices[i])
            let key = prefix << 8 | byte
            let existing = table[key]
            if existing >= 0 {
                prefix = Int(existing)
                continue
            }
            emit(prefix)
            if nextCode < 4096 {
                table[key] = Int32(nextCode)
                used.append(key)
                // The decoder grows its code size one code later than the encoder adds it.
                if nextCode == 1 << codeSize { codeSize += 1 }
                nextCode += 1
            } else {
                emit(clearCode)
                for key in used { table[key] = -1 }
                used.removeAll(keepingCapacity: true)
                codeSize = minCodeSize + 1
                nextCode = endCode + 1
            }
            prefix = byte
        }
        emit(prefix)
        emit(endCode)
        if bitCount > 0 { output.append(UInt8(accumulator & 0xFF)) }
        return Data(output)
    }
}

private extension Data {
    nonisolated mutating func appendUInt16(_ value: Int) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }
}
