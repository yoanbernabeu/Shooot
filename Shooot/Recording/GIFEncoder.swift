import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// Turns a recorded video into an animated GIF (ImageIO), off the main thread.
nonisolated enum GIFEncoder {
    enum Failure: LocalizedError {
        case noVideo, cannotCreateFile, cannotFinish

        var errorDescription: String? {
            switch self {
            case .noVideo: String(localized: "The recording has no video.")
            case .cannotCreateFile, .cannotFinish: String(localized: "The GIF couldn't be written.")
            }
        }
    }

    /// Encodes `video` into `output`. `progress` receives 0…1 (on an arbitrary thread).
    /// Cancelling the task stops cleanly and removes the partial file.
    static func encode(
        video: URL,
        to output: URL,
        fps: Double = RecordingMath.gifFrameRate,
        maxWidth: Int,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let asset = AVURLAsset(url: video)
        let duration = try await asset.load(.duration).seconds
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.noVideo }
        let natural = try await track.load(.naturalSize)
        let size = RecordingMath.gifPixelSize(width: Int(natural.width), height: Int(natural.height), maxWidth: maxWidth)

        let times = RecordingMath.gifFrameTimes(duration: duration, fps: fps)
        let delays = RecordingMath.gifDelays(frameCount: times.count, fps: fps)

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: size.width, height: size.height)
        // Half a frame of tolerance: much faster than exact seeking, invisible at 15 fps.
        let tolerance = CMTime(seconds: 0.5 / fps, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        // The frame count is only known once identical frames are merged: ImageIO
        // needs an upper bound, the real count is what gets added.
        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.gif.identifier as CFString, times.count, nil) else {
            throw Failure.cannotCreateFile
        }
        let fileProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: 0,
                // One palette per frame: much better colors for UI than a single global palette.
                kCGImagePropertyGIFHasGlobalColorMap: false,
            ] as [CFString: Any],
        ]
        CGImageDestinationSetProperties(destination, fileProperties as CFDictionary)

        func add(_ image: CGImage, delay: Int) {
            let properties: [CFString: Any] = [
                kCGImagePropertyGIFDictionary: [
                    kCGImagePropertyGIFDelayTime: Double(delay) / 100,
                    kCGImagePropertyGIFUnclampedDelayTime: Double(delay) / 100,
                ] as [CFString: Any],
            ]
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        }

        var merger = GIFFrameMerger<CGImage>()
        var done = 0
        do {
            let cmTimes = times.map { CMTime(seconds: $0, preferredTimescale: 600) }
            for await result in generator.images(for: cmTimes) {
                try Task.checkCancellation()
                let delay = delays[min(done, delays.count - 1)]
                done += 1
                progress(Double(done) / Double(times.count))
                // A frame that can't be decoded only lengthens the previous one.
                guard let image = try? result.image else { continue }
                if let flushed = merger.add(image, hash: fingerprint(image), delay: delay) {
                    add(flushed.frame, delay: flushed.delay)
                }
            }
            try Task.checkCancellation()
            if let last = merger.finish() { add(last.frame, delay: last.delay) }
            guard CGImageDestinationFinalize(destination) else { throw Failure.cannotFinish }
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    /// Hash of the pixels, to detect frames identical to the previous one.
    private static func fingerprint(_ image: CGImage) -> Int {
        guard let data = image.dataProvider?.data as Data? else { return Int.random(in: .min ... .max) }
        var hasher = Hasher()
        hasher.combine(image.width)
        hasher.combine(image.height)
        // Every byte: `Data`'s own hash only looks at a prefix (the top rows of the frame).
        data.withUnsafeBytes { hasher.combine(bytes: $0) }
        return hasher.finalize()
    }
}
