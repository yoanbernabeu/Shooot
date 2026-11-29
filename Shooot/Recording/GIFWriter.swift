import Foundation

/// Streaming GIF89a writer with bounded memory: frames are quantised and LZW-compressed
/// one by one and written out right away. Only the previous frame is kept, to send just
/// the rectangle that changed and to merge identical frames into one longer frame.
///
/// Pure (no ImageIO, no disk): bytes go to `sink`, frames come in as RGBA pixels.
nonisolated final class GIFWriter {
    let width: Int
    let height: Int
    private let sink: (Data) throws -> Void
    /// Previous frame as shown (RGBA), to find what changed.
    private var previous: [UInt8]?
    /// Last encoded frame, held until its delay is final (identical frames lengthen it).
    private var pending: (rect: GIFRect, block: Data, delay: Int)?
    private var started = false

    init(width: Int, height: Int, sink: @escaping (Data) throws -> Void) {
        self.width = max(1, min(width, 65_535))
        self.height = max(1, min(height, 65_535))
        self.sink = sink
    }

    /// Adds a frame: `rgba` holds `width × height × 4` bytes, top row first (alpha ignored).
    /// `delay` in hundredths of a second.
    func addFrame(rgba: [UInt8], delay: Int) throws {
        precondition(rgba.count >= width * height * 4, "Frame smaller than the GIF")
        if !started { try writeHeader() }
        let rect: GIFRect
        if let previous {
            guard let changed = Self.changedRect(previous, rgba, width: width, height: height) else {
                // Nothing moved: the frame on screen simply stays longer.
                pending?.delay += delay
                return
            }
            rect = changed
        } else {
            rect = GIFRect(x: 0, y: 0, width: width, height: height)
        }
        try flushPending()
        let indexed = GIFQuantizer.quantize(rgba, stride: width, rect: rect)
        let data = GIFLZW.encode(indexed.indices, minCodeSize: 8)
        pending = (rect, Self.imageBlock(rect: rect, palette: indexed.palette, lzw: data), delay)
        previous = rgba
    }

    /// Writes the last frame and the trailer. The file is complete after this.
    func finish() throws {
        if !started { try writeHeader() }
        try flushPending()
        try sink(Data([0x3B]))
    }

    // MARK: - Blocks

    private func writeHeader() throws {
        started = true
        var data = Data("GIF89a".utf8)
        data.appendUInt16(width)
        data.appendUInt16(height)
        // No global color table: every frame has its own palette.
        data.append(contentsOf: [0x00, 0x00, 0x00])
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
        // Graphic control: "do not dispose" so the next sub-rectangle draws over this frame.
        data.append(contentsOf: [0x21, 0xF9, 0x04, 0x04])
        data.appendUInt16(min(max(2, pending.delay), 65_535))
        data.append(contentsOf: [0x00, 0x00])
        data.append(pending.block)
        try sink(data)
    }

    private static func imageBlock(rect: GIFRect, palette: [UInt8], lzw: Data) -> Data {
        var data = Data([0x2C])
        data.appendUInt16(rect.x)
        data.appendUInt16(rect.y)
        data.appendUInt16(rect.width)
        data.appendUInt16(rect.height)
        // Local color table of 256 entries (size field 7 = 2^(7+1)).
        data.append(0x87)
        data.append(contentsOf: palette)
        if palette.count < 768 { data.append(contentsOf: [UInt8](repeating: 0, count: 768 - palette.count)) }
        data.append(8) // LZW minimum code size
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

    /// Smallest rectangle containing every pixel that differs; `nil` if the frames are identical.
    static func changedRect(_ a: [UInt8], _ b: [UInt8], width: Int, height: Int) -> GIFRect? {
        var minX = width, minY = height, maxX = -1, maxY = -1
        a.withUnsafeBufferPointer { pa in
            b.withUnsafeBufferPointer { pb in
                pa.withMemoryRebound(to: UInt32.self) { wa in
                    pb.withMemoryRebound(to: UInt32.self) { wb in
                        for y in 0..<height {
                            let row = y * width
                            var first = -1, last = -1
                            for x in 0..<width where (wa[row + x] ^ wb[row + x]) & Self.rgbMask != 0 {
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
        return GIFRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    /// RGB bytes of an RGBA pixel read as a little-endian UInt32 (alpha ignored).
    private static let rgbMask: UInt32 = 0x00FF_FFFF
}

nonisolated struct GIFRect: Equatable, Sendable {
    var x: Int, y: Int, width: Int, height: Int
}

// MARK: - Palette

/// Per-frame palette of at most 256 colours. Flat UI usually has fewer: those frames keep
/// their exact colours. Otherwise, median cut on a 5-bit histogram, each colour mapped to
/// its nearest palette entry (no dithering: crisper text and flat areas).
nonisolated enum GIFQuantizer {
    struct Result {
        /// RGB triplets.
        var palette: [UInt8]
        var indices: [UInt8]
    }

    static func quantize(_ rgba: [UInt8], stride: Int, rect: GIFRect) -> Result {
        if let exact = exactPalette(rgba, stride: stride, rect: rect) { return exact }
        return medianCut(rgba, stride: stride, rect: rect)
    }

    /// Exact colours if there are 256 or fewer.
    static func exactPalette(_ rgba: [UInt8], stride: Int, rect: GIFRect) -> Result? {
        var lookup: [UInt32: UInt8] = [:]
        var palette: [UInt8] = []
        var indices = [UInt8](repeating: 0, count: rect.width * rect.height)
        var lastColor: UInt32 = .max, lastIndex: UInt8 = 0
        var n = 0
        for y in rect.y..<(rect.y + rect.height) {
            var p = (y * stride + rect.x) * 4
            for _ in 0..<rect.width {
                let color = UInt32(rgba[p]) << 16 | UInt32(rgba[p + 1]) << 8 | UInt32(rgba[p + 2])
                if color != lastColor {
                    if let index = lookup[color] {
                        lastIndex = index
                    } else {
                        guard lookup.count < 256 else { return nil }
                        lastIndex = UInt8(lookup.count)
                        lookup[color] = lastIndex
                        palette.append(contentsOf: [rgba[p], rgba[p + 1], rgba[p + 2]])
                    }
                    lastColor = color
                }
                indices[n] = lastIndex
                n += 1
                p += 4
            }
        }
        return Result(palette: palette, indices: indices)
    }

    private struct Box {
        var bins: [Int]
        var count: Int
    }

    static func medianCut(_ rgba: [UInt8], stride: Int, rect: GIFRect) -> Result {
        // 5 bits per channel: 32 768 bins with their pixel count and colour sums.
        var counts = [Int](repeating: 0, count: 32_768)
        var sums = [Int](repeating: 0, count: 32_768 * 3)
        for y in rect.y..<(rect.y + rect.height) {
            var p = (y * stride + rect.x) * 4
            for _ in 0..<rect.width {
                let bin = bin(rgba[p], rgba[p + 1], rgba[p + 2])
                counts[bin] += 1
                sums[bin * 3] += Int(rgba[p]); sums[bin * 3 + 1] += Int(rgba[p + 1]); sums[bin * 3 + 2] += Int(rgba[p + 2])
                p += 4
            }
        }
        let used = (0..<32_768).filter { counts[$0] > 0 }
        var boxes = [Box(bins: used, count: used.reduce(0) { $0 + counts[$1] })]

        while boxes.count < 256 {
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

        var palette: [UInt8] = []
        var colors: [(Int, Int, Int)] = []
        for box in boxes {
            var r = 0, g = 0, b = 0
            for bin in box.bins { r += sums[bin * 3]; g += sums[bin * 3 + 1]; b += sums[bin * 3 + 2] }
            let n = max(1, box.count)
            let color = ((r + n / 2) / n, (g + n / 2) / n, (b + n / 2) / n)
            colors.append(color)
            palette.append(contentsOf: [UInt8(color.0), UInt8(color.1), UInt8(color.2)])
        }

        // Nearest palette entry for each used bin (bin centre).
        var map = [UInt8](repeating: 0, count: 32_768)
        for bin in used {
            let r = (bin >> 10) << 3 | 4, g = ((bin >> 5) & 31) << 3 | 4, b = (bin & 31) << 3 | 4
            var bestIndex = 0, bestDistance = Int.max
            for (i, c) in colors.enumerated() {
                let dr = r - c.0, dg = g - c.1, db = b - c.2
                // Perceptual-ish weights: green matters most, blue least.
                let distance = 3 * dr * dr + 4 * dg * dg + 2 * db * db
                if distance < bestDistance { bestDistance = distance; bestIndex = i }
            }
            map[bin] = UInt8(bestIndex)
        }

        var indices = [UInt8](repeating: 0, count: rect.width * rect.height)
        var n = 0
        for y in rect.y..<(rect.y + rect.height) {
            var p = (y * stride + rect.x) * 4
            for _ in 0..<rect.width {
                indices[n] = map[bin(rgba[p], rgba[p + 1], rgba[p + 2])]
                n += 1
                p += 4
            }
        }
        return Result(palette: palette, indices: indices)
    }

    private static func bin(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Int {
        Int(r >> 3) << 10 | Int(g >> 3) << 5 | Int(b >> 3)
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
