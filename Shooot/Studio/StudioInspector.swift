import SwiftUI

/// Right-hand inspector: Style, Zoom, Cursor, Camera and Text tabs.
struct StudioInspector: View {
    let document: StudioDocument

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            Rectangle().fill(StudioColors.separator).frame(height: 1)
            ScrollView {
                content
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.never)
        }
    }

    private var tabBar: some View {
        HStack(spacing: 2) {
            ForEach(StudioDocument.InspectorTab.allCases) { tab in
                let selected = document.tab == tab
                Button { document.tab = tab } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tab.symbol).font(.system(size: 14, weight: .regular))
                        Text(tab.title).font(.system(size: 10, weight: selected ? .semibold : .medium))
                    }
                    .foregroundStyle(selected ? Theme.signal : .white.opacity(0.75))
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.white.opacity(selected ? 0.1 : 0)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(8)
    }

    @ViewBuilder
    private var content: some View {
        switch document.tab {
        case .style: StyleTab(document: document)
        case .zoom: ZoomTab(document: document)
        case .cursor: CursorTab(document: document)
        case .camera: CameraTab(document: document)
        case .text: StudioTextTab(document: document)
        }
    }
}

extension StudioDocument.InspectorTab {
    var title: LocalizedStringKey {
        switch self {
        case .style: "Style"
        case .zoom: "Zoom"
        case .cursor: "Cursor"
        case .camera: "Camera"
        case .text: "Text"
        }
    }

    var symbol: String {
        switch self {
        case .style: "rectangle.inset.filled"
        case .zoom: "plus.magnifyingglass"
        case .cursor: "cursorarrow"
        case .camera: "circle.inset.filled"
        case .text: "captions.bubble"
        }
    }
}

/// Bindings that turn slider drags into one undo step.
@MainActor
struct EditBinding {
    let document: StudioDocument

    /// `name`: the undo step of a change made without a drag (keyboard, VoiceOver).
    func value(_ keyPath: WritableKeyPath<StudioEdit, Double>, _ name: String) -> Binding<Double> {
        Binding(
            get: { document.edit[keyPath: keyPath] },
            set: { value in document.interactiveChange(name) { $0[keyPath: keyPath] = value } }
        )
    }

    func editing(_ name: String) -> (Bool) -> Void {
        { editing in
            if editing { document.beginInteractiveChange() } else { document.endInteractiveChange(name) }
        }
    }

    func toggle(_ keyPath: WritableKeyPath<StudioEdit, Bool>, _ name: String) -> Binding<Bool> {
        Binding(
            get: { document.edit[keyPath: keyPath] },
            set: { value in document.change(name) { $0[keyPath: keyPath] = value } }
        )
    }

    func choice<T: Equatable>(_ keyPath: WritableKeyPath<StudioEdit, T>, _ name: String) -> Binding<T> {
        Binding(
            get: { document.edit[keyPath: keyPath] },
            set: { value in document.change(name) { $0[keyPath: keyPath] = value } }
        )
    }
}

// MARK: - Style

private struct StyleTab: View {
    let document: StudioDocument
    private var bind: EditBinding { EditBinding(document: document) }

    private let columns = Array(repeating: GridItem(.fixed(30), spacing: 8), count: 6)

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                StudioSectionTitle(title: "Background")
                LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                    ForEach(BackgroundPreset.allCases) { preset in
                        swatch(preset)
                    }
                    ColorPicker(selection: customColor, supportsOpacity: false) { EmptyView() }
                        .labelsHidden()
                        .frame(width: 30, height: 30)
                        .help(Text("Custom colour"))
                }
            }
            StudioDivider()
            VStack(alignment: .leading, spacing: 6) {
                StudioRow(label: "Framing") {
                    StudioSegmented(options: [
                        (StudioEdit.Framing.fit, Text("Fit")),
                        (.fill, Text("Fill")),
                    ], selection: framing)
                    .frame(width: 140)
                }
                Text(document.framing == .fill ? "Crops the recording to the frame and follows the action." : "Shows the whole recording inside the frame.")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.5))
                    .fixedSize(horizontal: false, vertical: true)
            }
            // "Original" has the recording's own shape: nothing to crop.
            .disabled(document.edit.frame == .original)
            .opacity(document.edit.frame == .original ? 0.4 : 1)
            StudioSliderRow(label: "Padding", readout: "\(Int((document.edit.style.padding * 100).rounded())) %",
                            value: bind.value(\.style.padding, String(localized: "Change Padding")), range: 0...0.2, onEditingChanged: bind.editing(String(localized: "Change Padding")))
            StudioSliderRow(label: "Corner radius", readout: "\(Int(document.edit.style.cornerRadius.rounded()))",
                            value: bind.value(\.style.cornerRadius, String(localized: "Change Corner Radius")), range: 0...40, onEditingChanged: bind.editing(String(localized: "Change Corner Radius")))
            StudioSliderRow(label: "Shadow", readout: "\(Int((document.edit.style.shadow * 100).rounded())) %",
                            value: bind.value(\.style.shadow, String(localized: "Change Shadow")), range: 0...1, onEditingChanged: bind.editing(String(localized: "Change Shadow")))
        }
    }

    private func swatch(_ preset: BackgroundPreset) -> some View {
        let selected = document.edit.style.customColor == nil && document.edit.style.background == preset.rawValue
        return Button {
            document.change(String(localized: "Change Background")) {
                $0.style.background = preset.rawValue
                $0.style.customColor = nil
            }
        } label: {
            ZStack {
                if preset == .blurred, let frame = document.builder.firstFrame {
                    Image(nsImage: NSImage(cgImage: frame, size: .zero)).resizable().aspectRatio(contentMode: .fill).blur(radius: 2)
                } else {
                    Image(nsImage: preset.swatchImage(sampled: document.builder.sampledColor)).resizable()
                }
                if preset == .auto {
                    Text(verbatim: "A").font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(0.85)).shadow(color: .black.opacity(0.6), radius: 1)
                }
            }
            .frame(width: 24, height: 24)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.white.opacity(0.15), lineWidth: 0.5))
            .padding(3)
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.signal.opacity(selected ? 1 : 0), lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text(preset.label))
        .accessibilityLabel(Text(preset.label))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Shows the framing in effect; picking one stores it as the user's choice.
    private var framing: Binding<StudioEdit.Framing> {
        Binding(
            get: { document.framing },
            set: { value in document.change(String(localized: "Change Framing")) { $0.framing = value } }
        )
    }

    private var customColor: Binding<Color> {
        Binding(
            get: {
                guard let color = document.edit.style.customColor else { return Color(nsColor: StudioPlanBuilder.backgroundStyle(document.edit.style).preset.colors[0]) }
                return Color(red: color.red, green: color.green, blue: color.blue)
            },
            set: { color in
                let rgb = RGBColor(NSColor(color))
                document.change(String(localized: "Change Background")) {
                    $0.style.customColor = StudioEdit.Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
                }
            }
        )
    }
}

// MARK: - Zoom

private struct ZoomTab: View {
    let document: StudioDocument

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(isOn: automatic) { StudioSectionTitle(title: "Automatic zoom") }
                    .toggleStyle(StudioSwitchStyle())
                Text(summary)
                    .font(.system(size: 11))
                    .lineSpacing(2)
                    .foregroundStyle(.white.opacity(0.5))
                    .fixedSize(horizontal: false, vertical: true)
                StudioRow(label: "Sensitivity") {
                    StudioSegmented(options: [
                        (StudioEdit.Sensitivity.calm, Text("Calm")),
                        (.balanced, Text("Balanced")),
                        (.lively, Text("Lively")),
                    ], selection: sensitivity)
                }
                .disabled(!document.edit.zoom.automatic)
                .opacity(document.edit.zoom.automatic ? 1 : 0.4)
            }
            StudioDivider()
            if let zoom = document.selectedZoom {
                SelectedZoom(document: document, zoom: zoom)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Select a zoom on the timeline to adjust it, or double-click the Zoom track to add one.")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.5))
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Add Zoom at Playhead") { document.addZoom(at: document.sourceTime) }
                        .buttonStyle(StudioOutlineButtonStyle())
                }
            }
        }
    }

    private var summary: String {
        let count = document.edit.zoom.segments.count
        guard document.edit.zoom.automatic else {
            return String(localized: "Off: only the zooms you add are kept.")
        }
        return String(localized: "Follows your clicks and typing. \(count) zooms placed on the timeline; drag them to adjust.")
    }

    private var automatic: Binding<Bool> {
        Binding(get: { document.edit.zoom.automatic }, set: { document.setAutomaticZoom($0) })
    }

    private var sensitivity: Binding<StudioEdit.Sensitivity> {
        Binding(get: { document.edit.zoom.sensitivity }, set: { document.setZoomSensitivity($0) })
    }
}

private struct SelectedZoom: View {
    let document: StudioDocument
    let zoom: StudioEdit.ZoomSegment

    private var index: Int { (document.edit.zoom.segments.firstIndex { $0.id == zoom.id } ?? 0) + 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Zoom \(index)").font(.system(size: 12, weight: .semibold))
                Spacer()
                let timeline = document.timeline
                Text(verbatim: "\(StudioTimecode.precise(timeline.nearestOutputTime(forSource: zoom.start))) → \(StudioTimecode.precise(timeline.nearestOutputTime(forSource: zoom.end)))")
                    .font(Theme.readout(11, .regular))
                    .foregroundStyle(.white.opacity(0.5))
            }
            ZoomMiniMap(document: document, zoom: zoom)
            StudioSliderRow(
                label: "Scale",
                readout: String(format: "%.1f×", zoom.scale),
                value: Binding(get: { zoom.scale }, set: { value in
                    document.interactiveChange(String(localized: "Change Zoom Scale")) { edit in
                        edit.updateZoom(zoom.id) { $0.scale = (value * 10).rounded() / 10 }
                    }
                }),
                range: StudioEdit.ZoomSegment.scaleRange,
                onEditingChanged: { editing in
                    if editing { document.beginInteractiveChange() } else { document.endInteractiveChange(String(localized: "Change Zoom Scale")) }
                }
            )
            StudioRow(label: "Target") {
                StudioSegmented(options: [(true, Text("Follow cursor")), (false, Text("Fixed"))], selection: Binding(
                    get: { zoom.target.isCursor },
                    set: { follow in
                        document.change(String(localized: "Change Zoom Target")) { edit in
                            edit.updateZoom(zoom.id) { segment in
                                segment.target = follow ? .cursor : document.defaultFixedTarget(for: segment)
                            }
                        }
                    }
                ))
            }
            StudioRow(label: "Transition") {
                Menu {
                    ForEach(ZoomTransition.allCases) { option in
                        Button(option.title) {
                            document.change(String(localized: "Change Zoom Transition")) { edit in
                                edit.updateZoom(zoom.id) { $0.transition = option.duration }
                            }
                        }
                    }
                } label: {
                    Text(verbatim: ZoomTransition.readout(zoom.transition))
                        .font(Theme.readout(11))
                        .foregroundStyle(.white.opacity(0.86))
                }
                .menuStyle(.button)
                .menuIndicator(.visible)
                .buttonStyle(.plain)
                .fixedSize()
            }
            HStack(spacing: 8) {
                Button("Reset to Automatic") { document.resetZoomToAutomatic(zoom.id) }
                    .buttonStyle(StudioOutlineButtonStyle(fill: true))
                    .disabled(!zoom.manual || !document.edit.zoom.automatic)
                Button("Delete") { document.deleteZoom(zoom.id) }
                    .buttonStyle(StudioOutlineButtonStyle())
            }
        }
    }
}

/// Transition presets of a zoom.
enum ZoomTransition: Double, CaseIterable, Identifiable {
    case quick = 0.3, smooth = 0.6, slow = 1.0

    var id: Double { rawValue }
    var duration: Double { rawValue }

    var title: String {
        switch self {
        case .quick: String(localized: "Quick")
        case .smooth: String(localized: "Smooth")
        case .slow: String(localized: "Slow")
        }
    }

    /// "0.6 s · Smooth".
    static func readout(_ duration: Double) -> String {
        let nearest = allCases.min { abs($0.duration - duration) < abs($1.duration - duration) } ?? .smooth
        return String(format: "%.1f s · ", duration) + nearest.title
    }
}

/// The recording with the zoom's framing in AF brackets. Clicking or dragging sets a
/// fixed target there.
private struct ZoomMiniMap: View {
    let document: StudioDocument
    let zoom: StudioEdit.ZoomSegment
    @State private var dragging = false

    var body: some View {
        let ratio = document.events.pixelSize.width / max(document.events.pixelSize.height, 1)
        GeometryReader { proxy in
            let size = proxy.size
            let rect = framing
            let frameRect = CGRect(x: rect.minX * size.width, y: rect.minY * size.height, width: rect.width * size.width, height: rect.height * size.height)
            ZStack(alignment: .topLeading) {
                if let frame = document.builder.firstFrame {
                    Image(nsImage: NSImage(cgImage: frame, size: .zero)).resizable().interpolation(.medium)
                } else {
                    Color(white: 0.2)
                }
                // Dims everything outside the framing.
                Rectangle()
                    .fill(.black.opacity(0.45))
                    .reverseMask { Rectangle().frame(width: frameRect.width, height: frameRect.height).offset(x: frameRect.minX, y: frameRect.minY) }
                AFBrackets(length: 12)
                    .stroke(Theme.signal, style: StrokeStyle(lineWidth: 2, lineCap: .square))
                    .frame(width: frameRect.width, height: frameRect.height)
                    .offset(x: frameRect.minX, y: frameRect.minY)
                Text(verbatim: String(format: "%.1f×", zoom.scale))
                    .font(Theme.readout(10))
                    .foregroundStyle(Color(white: 0.08))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 3).fill(Theme.signal))
                    .offset(x: max(0, frameRect.maxX - 34), y: min(size.height - 16, frameRect.maxY + 4))
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if !dragging {
                            dragging = true
                            document.beginInteractiveChange()
                        }
                        let x = min(max(drag.location.x / size.width, 0), 1)
                        let y = min(max(drag.location.y / size.height, 0), 1)
                        document.interactiveChange { edit in edit.updateZoom(zoom.id) { $0.target = .point(x: x, y: y) } }
                    }
                    .onEnded { _ in
                        dragging = false
                        document.endInteractiveChange(String(localized: "Change Zoom Target"))
                    }
            )
        }
        .aspectRatio(ratio, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .help(Text("Click to frame a fixed point"))
        .accessibilityLabel(Text("Zoom target"))
    }

    /// Fully zoomed viewport of the segment, in the middle of its hold.
    private var framing: CGRect {
        let samples = document.events.cursor
        var held = zoom
        held.transition = 0.05
        // Filling, the zoom frames a window of the frame's shape, not of the recording's.
        let extent = StudioLayout(edit: document.edit, source: document.events.pixelSize, shortSide: document.previewShortSide).cropExtent
        let path = ZoomPath(segments: [held], extent: extent) { CursorPath.rawPosition(samples, at: $0) }
        return path.viewport(at: (zoom.start + zoom.end) / 2).rect
    }
}

private extension View {
    /// Masks out `mask` from the view.
    func reverseMask<Mask: View>(@ViewBuilder _ mask: () -> Mask) -> some View {
        self.mask {
            Rectangle().overlay(alignment: .topLeading) { mask().blendMode(.destinationOut) }.compositingGroup()
        }
    }
}

// MARK: - Cursor

private struct CursorTab: View {
    let document: StudioDocument
    private var bind: EditBinding { EditBinding(document: document) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if !document.hasCursor {
                Text("This recording has no pointer data: the cursor can't be redrawn.")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.5))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Toggle(isOn: bind.toggle(\.cursor.visible, String(localized: "Show Cursor"))) { StudioSectionTitle(title: "Show cursor") }
                .toggleStyle(StudioSwitchStyle())
                .disabled(!document.hasCursor)
            Group {
                StudioSliderRow(label: "Size", readout: String(format: "%.1f×", document.edit.cursor.size),
                                value: bind.value(\.cursor.size, String(localized: "Change Cursor Size")), range: StudioEdit.CursorSettings.sizeRange,
                                onEditingChanged: bind.editing(String(localized: "Change Cursor Size")))
                StudioRow(label: "Smoothing") {
                    StudioSegmented(options: [
                        (StudioEdit.Smoothing.off, Text("Off")),
                        (.low, Text("Low")),
                        (.high, Text("High")),
                    ], selection: bind.choice(\.cursor.smoothing, String(localized: "Change Cursor Smoothing")))
                }
                StudioDivider()
                Toggle(isOn: bind.toggle(\.cursor.clickEffect, String(localized: "Change Click Effect"))) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Click effect").font(.system(size: 12))
                        Text("A ring where you click.").font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
                    }
                }
                .toggleStyle(StudioSwitchStyle())
                Toggle(isOn: bind.toggle(\.cursor.hideWhenIdle, String(localized: "Change Idle Cursor"))) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Hide when idle").font(.system(size: 12))
                        Text("Fades out when the pointer rests.").font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
                    }
                }
                .toggleStyle(StudioSwitchStyle())
            }
            .disabled(!document.edit.cursor.visible)
            .opacity(document.edit.cursor.visible ? 1 : 0.4)
            .disabled(!document.hasCursor)
            StudioDivider()
            // Also blurs zoom transitions: offered even without pointer data.
            Toggle(isOn: bind.toggle(\.motionBlur, String(localized: "Change Motion Blur"))) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Motion blur").font(.system(size: 12))
                    Text("Softens fast zooms, pans and pointer moves.").font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
                }
            }
            .toggleStyle(StudioSwitchStyle())
        }
    }
}

// MARK: - Camera

private struct CameraTab: View {
    let document: StudioDocument
    private var bind: EditBinding { EditBinding(document: document) }

    var body: some View {
        if document.hasCamera {
            VStack(alignment: .leading, spacing: 18) {
                Toggle(isOn: bind.toggle(\.camera.visible, String(localized: "Show Camera"))) { StudioSectionTitle(title: "Show camera") }
                    .toggleStyle(StudioSwitchStyle())
                Group {
                    StudioRow(label: "Position") { cornerPicker }
                    StudioSliderRow(label: "Size", readout: "\(Int((document.edit.camera.size * 100).rounded())) %",
                                    value: bind.value(\.camera.size, String(localized: "Resize Camera")), range: StudioEdit.CameraSettings.sizeRange,
                                    onEditingChanged: bind.editing(String(localized: "Resize Camera")))
                    StudioRow(label: "Shape") {
                        StudioSegmented(options: [
                            (StudioEdit.CameraShape.circle, Text("Circle")),
                            (.rounded, Text("Rounded")),
                        ], selection: bind.choice(\.camera.shape, String(localized: "Change Camera Shape")))
                    }
                    StudioDivider()
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Drag across the Camera track to hide the camera for a moment. You can also drag the bubble in the preview.")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.5))
                            .fixedSize(horizontal: false, vertical: true)
                        if case let .hidden(id) = document.selection {
                            Button("Show the Camera Again Here") { document.deleteHiddenRange(id) }
                                .buttonStyle(StudioOutlineButtonStyle())
                        }
                    }
                }
                .disabled(!document.edit.camera.visible)
                .opacity(document.edit.camera.visible ? 1 : 0.4)
            }
        } else {
            Text("This recording has no camera. Choose a camera in the recording bar to appear in a bubble.")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.5))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Four corners; the selected one in signal yellow.
    private var cornerPicker: some View {
        let canvas = document.previewCanvas
        let camera = document.edit.camera
        return Grid(horizontalSpacing: 4, verticalSpacing: 4) {
            ForEach([0.0, 1.0], id: \.self) { row in
                GridRow {
                    ForEach([0.0, 1.0], id: \.self) { column in
                        let target = StudioLayout.snappedCameraCenter(CGPoint(x: column, y: row), size: camera.size, canvas: canvas)
                        let selected = abs(target.x - camera.x) < 0.01 && abs(target.y - camera.y) < 0.01
                        Button {
                            document.change(String(localized: "Move Camera")) {
                                $0.camera.x = Double(target.x)
                                $0.camera.y = Double(target.y)
                            }
                        } label: {
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(selected ? Theme.signal : .white.opacity(0.12))
                                .frame(width: 22, height: 14)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(Self.cornerName(row: row, column: column)))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }
    }

    private static func cornerName(row: Double, column: Double) -> LocalizedStringKey {
        switch (row, column) {
        case (0, 0): "Top left"
        case (0, _): "Top right"
        case (_, 0): "Bottom left"
        default: "Bottom right"
        }
    }
}
