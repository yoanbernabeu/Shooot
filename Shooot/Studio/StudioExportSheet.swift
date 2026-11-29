import SwiftUI

/// Export sheet (approved mockup): frame, format, resolution, frame rate, captions, size
/// estimate, progress with cancel.
struct StudioExportSheet: View {
    @Bindable var document: StudioDocument

    private var settings: StudioExportSettings { document.effectiveExportSettings }
    private var available: [StudioExportSettings.Resolution] {
        StudioExportSettings.available(native: document.nativeShortSide, format: document.exportSettings.format)
    }

    private var canvas: CGSize {
        StudioLayout.canvasSize(aspect: document.edit.frame, style: document.edit.style, source: document.events.pixelSize, shortSide: settings.shortSide)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .firstTextBaseline) {
                Text("Export").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                Spacer()
                Text(verbatim: summary).font(Theme.readout(12, .regular)).foregroundStyle(.white.opacity(0.5))
            }

            VStack(alignment: .leading, spacing: 8) {
                caption("Frame")
                HStack(spacing: 8) {
                    ForEach(StudioEdit.FrameAspect.allCases) { aspect in
                        FrameCard(aspect: aspect, source: document.events.pointSize, selected: document.edit.frame == aspect) {
                            document.change(String(localized: "Change Frame")) { $0.frame = aspect }
                        }
                    }
                }
            }

            Grid(horizontalSpacing: 16, verticalSpacing: 16) {
                GridRow {
                    VStack(alignment: .leading, spacing: 8) {
                        caption("Format")
                        StudioSegmented(options: [(StudioExportSettings.Format.mp4, Text(verbatim: "MP4")), (.gif, Text(verbatim: "GIF"))],
                                        selection: $document.exportSettings.format, fill: true)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        caption("Resolution")
                        StudioSegmented(options: available.map { ($0, Text(verbatim: resolutionTitle($0))) },
                                        selection: resolution, fill: true, readout: true)
                    }
                }
                GridRow {
                    VStack(alignment: .leading, spacing: 8) {
                        caption("Frame rate")
                        if settings.format == .gif {
                            Text("GIFs play at 15 frames per second, without sound.")
                                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
                                .frame(height: 24, alignment: .leading)
                        } else {
                            StudioSegmented(options: [(30, Text(verbatim: "30 fps")), (60, Text(verbatim: "60 fps"))],
                                            selection: $document.exportSettings.fps, fill: true, readout: true)
                        }
                    }
                    if document.edit.captions.segments.isEmpty {
                        Color.clear.frame(height: 1)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            caption("Captions")
                            StudioSegmented(options: captionOptions, selection: captions, fill: true)
                        }
                    }
                }
            }
            .disabled(document.exportProgress != nil)

            Rectangle().fill(.white.opacity(0.08)).frame(height: 1)

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: "\(Int(canvas.width)) × \(Int(canvas.height)) · ≈ \(estimate)")
                        .font(Theme.readout(14))
                        .foregroundStyle(.white)
                    Text(destinationNote).font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
                }
                Spacer(minLength: 12)
                if let progress = document.exportProgress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .tint(Theme.signal)
                        .frame(width: 120)
                    Text(verbatim: "\(Int(progress * 100))%").font(Theme.readout(12)).frame(width: 36, alignment: .trailing)
                    Button("Cancel") { document.cancelExport() }
                        .buttonStyle(SheetSecondaryButtonStyle())
                        .keyboardShortcut(.cancelAction)
                } else {
                    Button("Cancel") { document.isExportSheetPresented = false }
                        .buttonStyle(SheetSecondaryButtonStyle())
                        .keyboardShortcut(.cancelAction)
                    Button("Export") { document.export() }
                        .buttonStyle(PrimaryButtonStyle())
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 22)
        .frame(width: 600)
        .background(Color(red: 0.11, green: 0.11, blue: 0.118))
        .environment(\.colorScheme, .dark)
        .interactiveDismissDisabled(document.exportProgress != nil)
    }

    private func caption(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
    }

    /// A GIF has no subtitle track: burned in or nothing.
    private var captionOptions: [(value: StudioExportSettings.CaptionMode, label: Text)] {
        var options: [(value: StudioExportSettings.CaptionMode, label: Text)] = [(.burnedIn, Text("Burned in"))]
        if settings.format == .mp4 { options.append((.srt, Text(verbatim: ".srt file"))) }
        options.append((.off, Text("Off")))
        return options
    }

    private var captions: Binding<StudioExportSettings.CaptionMode> {
        Binding(get: { settings.captions }, set: { document.exportSettings.captions = $0 })
    }

    private var resolution: Binding<StudioExportSettings.Resolution> {
        Binding(get: { settings.resolution }, set: { value in
            if settings.format == .gif { document.exportSettings.gifResolution = value } else { document.exportSettings.resolution = value }
        })
    }

    private func resolutionTitle(_ resolution: StudioExportSettings.Resolution) -> String {
        settings.format == .gif ? "\(resolution.gifShortSide)p" : resolution.title
    }

    /// "0:38.04 · 5 zooms · captions on".
    private var summary: String {
        var parts = [StudioTimecode.precise(document.timeline.outputDuration)]
        let zooms = document.edit.zoom.segments.count
        if zooms > 0 { parts.append(String(localized: "\(zooms) zooms")) }
        if !document.edit.captions.segments.isEmpty, settings.captions != .off {
            parts.append(String(localized: "captions on"))
        }
        return parts.joined(separator: " · ")
    }

    private var estimate: String {
        let bytes = StudioExportSettings.estimatedBytes(
            format: settings.format, canvas: canvas, fps: settings.fps,
            duration: document.timeline.outputDuration, hasAudio: !document.sources.audioTracks.isEmpty
        )
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private var destinationNote: LocalizedStringKey {
        let preferences = Preferences.shared
        let folder = CaptureOutput.friendlyPath(preferences.saveFolder)
        switch (preferences.saveToFolder, preferences.copyToClipboard) {
        case (true, true): return "Saved to \(folder) and copied, like your captures."
        case (true, false): return "Saved to \(folder), like your captures."
        case (false, true): return "Copied to the clipboard, like your captures."
        case (false, false): return "Not saved to a folder: use Show in the notification to keep it."
        }
    }
}

/// Frame preset card with a proportional outline.
private struct FrameCard: View {
    let aspect: StudioEdit.FrameAspect
    let source: CGSize
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                outline
                Text(verbatim: aspect.title).font(.system(size: 12, weight: .semibold))
                Group {
                    switch aspect {
                    case .wide: Text("YouTube, docs")
                    case .vertical: Text("Reels, Shorts")
                    case .square: Text("Feed post")
                    case .original: Text(verbatim: "\(Int(source.width)) × \(Int(source.height))").font(Theme.readout(10, .regular))
                    }
                }
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.5))
            }
            .foregroundStyle(selected ? Theme.signal : .white.opacity(0.8))
            .frame(maxWidth: .infinity)
            .frame(height: 108)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.signal.opacity(selected ? 0.06 : 0)))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(selected ? Theme.signal : .white.opacity(0.12), lineWidth: selected ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var outline: some View {
        let ratio = aspect.ratio ?? Double(source.width / max(source.height, 1))
        let size = ratio >= 1 ? CGSize(width: 64 * min(ratio / (16.0 / 9), 1), height: 64 / max(ratio, 16.0 / 9)) : CGSize(width: 38 * ratio, height: 38)
        return RoundedRectangle(cornerRadius: 3, style: .continuous)
            .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: aspect == .original ? [3, 2] : []))
            .frame(width: max(size.width, 14), height: max(size.height, 14))
            .frame(height: 38)
    }
}

private struct SheetSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13))
            .foregroundStyle(.white.opacity(configuration.isPressed ? 0.6 : 0.86))
            .padding(.horizontal, 14)
            .frame(height: 30)
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 1))
            .contentShape(Rectangle())
    }
}
