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
    var onSelect: ((AllInOneMode) -> Void)?
    var onFormat: ((RecordingFormat) -> Void)?

    func select(_ mode: AllInOneMode) {
        selected = mode
        onSelect?(mode)
    }

    func select(_ format: RecordingFormat) {
        guard self.format != nil, self.format != format else { return }
        self.format = format
        onFormat?(format)
    }

    func toggleFormat() {
        select(format == .gif ? RecordingFormat.mp4 : .gif)
    }
}

/// Graphite bar at the bottom of the screen: one shortcut, every capture mode.
struct ModeBar: View {
    let model: ModeBarModel

    var body: some View {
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
        .padding(4)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.4), radius: 18, y: 8)
        .padding(24)
        .environment(\.colorScheme, .dark)
        .fixedSize()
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

/// Bar host: only the bar itself receives clicks, not its transparent margin (shadow).
final class ModeBarHostingView: NSHostingView<ModeBar> {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.insetBy(dx: 24, dy: 24).contains(local) else { return nil }
        return super.hitTest(point)
    }
}
