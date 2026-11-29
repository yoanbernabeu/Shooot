import SwiftUI

/// Captions track: one chip per caption. Click selects it (and shows it in the Text tab),
/// drag moves it, its edges change its timing, double-click on empty room adds one.
struct CaptionsTrack: View {
    let document: StudioDocument
    let width: CGFloat
    let x: (Double) -> CGFloat
    let time: (CGFloat) -> Double

    @State private var drag: DragState?

    private struct DragState {
        var id: UUID
        var mode: Mode
        /// Pointer time minus the caption start, when moving.
        var grab: Double
        enum Mode { case move, leading, trailing }
    }

    var body: some View {
        let captions = document.edit.captions
        ZStack(alignment: .topLeading) {
            Color.clear
                .frame(width: width, height: TrackMetrics.textHeight)
                .contentShape(Rectangle())
                .gesture(
                    SpatialTapGesture(count: 2, coordinateSpace: .named(TimelineSpace.name)).onEnded { tap in
                        document.addCaption(at: time(tap.location.x))
                    }
                )
                .simultaneousGesture(
                    SpatialTapGesture(coordinateSpace: .named(TimelineSpace.name)).onEnded { tap in
                        document.selection = .none
                        document.seek(source: time(tap.location.x))
                    }
                )
                .help(Text("Double-click to add a caption"))
            if captions.segments.isEmpty, width > 200 {
                Text("Generate captions in the Text tab")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.3))
                    .offset(x: StudioTimelineView.inset + 4, y: 8)
                    .allowsHitTesting(false)
            }
            ForEach(captions.segments) { caption in
                chip(caption, dimmed: !captions.visible)
            }
        }
    }

    private func chip(_ caption: StudioEdit.Caption, dimmed: Bool) -> some View {
        let selected = document.selection == .caption(caption.id)
        let left = x(caption.start), chipWidth = max(x(caption.end) - left - 1, 4)
        let handle = min(6, chipWidth / 3)
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        return ZStack(alignment: .leading) {
            shape.fill(selected ? Theme.signal.opacity(0.14) : .white.opacity(0.08))
            shape.strokeBorder(selected ? Theme.signal : .clear, lineWidth: 1.5)
            Text(verbatim: caption.text)
                .font(.system(size: 10))
                .foregroundStyle(selected ? Theme.signal : .white.opacity(0.75))
                .lineLimit(1)
                .padding(.horizontal, 6)
                .frame(width: chipWidth, alignment: .leading)
                .clipped()
        }
        .frame(width: chipWidth, height: 18)
        .opacity(dimmed ? 0.45 : 1)
        .contentShape(Rectangle())
        .gesture(dragGesture(caption, mode: .move))
        .simultaneousGesture(TapGesture().onEnded {
            document.selectCaption(caption.id)
            document.seek(source: caption.start)
        })
        .overlay(alignment: .leading) {
            Color.clear.frame(width: handle).contentShape(Rectangle())
                .pointerStyle(.frameResize(position: .leading))
                .gesture(dragGesture(caption, mode: .leading))
        }
        .overlay(alignment: .trailing) {
            Color.clear.frame(width: handle).contentShape(Rectangle())
                .pointerStyle(.frameResize(position: .trailing))
                .gesture(dragGesture(caption, mode: .trailing))
        }
        .offset(x: left, y: 6)
        .accessibilityElement()
        .accessibilityLabel(Text(verbatim: caption.text))
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { document.selectCaption(caption.id) }
    }

    private func dragGesture(_ caption: StudioEdit.Caption, mode: DragState.Mode) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named(TimelineSpace.name))
            .onChanged { value in
                let pointer = time(value.location.x)
                if drag?.id != caption.id {
                    drag = DragState(id: caption.id, mode: mode, grab: time(value.startLocation.x) - caption.start)
                    document.pause()
                    document.beginInteractiveChange()
                    document.selectCaption(caption.id)
                }
                guard let state = drag else { return }
                switch state.mode {
                case .move: document.moveCaption(caption.id, to: pointer - state.grab)
                case .leading: document.resizeCaption(caption.id, leading: true, to: pointer)
                case .trailing: document.resizeCaption(caption.id, leading: false, to: pointer)
                }
            }
            .onEnded { _ in
                let name = drag?.mode == .move ? String(localized: "Move Caption") : String(localized: "Adjust Caption Timing")
                drag = nil
                document.endInteractiveChange(name)
            }
    }
}

/// Keys track: the recorded shortcuts and special keys, and the typing spans. Click selects
/// one (⌫ hides it from the video).
struct KeysTrack: View {
    let document: StudioDocument
    let width: CGFloat
    let x: (Double) -> CGFloat
    let time: (CGFloat) -> Double

    var body: some View {
        let hidden = Set(document.edit.keystrokes.hidden)
        let dimmed = !document.edit.keystrokes.visible
        ZStack(alignment: .topLeading) {
            Color.clear
                .frame(width: width, height: TrackMetrics.textHeight)
                .contentShape(Rectangle())
                .onTapGesture { document.selection = .none }
            ForEach(Array(document.events.keys.enumerated()), id: \.offset) { index, key in
                if !hidden.contains(index) {
                    chip(index: index, key: key)
                        .opacity(dimmed || (key.kind == .typing && !document.edit.keystrokes.showTyping) ? 0.45 : 1)
                }
            }
        }
    }

    private func chip(index: Int, key: RecordingEvents.Keystroke) -> some View {
        let selected = document.selection == .keystroke(index)
        let typing = key.kind == .typing
        let left = x(key.t)
        let spanWidth = typing ? max(x(key.end ?? key.t) - left, 0) : 0
        return Text(verbatim: typing ? String(localized: "typing…") : key.label)
            .font(typing ? .system(size: 10) : Theme.readout(10, .semibold))
            .foregroundStyle(selected ? Theme.signal : .white.opacity(0.75))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 5)
            .frame(minWidth: spanWidth, alignment: .leading)
            .frame(height: 18)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(selected ? Theme.signal.opacity(0.14) : .white.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(selected ? Theme.signal : .clear, lineWidth: 1.5))
            .contentShape(Rectangle())
            .onTapGesture {
                document.selection = .keystroke(index)
                document.tab = .text
                document.seek(source: key.t)
            }
            .offset(x: left, y: 6)
            .accessibilityElement()
            .accessibilityLabel(typing ? Text("Typing") : Text(verbatim: key.label))
            .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}
