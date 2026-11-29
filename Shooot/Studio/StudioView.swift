import AVFoundation
import SwiftUI

/// The Video studio window: title bar, stage (frame chips, preview, transport), inspector
/// and timeline — laid out like the approved mockup.
struct StudioView: View {
    @Bindable var document: StudioDocument

    var body: some View {
        VStack(spacing: 0) {
            StudioTitleBar(document: document)
            Rectangle().fill(StudioColors.separator).frame(height: 1)
            HStack(spacing: 0) {
                StudioStage(document: document)
                Rectangle().fill(StudioColors.separator).frame(width: 1)
                StudioInspector(document: document)
                    .frame(width: 300)
                    .background(StudioColors.inspector)
            }
            .frame(maxHeight: .infinity)
            Rectangle().fill(StudioColors.separator).frame(height: 1)
            StudioTimelineView(document: document)
                .frame(height: 232)
                .background(StudioColors.timeline)
        }
        .background(StudioColors.window)
        .environment(\.colorScheme, .dark)
        .sheet(isPresented: $document.isExportSheetPresented) {
            StudioExportSheet(document: document)
        }
    }
}

// MARK: - Title bar

private struct StudioTitleBar: View {
    let document: StudioDocument

    var body: some View {
        HStack(spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(verbatim: document.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: info)
                    .font(Theme.readout(12, .regular))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            HStack(spacing: 8) {
                TitleIconButton(symbol: "arrow.uturn.backward", label: "Undo", enabled: document.canUndo) { document.undo() }
                TitleIconButton(symbol: "arrow.uturn.forward", label: "Redo", enabled: document.canRedo) { document.redo() }
                Rectangle().fill(.white.opacity(0.12)).frame(width: 1, height: 20).padding(.horizontal, 4)
                Button(action: document.copy) {
                    if let progress = document.copyProgress {
                        Text(verbatim: "\(Int(progress * 100))%").font(Theme.readout(12, .medium))
                    } else {
                        Text("Copy")
                    }
                }
                .buttonStyle(TitleSecondaryButtonStyle())
                .disabled(document.isExporting)
                .help(Text("Export with the current settings and copy the video"))
                Button("Export…") { document.isExportSheetPresented = true }
                    .buttonStyle(PrimaryButtonStyle(height: 28))
                    .font(.system(size: 12, weight: .semibold))
                    .disabled(document.isExporting)
            }
        }
        // Room for the window buttons, which sit in this bar.
        .padding(.leading, 86)
        .padding(.trailing, 16)
        .frame(height: 52)
    }

    /// "Area 1440 × 900 · 0:42 · Recorded today 14:32".
    private var info: String {
        let size = document.events.pointSize
        let kind: String = switch document.kind {
        case .window: String(localized: "Window")
        case .screen: String(localized: "Screen")
        default: String(localized: "Area")
        }
        let duration = RecordingMath.formatElapsed(document.sources.duration.rounded(.up))
        let time = document.createdAt.formatted(date: .omitted, time: .shortened)
        let recorded = Calendar.current.isDateInToday(document.createdAt)
            ? String(localized: "Recorded today \(time)")
            : String(localized: "Recorded \(document.createdAt.formatted(.dateTime.day().month().hour().minute()))")
        return "\(kind) \(Int(size.width)) × \(Int(size.height)) · \(duration) · \(recorded)"
    }
}

private struct TitleIconButton: View {
    let symbol: String
    let label: LocalizedStringKey
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(enabled ? 0.7 : 0.3))
                .frame(width: 32, height: 28)
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(Text(label))
        .accessibilityLabel(Text(label))
    }
}

private struct TitleSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white.opacity(configuration.isPressed ? 0.6 : 0.86))
            .padding(.horizontal, 12)
            .frame(minWidth: 56)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.white.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 1))
            .contentShape(Rectangle())
    }
}

// MARK: - Stage

private struct StudioStage: View {
    let document: StudioDocument

    var body: some View {
        VStack(spacing: 0) {
            FrameChips(document: document)
            StudioPreview(document: document)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            StudioTransport(document: document, clock: document.clock)
        }
        .padding(.horizontal, 24)
        .padding(.top, 14)
        .padding(.bottom, 12)
        .frame(minWidth: 0, maxWidth: .infinity)
    }
}

private struct FrameChips: View {
    let document: StudioDocument

    var body: some View {
        HStack(spacing: 4) {
            Text("Frame")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.45))
                .padding(.trailing, 8)
            ForEach(StudioEdit.FrameAspect.allCases) { aspect in
                let selected = document.edit.frame == aspect
                Button {
                    document.change(String(localized: "Change Frame")) { $0.frame = aspect }
                } label: {
                    Text(verbatim: aspect.title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(selected ? Theme.signal : .white.opacity(0.7))
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white.opacity(selected ? 0.1 : 0)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

/// The composited preview, with the camera bubble draggable in place (snaps to corners).
private struct StudioPreview: View {
    let document: StudioDocument
    @State private var dragOrigin: CGPoint?

    var body: some View {
        let canvas = document.previewCanvas
        StudioPlayerView(player: document.player)
            .aspectRatio(canvas.width / max(canvas.height, 1), contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay { cameraHandle(canvas: canvas) }
            .onTapGesture(count: 1) { document.togglePlay() }
            .accessibilityElement()
            .accessibilityLabel(Text("Preview"))
            .accessibilityAddTraits(.startsMediaSession)
    }

    @ViewBuilder
    private func cameraHandle(canvas: CGSize) -> some View {
        if document.hasCamera, document.edit.camera.visible {
            GeometryReader { proxy in
                let scale = proxy.size.width / max(canvas.width, 1)
                let layout = StudioLayout(aspect: document.edit.frame, style: document.edit.style, source: document.events.pixelSize, shortSide: document.previewShortSide)
                let rect = layout.cameraRect(document.edit.camera)
                let shape = RoundedRectangle(cornerRadius: StudioLayout.cameraCornerRadius(document.edit.camera.shape, side: rect.width) * scale, style: .continuous)
                shape
                    .fill(Color.white.opacity(0.001))
                    .overlay {
                        if dragOrigin != nil {
                            AFBrackets(length: 10)
                                .stroke(Theme.signal, style: StrokeStyle(lineWidth: 2, lineCap: .square))
                                .padding(-6)
                        }
                    }
                    .frame(width: rect.width * scale, height: rect.height * scale)
                    .position(x: rect.midX * scale, y: rect.midY * scale)
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { drag in
                                let origin = dragOrigin ?? CGPoint(x: document.edit.camera.x, y: document.edit.camera.y)
                                if dragOrigin == nil {
                                    dragOrigin = origin
                                    document.beginInteractiveChange()
                                }
                                let x = origin.x + drag.translation.width / proxy.size.width
                                let y = origin.y + drag.translation.height / proxy.size.height
                                document.interactiveChange {
                                    $0.camera.x = min(max(x, 0), 1)
                                    $0.camera.y = min(max(y, 0), 1)
                                }
                            }
                            .onEnded { _ in
                                dragOrigin = nil
                                let snapped = StudioLayout.snappedCameraCenter(
                                    CGPoint(x: document.edit.camera.x, y: document.edit.camera.y),
                                    size: document.edit.camera.size, canvas: canvas
                                )
                                document.interactiveChange {
                                    $0.camera.x = Double(snapped.x)
                                    $0.camera.y = Double(snapped.y)
                                }
                                document.endInteractiveChange(String(localized: "Move Camera"))
                            }
                    )
                    .help(Text("Drag to move the camera; it snaps to the nearest corner"))
            }
        }
    }
}

/// AVPlayerLayer host: the preview is the composition itself, drawn by `StudioCompositor`.
struct StudioPlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.playerLayer.player = player
        return view
    }

    func updateNSView(_ view: PlayerLayerView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }

    final class PlayerLayerView: NSView {
        let playerLayer = AVPlayerLayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            playerLayer.videoGravity = .resizeAspect
            playerLayer.backgroundColor = NSColor.black.cgColor
            layer = playerLayer
        }

        required init?(coder: NSCoder) { nil }
    }
}

private struct StudioTransport: View {
    let document: StudioDocument
    let clock: StudioClock

    var body: some View {
        HStack(spacing: 14) {
            TransportButton(symbol: "backward.fill", label: "Back 5 seconds") { document.skip(seconds: -5) }
            Button(action: document.togglePlay) {
                Image(systemName: clock.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(.white.opacity(0.06)))
                    .overlay(Circle().strokeBorder(.white.opacity(0.2), lineWidth: 1))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(clock.isPlaying ? Text("Pause (Space)") : Text("Play (Space)"))
            .accessibilityLabel(clock.isPlaying ? Text("Pause") : Text("Play"))
            TransportButton(symbol: "forward.fill", label: "Forward 5 seconds") { document.skip(seconds: 5) }
            Text(verbatim: StudioTimecode.precise(clock.outputTime))
                .font(Theme.readout(13))
                .foregroundStyle(.white)
                .padding(.leading, 6)
            Text(verbatim: "/ " + StudioTimecode.precise(document.timeline.outputDuration))
                .font(Theme.readout(13, .regular))
                .foregroundStyle(.white.opacity(0.4))
        }
        .frame(height: 34)
    }
}

private struct TransportButton: View {
    let symbol: String
    let label: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.7))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text(label))
        .accessibilityLabel(Text(label))
    }
}
