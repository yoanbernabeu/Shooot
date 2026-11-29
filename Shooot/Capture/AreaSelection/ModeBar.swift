import AppKit
import SwiftUI

/// Modes offered by the all-in-one bar.
enum AllInOneMode: Int, CaseIterable, Identifiable {
    case area = 1, window, screen, scrolling, text

    var id: Int { rawValue }

    var symbol: String {
        switch self {
        case .area: "rectangle.dashed"
        case .window: "macwindow"
        case .screen: "display"
        case .scrolling: "arrow.down.to.line"
        case .text: "text.viewfinder"
        }
    }

    var label: LocalizedStringKey {
        switch self {
        case .area: "Area"
        case .window: "Window"
        case .screen: "Screen"
        case .scrolling: "Scrolling"
        case .text: "Text"
        }
    }
}

@Observable
final class ModeBarModel {
    var selected: AllInOneMode = .area
    /// Modes offered: all of them for captures, area / window / screen for recordings.
    var modes: [AllInOneMode] = AllInOneMode.allCases
    /// Recording format, switched with Tab; `nil` for still captures.
    var format: RecordingFormat?
    /// Microphone list open above the bar.
    var showsMicrophones = false
    /// Microphones, read when the list opens.
    var microphones: [AudioInputs.Device] = []
    /// Camera list and bubble options open above the bar.
    var showsCameras = false
    /// Cameras and the system's preferred one, read when the list opens.
    var cameras: [CameraDevices.Device] = []
    var systemCameraID: String?
    /// Camera access was refused: the list says where to allow it.
    var cameraDenied = false
    var onSelect: ((AllInOneMode) -> Void)?
    var onFormat: ((RecordingFormat) -> Void)?
    /// The bar changed size (format switch, microphone list): the host re-lays it out.
    var onResize: (() -> Void)?

    func select(_ mode: AllInOneMode) {
        selected = mode
        onSelect?(mode)
    }

    func select(_ format: RecordingFormat) {
        guard self.format != nil, self.format != format else { return }
        self.format = format
        if format == .gif {
            showsMicrophones = false
            showsCameras = false
        }
        onFormat?(format)
        onResize?()
    }

    // Recording options: the same preferences as Settings › Recording.

    func toggleSystemAudio() {
        guard format == .mp4 else { return }
        Preferences.shared.recordSystemAudio.toggle()
    }

    /// The permission is asked when the recording starts, if it was never asked.
    func toggleMicrophone() {
        guard format == .mp4 else { return }
        Preferences.shared.recordMicrophone.toggle()
    }

    func toggleClicks() {
        Preferences.shared.recordShowClicks.toggle()
    }

    /// Input Monitoring is asked for when keystrokes are turned on; without it the video
    /// is recorded without keys (the HUD says so when the recording starts).
    func toggleKeystrokes() {
        guard format == .mp4 else { return }
        let preferences = Preferences.shared
        preferences.recordShowKeys.toggle()
        if preferences.recordShowKeys { KeystrokeRecorder.requestAccess() }
    }

    func toggleMicrophoneList() {
        if !showsMicrophones { microphones = AudioInputs.devices() }
        showsMicrophones.toggle()
        showsCameras = false
        onResize?()
    }

    /// The permission is asked when the camera is turned on; the bubble shows right away.
    func toggleCamera() {
        guard format == .mp4 else { return }
        if Preferences.shared.recordCamera {
            Preferences.shared.recordCamera = false
            CameraBubble.shared.update()
        } else {
            enableCamera()
        }
    }

    func toggleCameraList() {
        if !showsCameras { refreshCameras() }
        showsCameras.toggle()
        showsMicrophones = false
        onResize?()
    }

    /// `nil` = "No camera".
    func chooseCamera(_ id: String?) {
        guard let id else {
            Preferences.shared.recordCamera = false
            return CameraBubble.shared.update()
        }
        Preferences.shared.recordCameraID = id
        enableCamera()
    }

    func setCameraShape(_ shape: CameraBubbleShape) {
        Preferences.shared.cameraShape = shape
        CameraBubble.shared.update()
    }

    func setCameraSize(_ size: CameraBubbleSize) {
        Preferences.shared.cameraSize = size
        CameraBubble.shared.update()
    }

    func toggleCameraMirror() {
        Preferences.shared.cameraMirror.toggle()
        CameraBubble.shared.update()
    }

    private func refreshCameras() {
        cameras = CameraDevices.devices()
        systemCameraID = CameraDevices.resolved(preferred: nil)?.uniqueID
    }

    private func enableCamera() {
        Task {
            guard await CameraDevices.requestAccess() else {
                // The HUD would sit under the viewfinder: the list explains instead.
                cameraDenied = true
                if !showsCameras { toggleCameraList() }
                return
            }
            cameraDenied = false
            Preferences.shared.recordCamera = true
            CameraBubble.shared.update()
        }
    }

    /// `nil` = the system default.
    func chooseMicrophone(_ id: String?) {
        let preferences = Preferences.shared
        preferences.recordMicrophoneID = id
        preferences.recordMicrophone = true
        showsMicrophones = false
        onResize?()
    }

    func toggleFormat() {
        select(format == .gif ? RecordingFormat.mp4 : .gif)
    }
}

/// Graphite bar at the bottom of the screen: one shortcut, every capture mode.
struct ModeBar: View {
    let model: ModeBarModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.showsMicrophones, model.format == .mp4 {
                microphoneList
                Rectangle().fill(Theme.hairline).frame(height: 0.5).padding(.horizontal, 6)
            }
            if model.showsCameras, model.format == .mp4 {
                cameraPanel
                Rectangle().fill(Theme.hairline).frame(height: 0.5).padding(.horizontal, 6)
            }
            mainRow
        }
        .padding(4)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.4), radius: 18, y: 8)
        .padding(24)
        .environment(\.colorScheme, .dark)
        .fixedSize()
    }

    private var mainRow: some View {
        HStack(spacing: 2) {
            ForEach(model.modes) { mode in
                Button { model.select(mode) } label: {
                    VStack(spacing: 3) {
                        Image(systemName: mode.symbol)
                            .font(.system(size: 14, weight: .medium))
                        HStack(spacing: 4) {
                            Text(mode.label)
                            Text(verbatim: "\(mode.rawValue)")
                                .font(Theme.readout(10, .medium))
                                .opacity(0.45)
                        }
                        .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(model.selected == mode ? Theme.signal : .white.opacity(0.8))
                    .frame(width: 76, height: 48)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(.white.opacity(model.selected == mode ? 0.1 : 0))
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(model.selected == mode ? .isSelected : [])
            }
            if let format = model.format {
                Rectangle().fill(Theme.hairline).frame(width: 0.5, height: 30).padding(.horizontal, 6)
                formatPicker(format)
                Rectangle().fill(Theme.hairline).frame(width: 0.5, height: 30).padding(.horizontal, 6)
                recordingOptions(format)
            }
            Rectangle().fill(Theme.hairline).frame(width: 0.5, height: 30).padding(.horizontal, 6)
            VStack(spacing: 3) {
                Text("Space").font(Theme.readout(12, .semibold)).foregroundStyle(.white.opacity(0.8))
                Text("Area ⇄ Window").font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.5))
            }
            .frame(width: 86)
            VStack(spacing: 3) {
                Text("Esc").font(Theme.readout(12, .semibold)).foregroundStyle(.white.opacity(0.8))
                Text("Cancel").font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.5))
            }
            .frame(width: 56)
        }
    }

    /// Sound (video only) and clicks: toggles in signal yellow when on.
    @ViewBuilder
    private func recordingOptions(_ format: RecordingFormat) -> some View {
        let preferences = Preferences.shared
        HStack(spacing: 2) {
            if format == .mp4 {
                OptionToggle(
                    symbol: preferences.recordSystemAudio ? "speaker.wave.2" : "speaker.slash",
                    key: "A", isOn: preferences.recordSystemAudio,
                    help: preferences.recordSystemAudio ? Text("Computer audio: on") : Text("Computer audio: off"),
                    action: model.toggleSystemAudio
                )
                OptionToggle(
                    symbol: preferences.recordMicrophone ? "mic" : "mic.slash",
                    key: "M", isOn: preferences.recordMicrophone,
                    help: microphoneHelp,
                    action: model.toggleMicrophone
                )
                listChevron(isOpen: model.showsMicrophones, help: Text("Choose the microphone"), action: model.toggleMicrophoneList)
                OptionToggle(
                    symbol: preferences.recordCamera ? "video" : "video.slash",
                    key: "C", isOn: preferences.recordCamera,
                    help: cameraHelp,
                    action: model.toggleCamera
                )
                listChevron(isOpen: model.showsCameras, help: Text("Choose the camera"), action: model.toggleCameraList)
            }
            OptionToggle(
                symbol: "cursorarrow.click.2", key: nil, isOn: preferences.recordShowClicks,
                help: Text("Show clicks: draws a ring where you click, in the video."),
                action: model.toggleClicks
            )
            // Keystrokes live in the studio data: offered only when it is recorded.
            if format == .mp4, preferences.recordStudioData {
                OptionToggle(
                    symbol: "keyboard", key: nil, isOn: preferences.recordShowKeys,
                    help: preferences.recordShowKeys
                        ? Text("Show keystrokes: on. Shortcuts and special keys are recorded for the Video studio, never what you type.")
                        : Text("Show keystrokes: off"),
                    action: model.toggleKeystrokes
                )
            }
        }
    }

    /// Opens or closes a list above the bar.
    private func listChevron(isOpen: Bool, help: Text, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: isOpen ? "chevron.down" : "chevron.up")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.white.opacity(isOpen ? 0.9 : 0.5))
                .frame(width: 16, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    private var cameraHelp: Text {
        guard Preferences.shared.recordCamera else { return Text("Camera: off") }
        let name = CameraDevices.resolved(preferred: Preferences.shared.recordCameraID)?.localizedName ?? String(localized: "No camera")
        return Text("Camera: \(name)")
    }

    private var microphoneHelp: Text {
        let name = AudioInputs.name(preferred: Preferences.shared.recordMicrophoneID) ?? String(localized: "No microphone")
        return Preferences.shared.recordMicrophone ? Text("Microphone: \(name)") : Text("Microphone: off")
    }

    /// Microphones, the system default first; the chosen one in signal yellow.
    private var microphoneList: some View {
        let chosen = Preferences.shared.recordMicrophoneID
        let available = model.microphones.map(\.id)
        // A chosen device that is gone counts as the default.
        let current = chosen.flatMap { available.contains($0) ? $0 : nil }
        return VStack(alignment: .leading, spacing: 1) {
            listRow(title: Text("System Default"), detail: model.microphones.first.map { Text(verbatim: $0.name) }, isChosen: current == nil) {
                model.chooseMicrophone(nil)
            }
            ForEach(model.microphones) { device in
                listRow(title: Text(verbatim: device.name), detail: nil, isChosen: current == device.id) {
                    model.chooseMicrophone(device.id)
                }
            }
        }
        .padding(.vertical, 4)
    }

    /// Cameras on the left ("No camera" first), the bubble's look on the right.
    private var cameraPanel: some View {
        let preferences = Preferences.shared
        let current = preferences.recordCamera
            ? CameraMath.deviceID(preferred: preferences.recordCameraID, available: model.cameras.map(\.id), systemDefault: model.systemCameraID)
            : nil
        return HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                sectionTitle(Text("Camera")).padding(.horizontal, 10).padding(.bottom, 4)
                if model.cameraDenied {
                    cameraDeniedNotice
                }
                listRow(title: Text("No camera"), detail: nil, isChosen: current == nil) {
                    model.chooseCamera(nil)
                }
                ForEach(model.cameras) { device in
                    listRow(title: Text(verbatim: device.name), detail: Text(device.kind.label), isChosen: current == device.id) {
                        model.chooseCamera(device.id)
                    }
                }
            }
            .frame(width: 300, alignment: .leading)
            Rectangle().fill(Theme.hairline).frame(width: 0.5).padding(.vertical, 4).padding(.horizontal, 8)
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle(Text("Bubble"))
                optionRow(Text("Shape")) {
                    Segmented(options: CameraBubbleShape.allCases, selected: preferences.cameraShape, readout: false, action: model.setCameraShape) { shape in
                        shape == .circle ? Text("Circle") : Text("Rounded")
                    }
                }
                optionRow(Text("Size")) {
                    Segmented(options: CameraBubbleSize.allCases, selected: preferences.cameraSize, readout: true, action: model.setCameraSize) { size in
                        switch size {
                        case .small: Text(verbatim: "S")
                        case .medium: Text(verbatim: "M")
                        case .large: Text(verbatim: "L")
                        }
                    }
                }
                optionRow(Text("Mirror")) {
                    SignalSwitch(isOn: preferences.cameraMirror, label: Text("Mirror"), action: model.toggleCameraMirror)
                }
            }
            .frame(width: 210, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 2)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
    }

    private var cameraDeniedNotice: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Shooot isn't allowed to use the camera.")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
            Text("Allow Shooot in System Settings › Privacy & Security › Camera.")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.5))
                .fixedSize(horizontal: false, vertical: true)
            Button("Open System Settings…") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                    NSWorkspace.shared.open(url)
                }
            }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white.opacity(0.85))
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
    }

    private func sectionTitle(_ title: Text) -> some View {
        title
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.6)
            .textCase(.uppercase)
            .foregroundStyle(.white.opacity(0.4))
    }

    private func optionRow(_ label: Text, @ViewBuilder control: () -> some View) -> some View {
        HStack {
            label.font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
            Spacer(minLength: 8)
            control()
        }
    }

    private func listRow(title: Text, detail: Text?, isChosen: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .opacity(isChosen ? 1 : 0)
                title.font(.system(size: 12, weight: .medium))
                if let detail {
                    detail.font(.system(size: 11)).foregroundStyle(.white.opacity(0.45))
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(isChosen ? Theme.signal : .white.opacity(0.85))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(.white.opacity(isChosen ? 0.06 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    /// Recording: video or GIF, switched with Tab.
    private func formatPicker(_ selected: RecordingFormat) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 2) {
                ForEach(RecordingFormat.allCases) { format in
                    Button { model.select(format) } label: {
                        Text(format == .gif ? "GIF" : "Video")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(selected == format ? Theme.signal : .white.opacity(0.7))
                            .padding(.horizontal, 9)
                            .frame(height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(.white.opacity(selected == format ? 0.1 : 0))
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected == format ? .isSelected : [])
                }
            }
            HStack(spacing: 4) {
                Circle().fill(Color(nsColor: .systemRed)).frame(width: 6, height: 6)
                Text("Tab").font(Theme.readout(10, .medium)).opacity(0.45)
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.white.opacity(0.8))
        }
        .frame(minWidth: 96)
    }
}

/// Small segmented control of the bubble options: the chosen segment in signal yellow.
private struct Segmented<Option: Hashable & Identifiable>: View {
    let options: [Option]
    let selected: Option
    /// Measurements (S / M / L) use the readout font.
    let readout: Bool
    let action: (Option) -> Void
    let label: (Option) -> Text

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let isChosen = option == selected
                Button { action(option) } label: {
                    label(option)
                        .font(readout ? Theme.readout(11, isChosen ? .semibold : .regular) : .system(size: 11, weight: isChosen ? .semibold : .regular))
                        .foregroundStyle(isChosen ? Theme.signal : .white.opacity(0.6))
                        .padding(.horizontal, readout ? 9 : 8)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(.white.opacity(isChosen ? 0.12 : 0)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white.opacity(0.06)))
    }
}

/// Compact on/off switch: signal yellow when on.
private struct SignalSwitch: View {
    let isOn: Bool
    let label: Text
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Capsule()
                .fill(isOn ? Theme.signal : .white.opacity(0.15))
                .frame(width: 26, height: 16)
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle()
                        .fill(isOn ? Color(white: 0.08) : .white.opacity(0.75))
                        .frame(width: 12, height: 12)
                        .padding(2)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// On/off option in the recording bar: icon over its key, signal yellow when on.
private struct OptionToggle: View {
    let symbol: String
    let key: String?
    let isOn: Bool
    let help: Text
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .medium))
                    .frame(height: 17)
                Text(verbatim: key ?? " ")
                    .font(Theme.readout(10, .medium))
                    .opacity(0.45)
            }
            .foregroundStyle(isOn ? Theme.signal : .white.opacity(0.55))
            .frame(width: 38, height: 48)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(.white.opacity(isOn ? 0.1 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Bar host: only the bar itself receives clicks, not its transparent margin (shadow).
final class ModeBarHostingView: NSHostingView<ModeBar> {
    /// The viewfinder never activates Shooot: without this, AppKit swallows the click
    /// meant for a button of the bar.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.insetBy(dx: 24, dy: 24).contains(local) else { return nil }
        return super.hitTest(point)
    }
}
