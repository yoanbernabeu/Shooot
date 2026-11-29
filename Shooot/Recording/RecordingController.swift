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

    /// Prefix of the temporary video files (cleaned up at launch).
    private static let temporaryPrefix = "Shooot Recording "

    @ObservationIgnored private var recorder: ScreenRecorder?
    /// The Video studio's tracks (videos only, when "Prepare recordings for the Video studio" is on).
    @ObservationIgnored private var studio: StudioRecording?
    @ObservationIgnored private var target: RecordingTarget?
    @ObservationIgnored private var format: RecordingFormat = .mp4
    @ObservationIgnored private var appName: String?
    @ObservationIgnored private var windowTitle: String?
    @ObservationIgnored private var startDate: Date?
    @ObservationIgnored private var statusItem: RecordingStatusItem?
    @ObservationIgnored private var framePanel: RecordingFramePanel?
    @ObservationIgnored private var clickHighlighter: ClickHighlighter?
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var encodeTask: Task<Void, Error>?
    @ObservationIgnored private var escapeHotkey: HotkeyCenter?
    @ObservationIgnored private var screenObserver: NSObjectProtocol?
    /// Why the recording stopped on its own, shown once it is saved.
    @ObservationIgnored private var interruption: String?
    /// Stop asked while ScreenCaptureKit was still starting: stops as soon as it runs.
    @ObservationIgnored private var stopRequested = false
    /// Quitting: no GIF encoding, no alerts, only save what was recorded.
    @ObservationIgnored private var quitting = false
    /// Called once the controller is idle again (quit during a recording).
    @ObservationIgnored private var whenIdle: [() -> Void] = []

    private init() {}

    // MARK: - Commands

    /// Shortcut or menu: opens the selection, or stops the current recording.
    func toggle(_ format: RecordingFormat) {
        switch phase {
        case .idle: CaptureController.shared.selectForRecording(format)
        case .countdown: cancelCountdown()
        // Pressed again before the first frame: stop right after it starts.
        case .starting: stopRequested = true
        case .recording: stop()
        case .finishing, .encoding:
            HUD.shared.show(symbol: "record.circle", title: "Finishing the recording…")
        }
    }

    /// Starts recording what was selected, after the countdown if enabled.
    func begin(_ target: RecordingTarget, format: RecordingFormat) {
        guard phase == .idle else { return }
        self.target = target
        self.format = format
        interruption = nil
        stopRequested = false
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
        // The camera bubble moves to its corner of what is recorded, for framing during
        // the countdown. GIFs have no camera.
        if format == .mp4 {
            CameraBubble.shared.attach(to: target)
        } else {
            CameraBubble.shared.hide()
        }

        guard Preferences.shared.recordCountdown else { return startRecording() }
        phase = .countdown
        // Escape cancels the countdown, whatever app is in front.
        let hotkey = HotkeyCenter()
        hotkey.register(keyCode: UInt32(kVK_Escape), modifiers: 0) { [weak self] in self?.cancelCountdown() }
        escapeHotkey = hotkey
        HUD.shared.countdown(from: 3) { [weak self] completed in
            // Cancelled meanwhile (Escape, shortcut, quit): the phase is no longer `.countdown`.
            guard let self, phase == .countdown else { return }
            escapeHotkey = nil
            if completed { startRecording() } else { reset() }
        }
    }

    private func cancelCountdown() {
        guard phase == .countdown else { return }
        HUD.shared.cancelCountdown()
        // Back to idle right away: even a countdown about to complete can't start any more.
        reset()
    }

    /// Stops and saves. Safe to call more than once.
    func stop() {
        guard phase == .recording, let recorder else { return }
        phase = .finishing
        tickTask?.cancel()
        statusItem?.showProcessing(progress: nil)
        stopWatching()
        let studio = studio
        Task {
            // Both streams stop together. Unconfirmed (ScreenCaptureKit never closed the
            // file): read back like any other, and kept as is if it can't be read.
            async let studioStopped: Void = Self.stop(studio)
            await recorder.stop()
            await studioStopped
            // The camera file is closed: the bubble can go now rather than after saving.
            CameraBubble.shared.hide()
            await finish(recorder)
        }
    }

    /// Quit requested: stops and saves the recording in progress, then calls `done`.
    /// A GIF being encoded is abandoned and the video kept. Returns `false` when there is
    /// nothing to wait for.
    func finishBeforeQuit(_ done: @escaping () -> Void) -> Bool {
        switch phase {
        case .idle:
            return false
        case .countdown:
            cancelCountdown()
            return false
        case .starting, .recording, .finishing, .encoding:
            quitting = true
            whenIdle.append {
                Task {
                    // The thumbnail and the project must be on disk before the app goes.
                    await CaptureStore.shared.waitForPendingWrites()
                    done()
                }
            }
            switch phase {
            case .starting: stopRequested = true
            case .recording: stop()
            case .encoding: encodeTask?.cancel()
            default: break
            }
            return true
        }
    }

    private static func stop(_ studio: StudioRecording?) async {
        await studio?.stop()
    }

    /// Removes temporary videos (and studio folders) left by a crash (unreadable without
    /// their final index).
    static func removeStaleTemporaryFiles() {
        let folder = FileManager.default.temporaryDirectory
        let temporaryPrefix = temporaryPrefix
        Task.detached(priority: .utility) {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.lastPathComponent.hasPrefix(temporaryPrefix) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    // MARK: - Recording

    private func startRecording() {
        guard let target else { return reset() }
        phase = .starting
        let preferences = Preferences.shared
        let isGIF = format == .gif
        let name = "\(Self.temporaryPrefix)\(UUID().uuidString)"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).mp4")
        let recorder = ScreenRecorder(outputURL: url)
        recorder.onUnexpectedStop = { [weak self] interruption in self?.handle(interruption) }
        self.recorder = recorder
        // Click rings: drawn by Shooot over the display, so they show clearly in the video.
        // Window recordings capture the window alone: the native click effect is used there.
        var highlighter: ClickHighlighter?
        if preferences.recordShowClicks {
            if case .window = target {} else {
                highlighter = ClickHighlighter(screen: target.screen)
                highlighter?.show()
            }
        }
        clickHighlighter = highlighter
        let studio = !isGIF && preferences.recordStudioData
            ? StudioRecording(target: target, folder: FileManager.default.temporaryDirectory.appendingPathComponent("\(name) studio", isDirectory: true))
            : nil
        self.studio = studio

        Task { [weak self] in
            let microphone = !isGIF && preferences.recordMicrophone ? await Self.microphoneAccess() : false
            if !isGIF { Self.checkCamera() }
            let options = RecordingOptions(
                // GIF: sampled down to 15 fps afterwards; audio is pointless.
                frameRate: isGIF ? 30 : preferences.recordFrameRate,
                codec: isGIF ? .h264 : preferences.recordCodec,
                showsCursor: preferences.recordShowCursor,
                showsClicks: preferences.recordShowClicks,
                systemAudio: !isGIF && preferences.recordSystemAudio,
                microphone: microphone,
                microphoneID: microphone ? AudioInputs.resolvedID(preferred: preferences.recordMicrophoneID) : nil,
                clickOverlayWindowID: highlighter?.windowID,
                cameraBubbleWindowID: isGIF ? nil : CameraBubble.shared.windowID
            )
            // The clean copy starts alongside, so both files begin as close as possible.
            let studioStart = Task { await studio?.start(options: options) }
            do {
                try await recorder.start(target, options: options)
                await studioStart.value
            } catch {
                try? FileManager.default.removeItem(at: url)
                await studioStart.value
                studio?.discard()
                guard let self else { return }
                let quitting = quitting
                reset()
                if !quitting { presentFailure(error) }
                return
            }
            guard let self else { return }
            phase = .recording
            startDate = .now
            elapsedSeconds = 0
            statusItem = RecordingStatusItem { [weak self] in self?.stop() }
            clickHighlighter?.start()
            startWatching()
            // Asked to stop, or the stream already died, while it was starting.
            if stopRequested {
                stop()
            } else if let early = recorder.interruption {
                handle(early)
            }
        }
    }

    /// Camera turned on but unusable: the video is recorded without it, and the HUD says why.
    private static func checkCamera() {
        guard Preferences.shared.recordCamera, !CameraBubble.shared.isLive else { return }
        if CameraDevices.isAuthorized {
            HUD.shared.show(symbol: "video.slash", title: "Recording without camera", detail: String(localized: "No camera is available."), duration: 4)
        } else {
            CameraDevices.showDeniedHUD(recording: true)
        }
    }

    /// Microphone allowed? Asks the first time; otherwise records without it and says so.
    private static func microphoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            if await AVCaptureDevice.requestAccess(for: .audio) { return true }
        default:
            break
        }
        HUD.shared.show(
            symbol: "mic.slash", title: "Recording without microphone",
            detail: String(localized: "Allow Shooot in System Settings › Privacy & Security › Microphone."), duration: 4
        )
        return false
    }

    private func handle(_ interruption: ScreenRecorder.Interruption) {
        switch interruption {
        case let .failed(error), let .stopped(error):
            interrupt(error.localizedDescription)
        case .inactive:
            // Also sent for a minimised or hidden window: only a window that is really gone stops it.
            if case let .window(info, _) = target, !Self.windowExists(info.window.windowID) {
                interrupt(String(localized: "The window was closed."))
            }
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
        clickHighlighter?.stop()
        clickHighlighter = nil
    }

    /// Minimised windows stay in the list; closed ones leave it.
    private static func windowExists(_ id: CGWindowID) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]] ?? []
        return !list.isEmpty
    }

    // MARK: - Saving

    /// Message shown once everything is done: several problems become one HUD.
    private struct Notice {
        var symbol: String
        var title: LocalizedStringResource
        var detail: String?
        var action: HUD.Action?
        /// Higher wins the title when several notices are combined.
        var priority: Int
    }

    private func finish(_ recorder: ScreenRecorder) async {
        var notices: [Notice] = []
        if let interruption {
            notices.append(Notice(symbol: "stop.circle", title: "Recording stopped", detail: interruption, priority: 1))
        }
        let videoURL = recorder.outputURL
        let asset = AVURLAsset(url: videoURL)
        let duration = (try? await asset.load(.duration).seconds) ?? 0
        let frame = await Self.firstFrame(of: asset)

        guard duration.isFinite, duration > 0, let frame, let target else {
            // Never thrown away: whatever reached the disk goes to the captures folder.
            // Studio data without a usable video is pointless.
            studio?.discard()
            notices.append(await keepUnreadable(videoURL, recorder: recorder))
            reset()
            present(notices)
            return
        }

        var media = videoURL
        var format = format
        if format == .gif && !quitting {
            phase = .encoding
            statusItem?.showProcessing(progress: 0)
            let gifURL = videoURL.deletingPathExtension().appendingPathExtension("gif")
            let maxWidth = Preferences.shared.gifSize.rawValue
            let encoding = Task.detached(priority: .userInitiated) {
                try await GIFEncoder.encode(video: videoURL, to: gifURL, maxWidth: maxWidth) { progress in
                    Task { @MainActor in RecordingController.shared.statusItem?.showProcessing(progress: progress) }
                }
            }
            encodeTask = encoding
            do {
                try await encoding.value
                try? FileManager.default.removeItem(at: videoURL)
                media = gifURL
            } catch {
                // Keep the video rather than lose the recording.
                format = .mp4
                if !quitting {
                    notices.append(Notice(
                        symbol: "exclamationmark.triangle", title: "Couldn't create the GIF",
                        detail: String(localized: "The recording was kept as a video."), priority: 2
                    ))
                }
            }
            encodeTask = nil
        } else if format == .gif {
            format = .mp4
        }

        // Unusable studio data is dropped silently: the plain video is what counts.
        let studioFolder = format == .mp4 ? await studio?.finalize(plainStart: recorder.firstFrameTime) : nil
        notices += await deliver(media: media, format: format, duration: duration, frame: frame, target: target, studio: studioFolder)
        reset()
        present(notices)
    }

    /// The file can't be read back (stopped before the first frame, interrupted write…):
    /// moved to the captures folder if it holds anything, so nothing recorded is lost.
    private func keepUnreadable(_ url: URL, recorder: ScreenRecorder) async -> Notice {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        let failure = recorder.failure?.localizedDescription
        guard size > 0 else {
            // Nothing was written at all.
            try? FileManager.default.removeItem(at: url)
            return Notice(symbol: "exclamationmark.triangle", title: "Couldn't save the recording", detail: failure, priority: 3)
        }
        let destination = CaptureOutput.recordingURL(format: .mp4, kind: target?.kind ?? .screen, app: appName, window: windowTitle)
        do {
            try await Task.detached { try FileManager.default.moveItem(at: url, to: destination) }.value
        } catch {
            return Notice(
                symbol: "exclamationmark.triangle", title: "Couldn't save the recording",
                detail: String(localized: "It's still in \(url.deletingLastPathComponent().path)."), priority: 3
            )
        }
        return Notice(
            symbol: "exclamationmark.triangle", title: "The recording may be incomplete",
            detail: [String(localized: "Saved to \(CaptureOutput.friendlyPath(destination.deletingLastPathComponent()))."), failure]
                .compactMap { $0 }.joined(separator: " "),
            action: HUD.Action(title: "Show") { NSWorkspace.shared.activateFileViewerSelecting([destination]) },
            priority: 3
        )
    }

    private func deliver(media: URL, format: RecordingFormat, duration: Double, frame: CGImage, target: RecordingTarget, studio: URL?) async -> [Notice] {
        let preferences = Preferences.shared
        var notices: [Notice] = []
        var exportURL: URL?
        if preferences.saveToFolder {
            let destination = CaptureOutput.recordingURL(format: format, kind: target.kind, app: appName, window: windowTitle)
            do {
                // Off the main thread: on an external or network drive this is a real copy
                // (on APFS, a clone that costs no disk space).
                try await Task.detached { try FileManager.default.copyItem(at: media, to: destination) }.value
                exportURL = destination
            } catch {
                notices.append(Notice(symbol: "exclamationmark.triangle", title: "Couldn't save the recording", detail: error.localizedDescription, priority: 3))
            }
        }

        let scale = max(1, CGFloat(frame.width) / max(1, target.pointSize.width))
        var info = RecordingInfo(format: format, duration: duration, fileName: "recording.\(format.fileExtension)")
        let id: UUID
        do {
            id = try CaptureStore.shared.addRecording(
                media: media, info: info, firstFrame: frame, scale: scale, kind: target.kind, exportURL: exportURL, studio: studio
            )
            info = CaptureStore.shared.project(id)?.recording ?? info
        } catch {
            if let exportURL {
                // The copy in the folder is the recording now.
                try? FileManager.default.removeItem(at: media)
                notices.append(Notice(
                    symbol: "exclamationmark.triangle", title: "Couldn't add the recording to the history",
                    detail: error.localizedDescription,
                    action: HUD.Action(title: "Show") { NSWorkspace.shared.activateFileViewerSelecting([exportURL]) }, priority: 3
                ))
            } else {
                notices.append(Notice(symbol: "exclamationmark.triangle", title: "Couldn't save the recording", detail: error.localizedDescription, priority: 3))
            }
            return notices
        }

        if preferences.copyToClipboard, let url = exportURL ?? CaptureStore.shared.mediaURL(id) {
            RecordingFiles.copy(url)
        }
        let result = CaptureResult(image: frame, scale: scale, screen: target.screen, kind: target.kind, appName: appName, windowTitle: windowTitle)
        if preferences.showOverlay {
            CaptureController.shared.showRecording(result, fileURL: exportURL, projectID: id, recording: info)
        } else if !preferences.copyToClipboard && !preferences.saveToFolder {
            notices.append(Notice(symbol: "clock.arrow.circlepath", title: "Saved to history", priority: 0))
        }
        // Not while quitting: the app is about to go.
        if !quitting, StudioController.opensAfterRecording, StudioController.canOpen(id) {
            StudioController.shared.open(projectID: id)
        }
        return notices
    }

    /// One HUD for everything: the most important title, every detail.
    private func present(_ notices: [Notice]) {
        guard let main = notices.max(by: { $0.priority < $1.priority }) else { return }
        let details = notices.sorted { $0.priority > $1.priority }.compactMap(\.detail).filter { !$0.isEmpty }
        let action = main.action ?? notices.first(where: { $0.action != nil })?.action
        HUD.shared.show(
            symbol: main.symbol, title: main.title,
            detail: details.isEmpty ? nil : details.joined(separator: " "),
            action: action, duration: notices.count > 1 || action != nil ? 6 : 4
        )
    }

    private static func firstFrame(of asset: AVURLAsset) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        return try? await generator.image(at: .zero).image
    }

    private func reset() {
        // Already moved into the library, or never started: then this only cleans up.
        studio?.discard()
        studio = nil
        CameraBubble.shared.hide()
        stopWatching()
        escapeHotkey = nil
        statusItem = nil
        recorder = nil
        target = nil
        startDate = nil
        encodeTask = nil
        stopRequested = false
        quitting = false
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
