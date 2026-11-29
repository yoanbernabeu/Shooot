import AppKit

/// Outcome of a selection.
enum SelectionOutcome {
    /// Chosen area: cropped image + global rect (Cocoa) for "recapture last area".
    case area(CaptureResult, globalRect: CGRect)
    case window(WindowInfo, screen: NSScreen)
    case screen(DisplaySnapshot)
    case cancelled
}

/// A selection session: one frozen window per screen.
final class AreaSelectionSession {
    private let snapshot: CaptureSnapshot
    private(set) var purpose: SelectionPurpose
    private let initialMode: SelectionView.Mode
    private let allInOne: Bool
    private let completion: @MainActor (SelectionOutcome, SelectionPurpose) -> Void
    private var windows: [SelectionWindow] = []
    private var isFinished = false
    private var modeBar: ModeBarModel?
    /// Screen showing the bar, where the camera bubble waits while choosing.
    private var barScreen: NSScreen?

    init(
        snapshot: CaptureSnapshot,
        purpose: SelectionPurpose,
        mode: SelectionView.Mode,
        allInOne: Bool = false,
        completion: @escaping @MainActor (SelectionOutcome, SelectionPurpose) -> Void
    ) {
        self.snapshot = snapshot
        self.purpose = purpose
        self.initialMode = mode
        self.allInOne = allInOne
        self.completion = completion
    }

    func begin() {
        let mouse = NSEvent.mouseLocation

        for display in snapshot.displays {
            let window = SelectionWindow(display: display, windows: snapshot.windows, purpose: purpose, mode: initialMode)
            let view = window.selectionView
            view.onArea = { [weak self, weak view] rect in
                self?.finish(area: rect, in: display, exact: view?.capturedFromPreset ?? false)
            }
            view.onWindow = { [weak self] info in self?.finish(.window(info, screen: display.screen)) }
            view.onCancel = { [weak self] in self?.finish(.cancelled) }
            // The mode chosen on one screen applies to all.
            view.onModeChange = { [weak self] mode in
                self?.windows.forEach { $0.selectionView.setMode(mode) }
                // Space also toggles the all-in-one bar (in capture and recording modes only).
                if self?.purpose == .capture || self?.purpose.recordingFormat != nil {
                    self?.modeBar?.selected = mode == .window ? .window : .area
                }
            }
            windows.append(window)
        }

        for window in windows {
            window.orderFrontRegardless()
            let isUnderMouse = NSMouseInRect(mouse, window.frame, false)
            window.selectionView.setInitialMouse(isUnderMouse ? window.convertPoint(fromScreen: mouse) : nil)
            if isUnderMouse { window.makeKey() }
        }
        // Recording: always the bar, to pick area, window or screen and the format.
        if allInOne || purpose.recordingFormat != nil {
            let model = ModeBarModel()
            modeBar = model
            if let format = purpose.recordingFormat {
                model.modes = [.area, .window, .screen]
                model.format = format
                model.selected = initialMode == .window ? .window : .area
                model.onFormat = { [weak self] format in
                    guard let self else { return }
                    setPurpose(format == .gif ? .recordGIF : .recordVideo, mode: windows.first?.selectionView.mode ?? .area)
                    showCameraBubble()
                }
            }
            model.onSelect = { [weak self] mode in self?.apply(mode) }
            let host = windows.first { NSMouseInRect(mouse, $0.frame, false) } ?? windows.first
            for window in windows { window.selectionView.showModeBar(model, visible: window === host) }
            barScreen = host?.screen
            showCameraBubble()
        }
        if !windows.contains(where: \.isKeyWindow) { windows.first?.makeKey() }
        (initialMode == .window ? NSCursor.pointingHand : NSCursor.crosshair).set()
    }

    /// Live camera bubble, for videos only, while choosing what to record.
    private func showCameraBubble() {
        guard purpose == .recordVideo, let screen = barScreen ?? windows.first?.screen else {
            return CameraBubble.shared.hide()
        }
        CameraBubble.shared.showInViewfinder(on: screen)
    }

    /// Mode chosen in the all-in-one bar.
    private func apply(_ mode: AllInOneMode) {
        switch mode {
        // Recording keeps its purpose; the bar only changes what is recorded.
        case .area: setPurpose(purpose.recordingFormat != nil ? purpose : .capture, mode: .area)
        case .window: setPurpose(purpose.recordingFormat != nil ? purpose : .capture, mode: .window)
        case .scrolling: setPurpose(.scrolling, mode: .area)
        case .text: setPurpose(.text, mode: .area)
        case .screen:
            let mouse = NSEvent.mouseLocation
            if let display = snapshot.displays.first(where: { NSMouseInRect(mouse, $0.screen.frame, false) }) ?? snapshot.displays.first {
                finish(.screen(display))
            }
        }
    }

    private func setPurpose(_ purpose: SelectionPurpose, mode: SelectionView.Mode) {
        self.purpose = purpose
        for window in windows {
            window.selectionView.purpose = purpose
            window.selectionView.setMode(mode)
        }
        (mode == .window ? NSCursor.pointingHand : NSCursor.crosshair).set()
    }

    /// Up-to-date window list, received after the selection opened.
    func updateWindows(_ windows: [WindowInfo]) {
        self.windows.forEach { $0.selectionView.updateWindows(windows) }
    }

    private func finish(area rect: CGRect, in display: DisplaySnapshot, exact: Bool = false) {
        let global = rect.offsetBy(dx: display.screen.frame.minX, dy: display.screen.frame.minY)
        guard var result = Self.crop(display, to: rect) else { return finish(.cancelled) }
        result.exactSize = exact
        finish(.area(result, globalRect: global))
    }

    private func finish(_ outcome: SelectionOutcome) {
        guard !isFinished else { return }
        isFinished = true
        // A recording keeps the bubble (it moves to what is recorded); a cancel closes it.
        if case .cancelled = outcome { CameraBubble.shared.hide() }
        FrozenScreenPanel.dismiss(windows) { [completion, purpose] in completion(outcome, purpose) }
    }

    /// Crops a screen's frozen image (view points, origin at bottom-left).
    static func crop(_ display: DisplaySnapshot, to rect: CGRect) -> CaptureResult? {
        let scale = display.scale
        let viewHeight = display.screen.frame.height
        let pixelRect = CGRect(
            x: rect.minX * scale,
            y: (viewHeight - rect.maxY) * scale,
            width: rect.width * scale,
            height: rect.height * scale
        ).integral
        guard let image = display.image.cropping(to: pixelRect) else { return nil }
        return CaptureResult(image: image, scale: scale, screen: display.screen, kind: .area)
    }
}
