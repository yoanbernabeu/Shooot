import AVFoundation
import CoreGraphics
import VideoToolbox

/// Turns a recorded video into an animated GIF, off the main thread, with bounded memory:
/// frames are decoded, quantised and written one at a time (`GIFWriter`).
nonisolated enum GIFEncoder {
    enum Failure: LocalizedError {
        case noVideo, cannotCreateFile

        var errorDescription: String? {
            switch self {
            case .noVideo: String(localized: "The recording has no video.")
            case .cannotCreateFile: String(localized: "The GIF couldn't be written.")
            }
        }
    }

    /// Encodes `video` into `output`. `progress` receives 0…1 (on an arbitrary thread);
    /// it reaches 1 once the file is complete. Cancelling the task stops cleanly and
    /// removes the partial file.
    static func encode(
        video: URL,
        to gifURL: URL,
        fps: Double = RecordingMath.gifFrameRate,
        maxWidth: Int,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let asset = AVURLAsset(url: video)
        let duration = try await asset.load(.duration).seconds
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.noVideo }
        let natural = try await track.load(.naturalSize)

        // Decoded in order, one frame kept at a time: fast and bounded in memory, however
        // long the recording (seeking frame by frame is several times slower).
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw Failure.noVideo }
        reader.add(output)
        try encode(reader: reader, output: output, duration: duration, size: natural, to: gifURL, fps: fps, maxWidth: maxWidth, progress: progress)
    }

    /// Encodes the frames of `output` (BGRA, added to `reader`, not started), `duration`
    /// seconds of `size` pixels. Frames arriving at `fps` map one to one onto the GIF's.
    static func encode(
        reader: AVAssetReader,
        output: AVAssetReaderOutput,
        duration: Double,
        size natural: CGSize,
        to gifURL: URL,
        fps: Double = RecordingMath.gifFrameRate,
        maxWidth: Int,
        progress: @escaping @Sendable (Double) -> Void
    ) throws {
        let size = RecordingMath.gifPixelSize(width: Int(natural.width), height: Int(natural.height), maxWidth: maxWidth)
        let times = RecordingMath.gifFrameTimes(duration: duration, fps: fps)
        let delays = RecordingMath.gifDelays(frameCount: times.count, fps: fps)

        guard FileManager.default.createFile(atPath: gifURL.path, contents: nil),
              let file = try? FileHandle(forWritingTo: gifURL)
        else { throw Failure.cannotCreateFile }
        let stream = BufferedFile(file)
        let writer = GIFWriter(width: size.width, height: size.height) { try stream.write($0) }
        // Every frame is drawn at the exact GIF size.
        let canvas = FrameCanvas(width: size.width, height: size.height)

        do {
            guard reader.startReading() else { throw reader.error ?? Failure.noVideo }
            var sampler = GIFFrameSampler(times: times)
            var emitted = 0
            var previous: CMSampleBuffer?

            /// Writes `frame` for the next `count` sample times, as one frame of their total delay.
            func emit(_ frame: CMSampleBuffer?, count: Int) throws {
                guard count > 0 else { return }
                let delay = delays[emitted..<min(emitted + count, delays.count)].reduce(0, +)
                emitted += count
                if let frame, let pixels = canvas.pixels(of: frame) {
                    try writer.addFrame(rgba: pixels, delay: delay)
                }
                // The last few percent are for closing the file.
                progress(Double(emitted) / Double(times.count) * 0.98)
            }

            while let buffer = output.copyNextSampleBuffer() {
                try Task.checkCancellation()
                // Buffers without an image (markers) carry no frame.
                guard CMSampleBufferGetImageBuffer(buffer) != nil else { continue }
                let timestamp = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
                let count = sampler.advance(to: timestamp)
                // A late first frame also covers the very beginning.
                try emit(previous ?? buffer, count: count)
                previous = buffer
            }
            if reader.status == .failed, previous == nil { throw reader.error ?? Failure.noVideo }
            try emit(previous, count: sampler.finish())
            try Task.checkCancellation()
            try writer.finish()
            try stream.close()
            progress(1)
        } catch {
            reader.cancelReading()
            try? stream.close()
            try? FileManager.default.removeItem(at: gifURL)
            throw error
        }
    }
}

/// Reusable RGBA bitmap at the GIF size.
private nonisolated final class FrameCanvas {
    let width: Int, height: Int
    private let context: CGContext?

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )
        context?.interpolationQuality = .high
    }

    /// Pixels of a decoded video frame, scaled to the canvas.
    func pixels(of buffer: CMSampleBuffer) -> [UInt8]? {
        guard let imageBuffer = CMSampleBufferGetImageBuffer(buffer) else { return nil }
        var image: CGImage?
        VTCreateCGImageFromCVPixelBuffer(imageBuffer, options: nil, imageOut: &image)
        return image.flatMap(pixels(of:))
    }

    /// Pixels top row first, 4 bytes per pixel (R, G, B, unused).
    func pixels(of image: CGImage) -> [UInt8]? {
        guard let context, let data = context.data else { return nil }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let buffer = UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height * 4)
        return Array(buffer)
    }
}

/// Writes to disk in chunks of about 1 MB.
private nonisolated final class BufferedFile {
    private let handle: FileHandle
    private var buffer = Data()

    init(_ handle: FileHandle) { self.handle = handle }

    func write(_ data: Data) throws {
        buffer.append(data)
        if buffer.count >= 1 << 20 { try flush() }
    }

    func close() throws {
        try flush()
        try handle.close()
    }

    private func flush() throws {
        guard !buffer.isEmpty else { return }
        try handle.write(contentsOf: buffer)
        buffer.removeAll(keepingCapacity: true)
    }
}
