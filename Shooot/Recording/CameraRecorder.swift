import AVFoundation

/// The camera: one capture session shared by the live bubble (its preview layer) and the
/// camera file, so the bubble and `camera.mov` show exactly the same frames.
///
/// The file is written with `AVAssetWriter` from a video data output: never mirrored
/// (the bubble mirrors only its preview), about 30 fps, native size capped at 1080p.
/// Its first frame's time is kept on the host clock, the clock of ScreenCaptureKit's
/// timestamps, so the studio can line it up with the screen.
nonisolated final class CameraRecorder: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    struct Result: Sendable {
        let url: URL
        /// Host-clock time of the file's first frame, in seconds.
        let firstFrameTime: Double
        let pixelSize: CGSize
    }

    enum Failure: LocalizedError {
        case unavailable

        var errorDescription: String? {
            String(localized: "The camera is not available.")
        }
    }

    let session = AVCaptureSession()
    /// Configuration and start/stop: `startRunning` blocks, never on the main thread.
    private let sessionQueue = DispatchQueue(label: "app.shooot.camera.session", qos: .userInitiated)
    /// Frames and the writer: every property below is only touched on this queue.
    private let videoQueue = DispatchQueue(label: "app.shooot.camera.frames", qos: .userInitiated)
    private let output = AVCaptureVideoDataOutput()
    private var input: AVCaptureDeviceInput?

    private var destination: (url: URL, codec: VideoCodec)?
    private var writer: AVAssetWriter?
    private var writerInput: AVAssetWriterInput?
    private var firstFrameTime: Double?
    private var pixelSize: CGSize = .zero

    /// Runs the session on the camera `deviceID` (switching camera if another one runs).
    func start(deviceID: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            sessionQueue.async { [self] in
                do {
                    try configure(deviceID: deviceID)
                    if !session.isRunning { session.startRunning() }
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Stops the session (the camera light goes off).
    func stop() {
        sessionQueue.async { [self] in
            guard session.isRunning else { return }
            session.stopRunning()
        }
    }

    private func configure(deviceID: String) throws {
        if input?.device.uniqueID == deviceID { return }
        guard let device = AVCaptureDevice(uniqueID: deviceID) else { throw Failure.unavailable }
        let newInput = try AVCaptureDeviceInput(device: device)

        session.beginConfiguration()
        if let input { session.removeInput(input) }
        guard session.canAddInput(newInput) else {
            if let input { session.addInput(input) }
            session.commitConfiguration()
            throw Failure.unavailable
        }
        session.addInput(newInput)
        input = newInput
        if !session.outputs.contains(output), session.canAddOutput(output) {
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: videoQueue)
            session.addOutput(output)
        }
        // Native size up to 1080p; larger frames are scaled down by the writer.
        session.sessionPreset = session.canSetSessionPreset(.hd1920x1080) ? .hd1920x1080 : .high
        if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }
        session.commitConfiguration()

        // About 30 fps: smooth for a face, half the work of 60.
        let frameDuration = CMTime(value: 1, timescale: 30)
        if device.activeFormat.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= 30 && $0.maxFrameRate >= 30 }),
           (try? device.lockForConfiguration()) != nil {
            device.activeVideoMinFrameDuration = frameDuration
            device.unlockForConfiguration()
        }
    }

    // MARK: - File

    /// Starts writing the frames to `url`, from the next frame on.
    func beginRecording(to url: URL, codec: VideoCodec) {
        videoQueue.async { [self] in
            destination = (url, codec)
            writer = nil
            writerInput = nil
            firstFrameTime = nil
        }
    }

    /// Finishes the file. `nil` when no frame was written or the writer failed.
    func endRecording() async -> Result? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Result?, Never>) in
            videoQueue.async { [self] in
                let url = destination?.url
                destination = nil
                guard let writer, let writerInput, let firstFrameTime, let url, writer.status == .writing else {
                    writer?.cancelWriting()
                    reset()
                    return continuation.resume(returning: nil)
                }
                let result = Result(url: url, firstFrameTime: firstFrameTime, pixelSize: pixelSize)
                writerInput.markAsFinished()
                nonisolated(unsafe) let finishing = writer
                finishing.finishWriting {
                    continuation.resume(returning: finishing.status == .completed ? result : nil)
                }
                reset()
            }
        }
    }

    /// Drops the file being written (the recording failed or was given up): no more frames
    /// are appended, the writer is cancelled and its partial file deleted.
    func cancelRecording() {
        videoQueue.async { [self] in
            let url = destination?.url
            destination = nil
            writer?.cancelWriting()
            reset()
            if let url { try? FileManager.default.removeItem(at: url) }
        }
    }

    private func reset() {
        writer = nil
        writerInput = nil
        firstFrameTime = nil
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let destination else { return }
        if writer == nil, !makeWriter(for: sampleBuffer, destination: destination) {
            // Can't write this file: the screen recording goes on without the camera.
            self.destination = nil
            return
        }
        guard let writer, writer.status == .writing, let writerInput, writerInput.isReadyForMoreMediaData else { return }
        writerInput.append(sampleBuffer)
    }

    /// Writer sized from the first frame, its session starting at that frame.
    private func makeWriter(for sampleBuffer: CMSampleBuffer, destination: (url: URL, codec: VideoCodec)) -> Bool {
        guard let format = CMSampleBufferGetFormatDescription(sampleBuffer) else { return false }
        let dimensions = CMVideoFormatDescriptionGetDimensions(format)
        let size = CameraMath.recordedSize(width: Int(dimensions.width), height: Int(dimensions.height))
        try? FileManager.default.removeItem(at: destination.url)
        guard let writer = try? AVAssetWriter(outputURL: destination.url, fileType: .mov) else { return false }
        var settings: [String: Any] = [
            AVVideoCodecKey: destination.codec == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: size.width,
            AVVideoHeightKey: size.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoExpectedSourceFrameRateKey: 30,
                AVVideoMaxKeyFrameIntervalKey: 60,
                // About 8 Mbit/s at 1080p: room for later edits.
                AVVideoAverageBitRateKey: size.width * size.height * 4,
            ],
        ]
        if size.width != Int(dimensions.width) || size.height != Int(dimensions.height) {
            settings[AVVideoScalingModeKey] = AVVideoScalingModeResizeAspectFill
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { return false }
        writer.add(input)
        guard writer.startWriting() else { return false }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        writer.startSession(atSourceTime: time)
        self.writer = writer
        writerInput = input
        pixelSize = CGSize(width: size.width, height: size.height)
        let hostClock = CMClockGetHostTimeClock()
        firstFrameTime = CMSyncConvertTime(time, from: session.synchronizationClock ?? hostClock, to: hostClock).seconds
        return true
    }
}
