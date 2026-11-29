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
        if format == .gif { showsMicrophones = false }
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

    func toggleMicrophoneList() {
        if !showsMicrophones { microphones = AudioInputs.devices() }
        showsMicrophones.toggle()
        onResize?()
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
                Button(action: model.toggleMicrophoneList) {
                    Image(systemName: model.showsMicrophones ? "chevron.down" : "chevron.up")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white.opacity(model.showsMicrophones ? 0.9 : 0.5))
                        .frame(width: 16, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(Text("Choose the microphone"))
                .accessibilityLabel(Text("Choose the microphone"))
            }
            OptionToggle(
                symbol: "cursorarrow.click.2", key: nil, isOn: preferences.recordShowClicks,
                help: Text("Show clicks: draws a ring where you click, in the video."),
                action: model.toggleClicks
            )
        }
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
            microphoneRow(title: Text("System Default"), detail: model.microphones.first?.name, isChosen: current == nil) {
                model.chooseMicrophone(nil)
            }
            ForEach(model.microphones) { device in
                microphoneRow(title: Text(verbatim: device.name), detail: nil, isChosen: current == device.id) {
                    model.chooseMicrophone(device.id)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func microphoneRow(title: Text, detail: String?, isChosen: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .opacity(isChosen ? 1 : 0)
                title.font(.system(size: 12, weight: .medium))
                if let detail {
                    Text(verbatim: detail).font(.system(size: 11)).foregroundStyle(.white.opacity(0.45))
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(isChosen ? Theme.signal : .white.opacity(0.85))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .frame(maxWidth: .infinity, alignment: .leading)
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
