import AVFoundation
import Foundation

/// Writes a studio composition to an MP4 (or a GIF), off the
/// main thread. The frames come from `StudioCompositor`, exactly as in the preview.
///
/// Reader/writer rather than an export session: it gives the bit rate and frame rate we
/// want, a single mixed audio track (computer + microphone) every player plays, and
/// progress that follows the frames actually written.
nonisolated enum StudioExporter {
    enum Failure: LocalizedError {
        case cannotRead, cannotWrite(String?)

        var errorDescription: String? {
            switch self {
            case .cannotRead: String(localized: "The recording couldn't be read for the export.")
            case let .cannotWrite(detail): detail ?? String(localized: "The video couldn't be written.")
            }
        }
    }

    /// Writes `composition` as H.264 MP4 at its render size. `progress` receives 0…1 on an
    /// arbitrary thread. Cancelling the task stops cleanly and removes the partial file.
    static func exportMP4(_ composition: StudioComposition, fps: Int, to url: URL, includeAudio: Bool = true, progress: @escaping @Sendable (Double) -> Void) async throws {
        try? FileManager.default.removeItem(at: url)
        let asset = composition.asset
        let duration = asset.duration.seconds
        let renderSize = composition.videoComposition.renderSize

        let reader = try AVAssetReader(asset: asset)
        let videoTracks = asset.tracks(withMediaType: .video)
        let videoOutput = AVAssetReaderVideoCompositionOutput(videoTracks: videoTracks, videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        videoOutput.videoComposition = composition.videoComposition
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else { throw Failure.cannotRead }
        reader.add(videoOutput)

        let audioTracks = includeAudio && composition.hasAudio ? asset.tracks(withMediaType: .audio) : []
        var audioOutput: AVAssetReaderAudioMixOutput?
        if !audioTracks.isEmpty {
            let output = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ])
            // Sped-up clips keep their pitch (voices don't turn into chipmunks).
            output.audioTimePitchAlgorithm = .spectral
            output.alwaysCopiesSampleData = false
            if reader.canAdd(output) {
                reader.add(output)
                audioOutput = output
            }
        }

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(renderSize.width),
            AVVideoHeightKey: Int(renderSize.height),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: StudioExportSettings.bitRate(canvas: renderSize, fps: fps),
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps * 2,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ])
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else { throw Failure.cannotWrite(nil) }
        writer.add(videoInput)

        var audioInput: AVAssetWriterInput?
        if audioOutput != nil {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: StudioExportSettings.audioBitRate,
            ])
            input.expectsMediaDataInRealTime = false
            if writer.canAdd(input) {
                writer.add(input)
                audioInput = input
            }
        }

        guard reader.startReading() else { throw reader.error ?? Failure.cannotRead }
        guard writer.startWriting() else {
            reader.cancelReading()
            throw Failure.cannotWrite(writer.error?.localizedDescription)
        }
        writer.startSession(atSourceTime: .zero)

        let pump = Pump(reader: reader, writer: writer)
        let video = Lane(output: videoOutput, input: videoInput, label: "video")
        let audio = audioOutput.flatMap { output in audioInput.map { Lane(output: output, input: $0, label: "audio") } }
        do {
            await withTaskCancellationHandler {
                await withTaskGroup(of: Void.self) { group in
                    group.addTask {
                        await pump.run(video) { time in
                            if duration > 0 { progress(min(0.99, time / duration)) }
                        }
                    }
                    if let audio {
                        group.addTask { await pump.run(audio, onSample: nil) }
                    }
                }
            } onCancel: {
                pump.cancel()
            }
            try Task.checkCancellation()
            guard reader.status != .failed else { throw reader.error ?? Failure.cannotRead }
            await writer.finishWriting()
            guard writer.status == .completed else { throw Failure.cannotWrite(writer.error?.localizedDescription) }
            progress(1)
        } catch {
            reader.cancelReading()
            if writer.status == .writing { writer.cancelWriting() }
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    /// Exports a GIF straight from the compositor's frames (build the composition at the
    /// GIF frame rate). No intermediate MP4: its compression noise changed every pixel of
    /// every frame, which defeated the GIF writer's "only what changed" frames and made the
    /// file several times heavier, and encoding it cost a pass of its own.
    static func exportGIF(_ composition: StudioComposition, to url: URL, fps: Double = RecordingMath.gifFrameRate, progress: @escaping @Sendable (Double) -> Void) async throws {
        try? FileManager.default.removeItem(at: url)
        let asset = composition.asset
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderVideoCompositionOutput(videoTracks: asset.tracks(withMediaType: .video), videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        output.videoComposition = composition.videoComposition
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw Failure.cannotRead }
        reader.add(output)
        let size = composition.videoComposition.renderSize
        try GIFEncoder.encode(
            reader: reader, output: output, duration: asset.duration.seconds, size: size,
            to: url, fps: fps, maxWidth: Int(size.width), progress: progress
        )
    }

    /// Feeds one writer input from one reader output on its own queue.
    private final class Pump: @unchecked Sendable {
        let reader: AVAssetReader
        let writer: AVAssetWriter
        private let lock = NSLock()
        private var cancelled = false

        init(reader: AVAssetReader, writer: AVAssetWriter) {
            self.reader = reader
            self.writer = writer
        }

        func cancel() {
            lock.withLock { cancelled = true }
        }

        private var isCancelled: Bool { lock.withLock { cancelled } }

        func run(_ lane: Lane, onSample: (@Sendable (Double) -> Void)?) async {
            let input = lane.input
            let queue = DispatchQueue(label: "app.shooot.studio.export.\(lane.label)")
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let finished = FinishOnce(continuation)
                input.requestMediaDataWhenReady(on: queue) { [self, lane] in
                    let output = lane.output, input = lane.input
                    while input.isReadyForMoreMediaData {
                        guard !isCancelled, reader.status == .reading, writer.status == .writing,
                              let sample = output.copyNextSampleBuffer()
                        else {
                            input.markAsFinished()
                            finished.resume()
                            return
                        }
                        if !input.append(sample) {
                            input.markAsFinished()
                            finished.resume()
                            return
                        }
                        onSample?(CMSampleBufferGetPresentationTimeStamp(sample).seconds)
                    }
                }
            }
        }
    }

    /// A reader output and the writer input it feeds; each is only touched on its own queue.
    private struct Lane: @unchecked Sendable {
        let output: AVAssetReaderOutput
        let input: AVAssetWriterInput
        let label: String
    }

    /// Resumes a continuation once, whichever path finishes first.
    private final class FinishOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Never>?

        init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }

        func resume() {
            let pending = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                defer { continuation = nil }
                return continuation
            }
            pending?.resume()
        }
    }
}
