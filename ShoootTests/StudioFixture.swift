import AVFoundation
import CoreGraphics
import Foundation

/// Synthesises a small studio bundle (screen.mp4, optional camera.mov, events.json) so the
/// composition, compositor and exporter run end to end without a real recording.
nonisolated enum StudioFixture {
    struct Color { var r: UInt8, g: UInt8, b: UInt8 }

    /// Creates `<root>/recording.mp4`-less bundle with `studio/` inside. The screen is red on
    /// its left half and blue on its right half; the camera is solid yellow.
    static func make(in root: URL, duration: Double = 2, size: CGSize = CGSize(width: 320, height: 200), camera: Bool = false) async throws -> StudioBundle {
        let folder = root.appendingPathComponent(StudioFiles.folder, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let bundle = StudioBundle(folder: folder, recording: root.appendingPathComponent("recording.mp4"))

        try await writeVideo(to: bundle.screen, fileType: .mp4, size: size, duration: duration) { x, _ in
            x < Int(size.width) / 2 ? Color(r: 230, g: 20, b: 20) : Color(r: 20, g: 20, b: 230)
        }
        var events = RecordingEvents(pointSize: CGSize(width: size.width / 2, height: size.height / 2), pixelSize: size)
        events.cursor = stride(from: 0.0, through: duration, by: 1.0 / 60).map {
            RecordingEvents.CursorSample(t: $0, x: 0.25 + 0.5 * $0 / duration, y: 0.5)
        }
        events.clicks = [RecordingEvents.Click(t: duration / 2, x: 0.5, y: 0.5)]
        if camera {
            try await writeVideo(to: bundle.camera, fileType: .mov, size: CGSize(width: 160, height: 120), duration: duration) { _, _ in
                Color(r: 250, g: 220, b: 0)
            }
            events.camera = RecordingEvents.CameraTrack(offset: 0, pixelSize: CGSize(width: 160, height: 120), mirrored: true)
        }
        try JSONEncoder().encode(events).write(to: bundle.events)
        return bundle
    }

    /// Writes an H.264 video whose every frame is `color(x, y)`, at 30 fps.
    static func writeVideo(to url: URL, fileType: AVFileType, size: CGSize, duration: Double, color: (Int, Int) -> Color) async throws {
        try? FileManager.default.removeItem(at: url)
        let width = Int(size.width), height = Int(size.height)
        let writer = try AVAssetWriter(outputURL: url, fileType: fileType)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)

        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
        guard let buffer else { throw CocoaError(.fileWriteUnknown) }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
            let pixels = base.assumingMemoryBound(to: UInt8.self)
            for y in 0..<height {
                for x in 0..<width {
                    let c = color(x, y)
                    let offset = y * rowBytes + x * 4
                    pixels[offset] = c.b; pixels[offset + 1] = c.g; pixels[offset + 2] = c.r; pixels[offset + 3] = 255
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])

        let frames = Int((duration * 30).rounded())
        for frame in 0..<frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    /// A solid image, standing in for the app's background renderer.
    static func solidImage(width: Int, height: Int, color: Color) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(srgbRed: CGFloat(color.r) / 255, green: CGFloat(color.g) / 255, blue: CGFloat(color.b) / 255, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
