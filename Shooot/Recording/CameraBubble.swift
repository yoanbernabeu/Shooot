import AppKit
import AVFoundation

/// The camera during a video recording: the live bubble for framing, and the camera file
/// for the Video studio, both fed by one `CameraRecorder`.
///
/// The bubble is shown while the viewfinder is open in video mode with the camera on,
/// then during the countdown and the recording. It is baked into the plain video
/// (`RecordingOptions.cameraBubbleWindowID`), and left out of the studio's clean copy,
/// which gets the camera on its own track instead.
final class CameraBubble {
    static let shared = CameraBubble()

    private let camera = CameraRecorder()
    private var panel: CameraBubblePanel?
    /// The viewfinder or a recording wants the bubble.
    private var isWanted = false
    /// What the bubble is placed in: the screen while choosing, then what is recorded.
    private var reference: CGRect = .zero
    /// Where the bubble may go when it is placed (the display of `reference`).
    private var bounds: CGRect = .zero
    /// Position relative to the recorded content, kept for the app's session.
    private var anchor = CameraBubbleAnchor.standard
    private var hint: String?
    /// Camera running (or starting) in the session, and its name.
    private var deviceID: String?
    private var deviceName: String?
    private var isSessionRunning = false
    private var disconnectObserver: NSObjectProtocol?
    private var isRecording = false

    private init() {
        disconnectObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let id = (notification.object as? AVCaptureDevice)?.uniqueID
            MainActor.assumeIsolated { self?.deviceDisconnected(id) }
        }
    }

    /// Window to keep in the plain video; `nil` when the bubble isn't on screen.
    var windowID: CGWindowID? {
        guard let panel, panel.isVisible else { return nil }
        return CGWindowID(panel.windowNumber)
    }

    /// A camera is running (or starting) for the bubble.
    var isLive: Bool { isWanted && deviceID != nil }

    // MARK: - Viewfinder and recording

    /// The viewfinder opened (or switched to video) on `screen`.
    func showInViewfinder(on screen: NSScreen) {
        isWanted = true
        reference = screen.visibleFrame
        bounds = screen.frame
        hint = Preferences.shared.recordStudioData
            ? String(localized: "Drag to move. Kept on its own track, editable in the studio.")
            : String(localized: "Drag to move.")
        update()
        placePanel()
    }

    /// Countdown and recording: the bubble goes to its corner of what is recorded.
    func attach(to target: RecordingTarget) {
        guard isWanted else { return }
        bounds = target.screen.frame
        reference = switch target {
        case let .area(rect, screen): rect.intersection(screen.frame)
        case let .window(info, _): info.frame
        case let .screen(screen): screen.frame
        }
        hint = nil
        panel?.setHint(nil)
        placePanel()
    }

    /// Shows, updates or hides the bubble after a change of the camera options.
    func update() {
        guard isWanted else { return }
        let preferences = Preferences.shared
        guard preferences.recordCamera, CameraDevices.isAuthorized, let device = CameraDevices.resolved(preferred: preferences.recordCameraID) else {
            return stopCamera()
        }
        let panel = panel ?? makePanel()
        panel.apply(shape: preferences.cameraShape, side: preferences.cameraSize.side, mirrored: preferences.cameraMirror)
        if device.uniqueID != deviceID {
            deviceID = device.uniqueID
            deviceName = device.localizedName
            start(device.uniqueID)
        }
        if !panel.isVisible {
            placePanel()
            panel.orderFrontRegardless()
        }
        panel.setHint(hint)
        placePanel()
    }

    /// Viewfinder closed, recording over: the bubble goes away and the camera stops.
    /// A camera file still being written here was never finished by `stopRecording()`
    /// (the recording failed or was given up): it is dropped rather than left growing.
    func hide() {
        isWanted = false
        if isRecording {
            isRecording = false
            camera.cancelRecording()
        }
        stopCamera()
    }

    // MARK: - Camera file

    /// Starts writing the camera to `url`. `false` when there's no camera to record.
    func startRecording(to url: URL, codec: VideoCodec) -> Bool {
        guard isLive else { return false }
        camera.beginRecording(to: url, codec: codec)
        isRecording = true
        return true
    }

    /// Finishes the camera file; the bubble stays until `hide()`.
    func stopRecording() async -> (result: CameraRecorder.Result, deviceName: String?)? {
        guard isRecording else { return nil }
        isRecording = false
        let name = deviceName
        guard let result = await camera.endRecording() else { return nil }
        return (result, name)
    }

    // MARK: - Private

    private func makePanel() -> CameraBubblePanel {
        let panel = CameraBubblePanel(session: camera.session)
        panel.onMoved = { [weak self] frame in
            guard let self else { return }
            anchor = CameraBubbleAnchor.nearest(to: frame, in: reference)
        }
        self.panel = panel
        return panel
    }

    private func placePanel() {
        guard let panel else { return }
        let side = Preferences.shared.cameraSize.side
        panel.place(CameraMath.clamp(anchor.frame(side: side, in: reference), to: bounds))
    }

    private func start(_ id: String) {
        isSessionRunning = true
        Task { [weak self] in
            do {
                try await self?.camera.start(deviceID: id)
                guard let self else { return }
                // Stopped (or switched) while starting: `stopCamera()`'s stop may have run
                // before the session started, which would leave the camera on.
                guard deviceID == id else {
                    if !isSessionRunning { camera.stop() }
                    return
                }
                // The connection exists once the camera runs: mirroring can be applied.
                guard let panel else { return }
                let preferences = Preferences.shared
                panel.apply(shape: preferences.cameraShape, side: preferences.cameraSize.side, mirrored: preferences.cameraMirror)
            } catch {
                guard let self, deviceID == id else { return }
                stopCamera()
                HUD.shared.show(symbol: "video.slash", title: "Couldn't start the camera", detail: error.localizedDescription, duration: 4)
            }
        }
    }

    private func stopCamera() {
        panel?.orderOut(nil)
        deviceID = nil
        deviceName = nil
        guard isSessionRunning else { return }
        isSessionRunning = false
        // A file being written is finished by `stopRecording()`: stopping the session
        // only stops new frames.
        camera.stop()
    }

    /// The camera was unplugged (or the iPhone walked away): the bubble goes, a recording
    /// goes on without it, keeping the camera file up to that point.
    private func deviceDisconnected(_ id: String?) {
        guard isWanted, let id, id == deviceID else { return }
        let recording = isRecording
        let name = deviceName
        stopCamera()
        // The camera file recorded so far is kept, under the camera's name.
        if recording { deviceName = name }
        HUD.shared.show(
            symbol: "video.slash", title: "Camera disconnected",
            detail: recording ? String(localized: "The recording goes on without it.") : nil, duration: 4
        )
    }
}
