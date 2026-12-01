import AppKit
import SwiftUI

enum OverlayMetrics {
    /// Transparent margin around the thumbnail, for the shadow.
    static let margin: CGFloat = 28
    static let width: CGFloat = 260
    static let minHeight: CGFloat = 140
    static let maxHeight: CGFloat = 230
    static let radius: CGFloat = 12

    /// The thumbnail is the image: fixed width, height from the aspect ratio (clamped).
    static func thumbnailSize(for pointSize: CGSize) -> CGSize {
        let ratio = pointSize.height / max(pointSize.width, 1)
        let height = min(max(width * ratio, minHeight), maxHeight)
        return CGSize(width: width, height: height.rounded())
    }

    static func panelSize(for thumbnail: CGSize) -> CGSize {
        CGSize(width: thumbnail.width + 2 * margin, height: thumbnail.height + 2 * margin)
    }
}

/// Countdown before auto-close; `nil` while paused.
struct Countdown: Equatable {
    let id = UUID()
    let duration: Double
}

@Observable
final class OverlayCardModel {
    let image: NSImage
    let cgImage: CGImage
    let scale: CGFloat
    let pointSize: CGSize
    let fileURL: URL?
    let projectID: UUID
    /// Kind, app, window and exact size of the capture: names and sizes a dragged copy like a saved one.
    let capture: CaptureResult
    /// Screen recording: the thumbnail is its first frame.
    let recording: RecordingInfo?
    var isHovering = false
    var didCopy = false
    var countdown: Countdown?
    /// "Double-click to annotate" hint, shown only for the first captures.
    var showsHint = false

    init(capture: CaptureResult, fileURL: URL?, projectID: UUID, recording: RecordingInfo? = nil) {
        self.projectID = projectID
        self.recording = recording
        self.image = NSImage(cgImage: capture.image, size: capture.pointSize)
        self.cgImage = capture.image
        self.scale = capture.scale
        self.pointSize = capture.pointSize
        self.fileURL = fileURL
        self.capture = capture
    }

    /// Recording file to share: the saved copy, or the library's.
    var mediaURL: URL? {
        if let fileURL, FileManager.default.fileExists(atPath: fileURL.path) { return fileURL }
        return CaptureStore.shared.mediaURL(projectID)
    }
}

struct OverlayActions {
    var saveAs: () -> Void
    var annotate: () -> Void
    var copy: () -> Void
    var reveal: () -> Void
    var pin: () -> Void
    var delete: () -> Void
    var close: () -> Void
    var hoverChanged: (Bool) -> Void
    var dragProvider: () -> NSItemProvider
    /// Recordings: plays the file in the default app.
    var open: () -> Void = {}
    /// Recordings with studio data: opens the Video studio.
    var edit: (() -> Void)?
}

/// Post-capture thumbnail: just the image; actions appear only on hover.
struct OverlayCardView: View {
    @Bindable var model: OverlayCardModel
    let thumbnailSize: CGSize
    let actions: OverlayActions

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: OverlayMetrics.radius, style: .continuous)

        ZStack {
            Image(nsImage: model.image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fill)
                .frame(width: thumbnailSize.width, height: thumbnailSize.height, alignment: .top)

            if model.isHovering {
                Group {
                    if model.recording != nil { recordingHoverLayer } else { hoverLayer }
                }
                .transition(.opacity)
            } else if let recording = model.recording {
                RecordingBadge(info: recording)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(8)
                    .transition(.opacity)
            }
        }
        .frame(width: thumbnailSize.width, height: thumbnailSize.height)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
        // Two-layer shadow: a crisp contact and a wide spread.
        .shadow(color: .black.opacity(0.22), radius: 1.5, y: 1)
        .shadow(color: .black.opacity(0.28), radius: 18, y: 10)
        .environment(\.colorScheme, .dark)
        .contentShape(shape)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) { model.isHovering = hovering }
            actions.hoverChanged(hovering)
        }
        .onTapGesture(count: 2, perform: model.recording == nil ? actions.annotate : (actions.edit ?? actions.open))
        .onDrag { actions.dragProvider() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAction(named: model.recording == nil ? Text("Annotate") : Text("Open"), model.recording == nil ? actions.annotate : actions.open)
        .accessibilityAction(named: Text("Copy"), actions.copy)
        .accessibilityAction(named: model.recording == nil ? Text("Pin to Screen") : Text("Save As…"), model.recording == nil ? actions.pin : actions.saveAs)
        .accessibilityAction(named: Text("Show in Finder"), actions.reveal)
        .accessibilityAction(named: Text("Edit in Video Studio")) { actions.edit?() }
        .accessibilityAction(named: Text("Move to Trash"), actions.delete)
        .accessibilityAction(named: Text("Close"), actions.close)
        .overlay(alignment: .bottom) {
            if model.showsHint && !model.isHovering {
                Text("Double-click to annotate")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
                    .offset(y: 20)
                    .transition(.opacity)
            }
        }
        .padding(OverlayMetrics.margin)
    }

    private var accessibilityLabel: Text {
        if let recording = model.recording {
            return Text("Recording, \(RecordingMath.formatElapsed(recording.duration))")
        }
        return Text("Capture, \(Int(model.pointSize.width)) by \(Int(model.pointSize.height)) points")
    }

    /// Recordings: play and copy the file, edit it in the studio when it has studio data.
    private var recordingHoverLayer: some View {
        ZStack {
            Color.black.opacity(0.45)

            VStack(spacing: 8) {
                if let edit = actions.edit {
                    TextAction(title: "Edit", action: edit)
                }
                TextAction(title: "Open", action: actions.open)
                TextAction(
                    title: model.didCopy ? "Copied" : "Copy",
                    isConfirmed: model.didCopy,
                    action: actions.copy
                )
            }

            VStack {
                HStack {
                    CornerAction(symbol: "xmark", label: "Close", action: actions.close)
                    Spacer()
                    CornerAction(symbol: "square.and.arrow.down", label: "Save As…", action: actions.saveAs)
                }
                Spacer()
                HStack {
                    CornerAction(symbol: "trash", label: "Move to Trash", action: actions.delete)
                    Spacer()
                    CornerAction(symbol: "folder", label: "Show in Finder", action: actions.reveal)
                }
            }
            .padding(8)
        }
    }

    private var hoverLayer: some View {
        ZStack {
            Color.black.opacity(0.45)

            VStack(spacing: 8) {
                TextAction(title: "Annotate", action: actions.annotate)
                TextAction(
                    title: model.didCopy ? "Copied" : "Copy",
                    isConfirmed: model.didCopy,
                    action: actions.copy
                )
            }

            VStack {
                HStack {
                    CornerAction(symbol: "xmark", label: "Close", action: actions.close)
                    Spacer()
                    CornerAction(symbol: "pin", label: "Pin to Screen", action: actions.pin)
                }
                Spacer()
                HStack {
                    CornerAction(symbol: "trash", label: "Move to Trash", action: actions.delete)
                    Spacer()
                    CornerAction(symbol: "folder", label: "Show in Finder", action: actions.reveal)
                        .disabled(model.fileURL == nil)
                }
            }
            .padding(8)
        }
    }
}

/// Duration and format of a recording, over its first frame: "▶ 0:12 · GIF".
struct RecordingBadge: View {
    let info: RecordingInfo

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "play.fill")
                .font(.system(size: 8, weight: .bold))
            Text(verbatim: RecordingFiles.badge(info))
                .font(Theme.readout(11, .semibold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 7)
        .frame(height: 20)
        .background(Theme.panel.opacity(0.88), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .accessibilityHidden(true)
    }
}

/// Central text button.
private struct TextAction: View {
    let title: LocalizedStringKey
    var isConfirmed = false
    let action: () -> Void

    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .opacity(isEnabled ? 1 : 0.4)
                .lineLimit(1)
                .fixedSize()
                // Fits the text (translations are often longer than English).
                .padding(.horizontal, 16)
                .frame(minWidth: 120, minHeight: 30)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isHovering && isEnabled ? Color(white: 0.2) : Theme.panel.opacity(0.85))
                )
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

/// Small round button in a corner.
private struct CornerAction: View {
    let symbol: String
    let label: LocalizedStringKey
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white.opacity(isHovering ? 1 : 0.85))
                .frame(width: 24, height: 24)
                .background(isHovering ? Color(white: 0.24) : Theme.panel.opacity(0.85), in: Circle())
                .overlay(Circle().strokeBorder(Theme.hairline, lineWidth: 0.5))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(Text(label))
        .accessibilityLabel(Text(label))
        .onHover { isHovering = $0 }
    }
}
