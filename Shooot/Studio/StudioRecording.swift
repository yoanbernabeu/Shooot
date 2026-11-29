import AVFoundation

/// The Video studio's tracks, recorded next to a plain video: a clean copy of the screen
/// (second ScreenCaptureKit stream, no pointer, clicks, Shooot windows or sound), the
/// camera file and the pointer events, gathered in a temporary folder laid out like
/// `StudioFiles` and moved into the capture bundle afterwards.
///
/// Nothing here may break the plain recording: a part that fails is simply missing, and
/// unusable studio data is dropped silently.
final class StudioRecording {
    /// Temporary folder (name starting with the recordings' temporary prefix, so a crash
    /// leftover is cleaned up at the next launch).
    let folder: URL
    private let target: RecordingTarget
    private let events: RecordingEventRecorder
    /// Only when "Show keystrokes" is on and Input Monitoring is allowed.
    private var keystrokes: KeystrokeRecorder?
    private var screen: ScreenRecorder?
    private var camera: (result: CameraRecorder.Result, deviceName: String?)?
    private var cameraMirrored = false
    private var isStopped = false

    private var screenURL: URL { folder.appendingPathComponent(StudioFiles.screen) }
    private var cameraURL: URL { folder.appendingPathComponent(StudioFiles.camera) }

    init?(target: RecordingTarget, folder: URL) {
        let cursors = folder.appendingPathComponent(StudioFiles.cursors, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: cursors, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        self.folder = folder
        self.target = target
        events = RecordingEventRecorder(target: target, cursorsFolder: cursors)
    }

    /// Starts the events, the camera file (when the bubble is live) and the clean stream.
    /// `options` are the plain recording's; never throws.
    func start(options: RecordingOptions) async {
        // Already given up: starting now would leave the monitors and the event tap running.
        guard !isStopped else { return }
        events.start()
        if Preferences.shared.recordShowKeys { startKeystrokes() }
        let bubble = CameraBubble.shared
        if bubble.startRecording(to: cameraURL, codec: options.codec) {
            cameraMirrored = Preferences.shared.cameraMirror
        }
        let recorder = ScreenRecorder(outputURL: screenURL)
        // An interruption of the clean stream alone is ignored: the plain recording decides.
        do {
            try await recorder.start(target, options: options.studio)
            screen = recorder
        } catch {
            screen = nil
        }
        // Stopped (plain recording failed, quit) while the stream was starting.
        if isStopped { await screen?.stop() }
    }

    /// Stops every track; safe to call more than once.
    func stop() async {
        guard !isStopped else { return }
        isStopped = true
        events.stop()
        keystrokes?.stop()
        async let camera = CameraBubble.shared.stopRecording()
        await screen?.stop()
        self.camera = await camera
    }

    /// Checks the tracks and writes `events.json`. Returns the folder, ready to be moved
    /// into the bundle, or `nil` (folder deleted) when the clean copy is unusable.
    /// `plainStart`: host time of the plain video's first frame.
    func finalize(plainStart: Double?) async -> URL? {
        await stop()
        guard let origin = screen?.firstFrameTime, let pixelSize = await Self.videoSize(of: screenURL) else {
            discard()
            return nil
        }
        var recorded = events.events(origin: origin, pixelSize: pixelSize)
        recorded.keys = keystrokes?.keys(origin: origin) ?? []
        recorded.audioOffset = plainStart.map { $0 - origin } ?? 0
        if let camera, await Self.videoSize(of: camera.result.url) != nil {
            recorded.camera = RecordingEvents.CameraTrack(
                offset: camera.result.firstFrameTime - origin,
                pixelSize: camera.result.pixelSize,
                mirrored: cameraMirrored,
                deviceName: camera.deviceName
            )
        } else {
            try? FileManager.default.removeItem(at: cameraURL)
        }
        do {
            try recorded.write(to: folder.appendingPathComponent(StudioFiles.events))
        } catch {
            discard()
            return nil
        }
        return folder
    }

    /// Drops everything (the plain recording failed or was given up). Stops the tracks
    /// first if needed; the folder is gone once moved into a bundle, so this is harmless.
    func discard() {
        events.stop()
        keystrokes?.stop()
        if !isStopped {
            isStopped = true
            let screen = screen
            let folder = folder
            Task {
                async let camera = CameraBubble.shared.stopRecording()
                await screen?.stop()
                _ = await camera
                try? FileManager.default.removeItem(at: folder)
            }
            return
        }
        try? FileManager.default.removeItem(at: folder)
    }

    /// Listens to the keyboard, or records without keys and says where to allow it.
    private func startKeystrokes() {
        let recorder = KeystrokeRecorder()
        if KeystrokeRecorder.requestAccess(), recorder.start() {
            keystrokes = recorder
            return
        }
        HUD.shared.show(
            symbol: "keyboard", title: "Recording without keystrokes",
            detail: String(localized: "Allow Shooot in System Settings › Privacy & Security › Input Monitoring."), duration: 4
        )
    }

    /// Pixel size of a readable video file with at least one frame, else `nil`.
    private static func videoSize(of url: URL) async -> CGSize? {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 0,
              let track = try? await asset.loadTracks(withMediaType: .video).first,
              let size = try? await track.load(.naturalSize), size.width > 0, size.height > 0
        else { return nil }
        return size
    }
}
