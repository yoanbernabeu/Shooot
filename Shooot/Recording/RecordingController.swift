import AppKit
import AVFoundation
import Carbon.HIToolbox

/// Orchestrates a screen recording: countdown, capture, indicator, GIF encoding,
/// then the same output as captures (history, folder, clipboard, thumbnail).
@Observable
final class RecordingController {
    static let shared = RecordingController()

    enum Phase: Equatable {
        case idle, countdown, starting, recording, finishing, encoding
    }

    private(set) var phase: Phase = .idle
    /// Whole seconds recorded so far (menu readout).
    private(set) var elapsedSeconds = 0

    var isRecording: Bool { phase == .recording }

    @ObservationIgnored private var recorder: ScreenRecorder?
    @ObservationIgnored private var target: RecordingTarget?
    @ObservationIgnored private var format: RecordingFormat = .mp4
    @ObservationIgnored private var appName: String?
    @ObservationIgnored private var windowTitle: String?
    @ObservationIgnored private var startDate: Date?
    @ObservationIgnored private var statusItem: RecordingStatusItem?
    @ObservationIgnored private var framePanel: RecordingFramePanel?
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var escapeHotkey: HotkeyCenter?
    @ObservationIgnored private var screenObserver: NSObjectProtocol?
    /// Why the recording stopped on its own, shown once it is saved.
    @ObservationIgnored private var interruption: String?
    /// Called once the controller is idle again (quit during a recording).
    @ObservationIgnored private var whenIdle: [() -> Void] = []

    private init() {}

    // MARK: - Commands

    /// Shortcut or menu: opens the selection, or stops the current recording.
    func toggle(_ format: RecordingFormat) {
        switch phase {
        case .idle: CaptureController.shared.selectForRecording(format)
        case .countdown: cancelCountdown()
        case .recording: stop()
        case .starting, .finishing, .encoding:
            HUD.shared.show(symbol: "record.circle", title: "Finishing the recording…")
        }
    }

    /// Starts recording what was selected, after the countdown if enabled.
    func begin(_ target: RecordingTarget, format: RecordingFormat) {
        guard phase == .idle else { return }
        self.target = target
        self.format = format
        interruption = nil
        switch target {
        case let .window(info, _):
            appName = info.appName
            windowTitle = info.window.title
        case .area, .screen:
            // Selection panels don't activate Shooot: the frontmost app is the user's.
            let front = NSWorkspace.shared.frontmostApplication
            appName = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front?.localizedName
            windowTitle = nil
        }
        if case let .area(rect, _) = target {
            let panel = RecordingFramePanel(area: rect)
            panel.orderFrontRegardless()
            framePanel = panel
        }

        guard Preferences.shared.recordCountdown else { return startRecording() }
        phase = .countdown
        // Escape cancels the countdown, whatever app is in front.
        let hotkey = HotkeyCenter()
        hotkey.register(keyCode: UInt32(kVK_Escape), modifiers: 0) { [weak self] in self?.cancelCountdown() }
        escapeHotkey = hotkey
        HUD.shared.countdown(from: 3) { [weak self] completed in
            guard let self, phase == .countdown else { return }
            escapeHotkey = nil
            if completed { startRecording() } else { reset() }
        }
    }

    private func cancelCountdown() {
        guard phase == .countdown else { return }
        // Hiding the countdown calls its completion with `false`.
        HUD.shared.hide()
    }

    /// Stops and saves. Safe to call more than once.
    func stop() {
        guard phase == .recording, let recorder else { return }
        phase = .finishing
        tickTask?.cancel()
        statusItem?.showProcessing(progress: nil)
        stopWatching()
        Task {
            await recorder.stop()
            await finish(recorder)
        }
    }

    /// Quit requested: stops and saves the recording in progress, then calls `done`.
    /// Returns `false` when there is nothing to wait for.
    func finishBeforeQuit(_ done: @escaping () -> Void) -> Bool {
        switch phase {
        case .idle, .starting:
            return false
        case .countdown:
            cancelCountdown()
            return false
        case .recording, .finishing, .encoding:
            whenIdle.append {
                // Lets the library finish writing the thumbnail.
                Task {
                    try? await Task.sleep(for: .milliseconds(600))
                    done()
                }
            }
            stop()
            return true
        }
    }

    // MARK: - Recording

    private func startRecording() {
        guard let target else { return reset() }
        phase = .starting
        let preferences = Preferences.shared
        let isGIF = format == .gif
        let microphoneAllowed = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let options = RecordingOptions(
            // GIF: sampled down to 15 fps afterwards; audio is pointless.
            frameRate: isGIF ? 30 : preferences.recordFrameRate,
            codec: isGIF ? .h264 : preferences.recordCodec,
            showsCursor: preferences.recordShowCursor,
            showsClicks: preferences.recordShowClicks,
            systemAudio: !isGIF && preferences.recordSystemAudio,
            microphone: !isGIF && preferences.recordMicrophone && microphoneAllowed
        )
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Shooot Recording \(UUID().uuidString).mp4")
        let recorder = ScreenRecorder(outputURL: url)
        recorder.onUnexpectedStop = { [weak self] error in
            self?.interrupt(error.map { $0.localizedDescription } ?? String(localized: "The window was closed."))
        }
        self.recorder = recorder

        Task { [weak self] in
            do {
                try await recorder.start(target, options: options)
            } catch {
                try? FileManager.default.removeItem(at: url)
                self?.reset()
                self?.presentFailure(error)
                return
            }
            guard let self else { return }
            phase = .recording
            startDate = .now
            elapsedSeconds = 0
            statusItem = RecordingStatusItem { [weak self] in self?.stop() }
            startWatching()
        }
    }

    /// The recording stopped on its own: save what was recorded and say why.
    private func interrupt(_ reason: String) {
        guard phase == .recording else { return }
        interruption = reason
        stop()
    }

    private func startWatching() {
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, phase == .recording else { return }
                let elapsed = startDate.map { Date.now.timeIntervalSince($0) } ?? 0
                statusItem?.update(elapsed: elapsed)
                if Int(elapsed) != elapsedSeconds { elapsedSeconds = Int(elapsed) }
                // Window closed during the recording: ScreenCaptureKit doesn't always say so.
                if case let .window(info, _) = target, !Self.windowExists(info.window.windowID) {
                    return interrupt(String(localized: "The window was closed."))
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let displayID = self.target?.screen.displayID else { return }
                if !NSScreen.screens.contains(where: { $0.displayID == displayID }) {
                    self.interrupt(String(localized: "The display was disconnected."))
                }
            }
        }
    }

    private func stopWatching() {
        tickTask?.cancel()
        tickTask = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        framePanel?.orderOut(nil)
        framePanel = nil
    }

    private static func windowExists(_ id: CGWindowID) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]] ?? []
        return !list.isEmpty
    }

    // MARK: - Saving

    private func finish(_ recorder: ScreenRecorder) async {
        let videoURL = recorder.outputURL
        let asset = AVURLAsset(url: videoURL)
        let duration = (try? await asset.load(.duration).seconds) ?? 0
        let frame = await Self.firstFrame(of: asset)
        // Nothing usable on disk (stopped before the first frame, disk full…).
        guard duration.isFinite, duration > 0, let frame, let target else {
            try? FileManager.default.removeItem(at: videoURL)
            let detail = recorder.failure?.localizedDescription ?? interruption
            reset()
            HUD.shared.show(symbol: "exclamationmark.triangle", title: "Couldn't save the recording", detail: detail)
            return
        }

        var media = videoURL
        var format = format
        if format == .gif {
            phase = .encoding
            statusItem?.showProcessing(progress: 0)
            let gifURL = videoURL.deletingPathExtension().appendingPathExtension("gif")
            let maxWidth = Preferences.shared.gifSize.rawValue
            let encoding = Task.detached(priority: .userInitiated) {
                try await GIFEncoder.encode(video: videoURL, to: gifURL, maxWidth: maxWidth) { progress in
                    Task { @MainActor in RecordingController.shared.statusItem?.showProcessing(progress: progress) }
                }
            }
            do {
                try await encoding.value
                try? FileManager.default.removeItem(at: videoURL)
                media = gifURL
            } catch {
                // Keep the video rather than lose the recording.
                format = .mp4
                HUD.shared.show(symbol: "exclamationmark.triangle", title: "Couldn't create the GIF", detail: String(localized: "The recording was kept as a video."))
            }
        }

        deliver(media: media, format: format, duration: duration, frame: frame, target: target)
        reset()
        if let interruption {
            HUD.shared.show(symbol: "stop.circle", title: "Recording stopped", detail: interruption, duration: 4)
        }
    }

    private func deliver(media: URL, format: RecordingFormat, duration: Double, frame: CGImage, target: RecordingTarget) {
        let preferences = Preferences.shared
        var exportURL: URL?
        if preferences.saveToFolder {
            let destination = CaptureOutput.recordingURL(format: format, kind: target.kind, app: appName, window: windowTitle)
            do {
                // APFS: a clone, no extra disk space until one of the copies changes.
                try FileManager.default.copyItem(at: media, to: destination)
                exportURL = destination
            } catch {
                HUD.shared.show(symbol: "exclamationmark.triangle", title: "Couldn't save the recording", detail: error.localizedDescription)
            }
        }

        let scale = max(1, CGFloat(frame.width) / max(1, recordedPoints(target).width))
        let info = RecordingInfo(format: format, duration: duration, fileName: "recording.\(format.fileExtension)")
        let id: UUID
        do {
            id = try CaptureStore.shared.addRecording(media: media, info: info, firstFrame: frame, scale: scale, kind: target.kind, exportURL: exportURL)
        } catch {
            try? FileManager.default.removeItem(at: media)
            if exportURL == nil {
                HUD.shared.show(symbol: "exclamationmark.triangle", title: "Couldn't save the recording", detail: error.localizedDescription)
            }
            return
        }

        if preferences.copyToClipboard, let url = exportURL ?? CaptureStore.shared.mediaURL(id) {
            RecordingFiles.copy(url)
        }
        let result = CaptureResult(image: frame, scale: scale, screen: target.screen, kind: target.kind, appName: appName, windowTitle: windowTitle)
        if preferences.showOverlay {
            CaptureController.shared.showRecording(result, fileURL: exportURL, projectID: id, recording: info)
        } else if !preferences.copyToClipboard && !preferences.saveToFolder {
            HUD.shared.show(symbol: "clock.arrow.circlepath", title: "Saved to history")
        }
    }

    /// Size of the recorded content, in points.
    private func recordedPoints(_ target: RecordingTarget) -> CGSize {
        switch target {
        case let .area(rect, _): rect.size
        case let .window(info, _): info.frame.size
        case let .screen(screen): screen.frame.size
        }
    }

    private static func firstFrame(of asset: AVURLAsset) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        return try? await generator.image(at: .zero).image
    }

    private func reset() {
        stopWatching()
        escapeHotkey = nil
        statusItem = nil
        recorder = nil
        target = nil
        startDate = nil
        elapsedSeconds = 0
        phase = .idle
        let callbacks = whenIdle
        whenIdle.removeAll()
        callbacks.forEach { $0() }
    }

    private func presentFailure(_ error: Error) {
        let alert = NSAlert(error: error)
        alert.messageText = String(localized: "Recording failed")
        NSApp.activate()
        alert.runModal()
    }
}

/// Recordings are shared as files: pasteboard and drag carry the file itself.
enum RecordingFiles {
    static func copy(_ url: URL) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([url as NSURL])
    }

    static func copy(_ urls: [URL]) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(urls.map { $0 as NSURL })
    }

    /// Duration readout with the format: "0:12 · GIF".
    static func badge(_ info: RecordingInfo) -> String {
        RecordingMath.formatElapsed(info.duration.rounded(.up)) + " · " + (info.format == .gif ? "GIF" : "MP4")
    }
}
