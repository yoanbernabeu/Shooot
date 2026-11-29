import AVFoundation
import ScreenCaptureKit

/// What a recording follows.
enum RecordingTarget {
    /// Area in global Cocoa coordinates, on one screen.
    case area(CGRect, screen: NSScreen)
    /// A window, followed when it moves.
    case window(WindowInfo, screen: NSScreen)
    case screen(NSScreen)

    var screen: NSScreen {
        switch self {
        case let .area(_, screen), let .window(_, screen), let .screen(screen): screen
        }
    }

    var kind: CaptureKind {
        switch self {
        case .area: .area
        case .window: .window
        case .screen: .screen
        }
    }

    /// Size of the recorded content, in points.
    var pointSize: CGSize {
        switch self {
        case let .area(rect, screen): rect.intersection(screen.frame).size
        case let .window(info, _): info.frame.size
        case let .screen(screen): screen.frame.size
        }
    }
}

/// Encoding options read from the settings when a recording starts.
struct RecordingOptions {
    var frameRate: Int
    var codec: VideoCodec
    var showsCursor: Bool
    var showsClicks: Bool
    var systemAudio: Bool
    var microphone: Bool
    /// Microphone `uniqueID`; `nil` = the system default.
    var microphoneID: String?
    /// Shooot's click-ring overlay, kept in a display recording. Without it (window
    /// recordings), the native, subtler click effect is used.
    var clickOverlayWindowID: CGWindowID?
    /// The live camera bubble, also kept in a display recording. A window recording
    /// films the window alone (desktop-independent filter): the bubble can't be in it,
    /// the Video studio still has the camera on its own track.
    var cameraBubbleWindowID: CGWindowID?

    /// The Video studio's clean copy: same picture, without the pointer, clicks, any
    /// Shooot window (click rings, camera bubble) or sound.
    var studio: RecordingOptions {
        var options = self
        options.showsCursor = false
        options.showsClicks = false
        options.systemAudio = false
        options.microphone = false
        options.microphoneID = nil
        options.clickOverlayWindowID = nil
        options.cameraBubbleWindowID = nil
        return options
    }
}

/// One recording on ScreenCaptureKit, written straight to an MP4 by `SCRecordingOutput`
/// (hardware encoder, audio included). Area recordings crop on the GPU with `sourceRect`.
final class ScreenRecorder {
    enum Failure: LocalizedError {
        case displayNotFound

        var errorDescription: String? {
            String(localized: "The display to record is no longer available.")
        }
    }

    /// Why capture stopped without being asked to.
    enum Interruption {
        /// Writing the file failed (disk full…).
        case failed(Error)
        /// The stream stopped (display gone, system stopped it…).
        case stopped(Error)
        /// Every recorded window went away: closed, or perhaps only hidden or minimised.
        case inactive
    }

    let outputURL: URL
    /// The stream or the file stopped on its own. Also kept in `interruption`, for a stop
    /// that happens before anyone listens (while starting).
    var onUnexpectedStop: ((Interruption) -> Void)?
    private(set) var interruption: Interruption?

    private var stream: SCStream?
    private var recording: SCRecordingOutput?
    private let bridge = RecorderBridge()
    private var finishWaiters: [CheckedContinuation<Void, Never>] = []
    private var isFinished = false
    private var isStopping = false
    private(set) var failure: Error?
    /// Host-clock time of the first complete frame, in seconds: where the file starts.
    private(set) var firstFrameTime: Double?

    init(outputURL: URL) {
        self.outputURL = outputURL
        bridge.handler = { [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
    }

    /// Starts capturing. Throws if ScreenCaptureKit refuses (permission, invalid source…).
    func start(_ target: RecordingTarget, options: RecordingOptions) async throws {
        let (filter, configuration) = try await Self.makeFilter(for: target, options: options)

        let stream = SCStream(filter: filter, configuration: configuration, delegate: bridge)
        // Only the first frame is looked at (start time); without a screen output,
        // ScreenCaptureKit would also log every dropped frame.
        try stream.addStreamOutput(bridge, type: .screen, sampleHandlerQueue: bridge.queue)

        let outputConfiguration = SCRecordingOutputConfiguration()
        outputConfiguration.outputURL = outputURL
        outputConfiguration.outputFileType = .mp4
        outputConfiguration.videoCodecType = options.codec == .hevc ? .hevc : .h264
        let recording = SCRecordingOutput(configuration: outputConfiguration, delegate: bridge)
        try stream.addRecordingOutput(recording)

        self.stream = stream
        self.recording = recording
        try await stream.startCapture()
    }

    /// Recorded duration so far, in seconds.
    var recordedDuration: Double {
        guard let seconds = recording?.recordedDuration.seconds, seconds.isFinite else { return 0 }
        return seconds
    }

    /// Stops and waits for ScreenCaptureKit to finalise the file. Returns `false` if it never
    /// confirmed within a generous delay: the file is then possibly incomplete, never deleted.
    @discardableResult
    func stop() async -> Bool {
        if !isStopping {
            isStopping = true
            if let stream { try? await stream.stopCapture() }
        }
        let confirmed = await waitForFinish()
        stream = nil
        return confirmed
    }

    private func waitForFinish() async -> Bool {
        guard !isFinished else { return isConfirmed }
        // Safety net only: a long recording on a slow disk can take a while to close.
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            self?.markFinished(confirmed: false)
        }
        await withCheckedContinuation { finishWaiters.append($0) }
        timeout.cancel()
        return isConfirmed
    }

    private var isConfirmed = false

    private func markFinished(confirmed: Bool = true) {
        guard !isFinished else { return }
        isFinished = true
        isConfirmed = confirmed
        let waiters = finishWaiters
        finishWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    private func handle(_ event: RecorderBridge.Event) {
        switch event {
        case .finished:
            markFinished()
        case let .failed(error):
            failure = failure ?? error
            markFinished()
            report(.failed(error))
        case let .streamStopped(error):
            report(.stopped(error))
        case .inactive:
            report(.inactive)
        case let .firstFrame(time):
            if firstFrameTime == nil { firstFrameTime = time }
        }
    }

    private func report(_ interruption: Interruption) {
        guard !isStopping else { return }
        if self.interruption == nil { self.interruption = interruption }
        onUnexpectedStop?(interruption)
    }

    // MARK: - Filter

    private static func makeFilter(for target: RecordingTarget, options: RecordingOptions) async throws -> (SCContentFilter, SCStreamConfiguration) {
        let configuration = SCStreamConfiguration()
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(options.frameRate))
        configuration.showsCursor = options.showsCursor
        configuration.showMouseClicks = options.showsClicks
        configuration.captureResolution = .best
        configuration.queueDepth = 6
        configuration.capturesAudio = options.systemAudio
        configuration.excludesCurrentProcessAudio = true
        configuration.captureMicrophone = options.microphone
        if options.microphone, let id = options.microphoneID ?? AVCaptureDevice.default(for: .audio)?.uniqueID {
            configuration.microphoneCaptureDeviceID = id
        }

        if case let .window(info, _) = target {
            let filter = SCContentFilter(desktopIndependentWindow: info.window)
            let scale = CGFloat(filter.pointPixelScale)
            let size = RecordingMath.videoPixelSize(points: filter.contentRect.size, scale: scale, maxDimension: options.codec.maxDimension)
            configuration.width = size.width
            configuration.height = size.height
            configuration.ignoreShadowsSingleWindow = true
            // H.264 and HEVC have no alpha: rounded corners are filled either way.
            configuration.shouldBeOpaque = true
            // A window resized during the recording is scaled into the frame, not cropped.
            configuration.scalesToFit = true
            configuration.preservesAspectRatio = true
            return (filter, configuration)
        }

        // Display: fresh content, so Shooot's own windows (frame, menu bar item) are excluded.
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let screen = target.screen
        guard let displayID = screen.displayID, let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw Failure.displayNotFound
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownApps = content.applications.filter { $0.processID == ownPID }
        // Every Shooot window stays out of the video, except the click rings and the camera bubble.
        let overlay = options.clickOverlayWindowID.flatMap { id in content.windows.first { $0.windowID == id } }
        if overlay != nil { configuration.showMouseClicks = false }
        let keptIDs = Set([options.clickOverlayWindowID, options.cameraBubbleWindowID].compactMap { $0 })
        let kept = content.windows.filter { keptIDs.contains($0.windowID) }
        let filter = ownApps.isEmpty
            ? SCContentFilter(display: display, excludingWindows: content.windows.filter {
                $0.owningApplication?.processID == ownPID && !keptIDs.contains($0.windowID)
            })
            : SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: kept)
        let scale = screen.backingScaleFactor

        var points = screen.frame.size
        if case let .area(rect, _) = target {
            let source = RecordingMath.sourceRect(global: rect, screenFrame: screen.frame)
            configuration.sourceRect = source
            points = source.size
        }
        let size = RecordingMath.videoPixelSize(points: points, scale: scale, maxDimension: options.codec.maxDimension)
        configuration.width = size.width
        configuration.height = size.height
        return (filter, configuration)
    }
}

/// ScreenCaptureKit callbacks arrive on its own queues: this bridge forwards them to the main actor.
nonisolated final class RecorderBridge: NSObject, SCStreamDelegate, SCStreamOutput, SCRecordingOutputDelegate, @unchecked Sendable {
    enum Event: Sendable {
        case finished
        case failed(Error)
        case streamStopped(Error)
        case inactive
        /// Host-clock time of the first complete frame.
        case firstFrame(Double)
    }

    let queue = DispatchQueue(label: "app.shooot.recording.frames", qos: .userInitiated)
    /// Set once, before the stream starts.
    var handler: (@Sendable (Event) -> Void)?

    /// Only read on `queue`, where every frame arrives.
    private var sawFirstFrame = false

    /// Frames are written by `SCRecordingOutput`; only the first complete one is looked at,
    /// to know when the file starts on the host clock (shared with the camera and events).
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, !sawFirstFrame,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: rawStatus) == .complete
        else { return }
        sawFirstFrame = true
        handler?(.firstFrame(CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds))
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        handler?(.streamStopped(error))
    }

    func streamDidBecomeInactive(_ stream: SCStream) {
        handler?(.inactive)
    }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        handler?(.finished)
    }

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        handler?(.failed(error))
    }
}
