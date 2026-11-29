import SwiftUI

/// Bottom timeline, in source time: ruler, Clip track (thumbnails, cuts, speeds, trims),
/// Zoom, Camera, Captions and Keys tracks, with the playhead. Edits go through the document
/// so they are undoable.
struct StudioTimelineView: View {
    @Bindable var document: StudioDocument
    @State private var pinchBase: CGFloat?
    @State private var scrollPosition = ScrollPosition(edge: .leading)
    /// Visible part of the tracks (x offset and width), to follow the playhead.
    @State private var visible: ClosedRange<CGFloat> = 0...0

    static let inset: CGFloat = 8

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Rectangle().fill(.white.opacity(0.06)).frame(height: 1)
            HStack(spacing: 0) {
                labels
                Rectangle().fill(.white.opacity(0.06)).frame(width: 1)
                GeometryReader { proxy in
                    let width = max(proxy.size.width - Self.inset * 2, 1) * document.timelineZoom + Self.inset * 2
                    ScrollView(.horizontal) {
                        TimelineTracks(document: document, width: width)
                            .frame(width: width, height: proxy.size.height)
                    }
                    .scrollPosition($scrollPosition)
                    .onScrollGeometryChange(for: ClosedRange<CGFloat>.self) { geometry in
                        geometry.contentOffset.x...(geometry.contentOffset.x + geometry.containerSize.width)
                    } action: { _, range in
                        visible = range
                    }
                    .background {
                        PlayheadFollower(document: document, clock: document.clock, width: width, visible: visible, position: $scrollPosition)
                    }
                    .scrollIndicators(document.timelineZoom > 1 ? .automatic : .never)
                    .gesture(
                        MagnifyGesture()
                            .onChanged { value in
                                let base = pinchBase ?? document.timelineZoom
                                pinchBase = base
                                document.timelineZoom = min(max(base * value.magnification, 1), 40)
                            }
                            .onEnded { _ in pinchBase = nil }
                    )
                }
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            ToolbarButton(title: "Split", key: "S", help: "Split the clip at the playhead") { document.splitAtPlayhead() }
            ToolbarButton(title: "Speed", key: "R", help: "Change the speed of the selected clip") { document.cycleSpeed() }
            ToolbarButton(title: "Add zoom", key: "Z", help: "Add a zoom at the playhead") { document.addZoom(at: document.sourceTime) }
            ToolbarButton(title: "Delete", key: "⌫", help: "Delete the selection") { document.deleteSelection() }
                .disabled(document.selection == .none)
            Spacer()
            Text("Raw \(StudioTimecode.precise(document.sources.duration)) · Final \(StudioTimecode.precise(document.timeline.outputDuration))")
                .font(Theme.readout(11, .regular))
                .foregroundStyle(.white.opacity(0.45))
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
    }

    private var labels: some View {
        VStack(alignment: .leading, spacing: 0) {
            TrackLabel(title: "Clip", height: TrackMetrics.clipHeight)
            TrackLabel(title: "Zoom", height: TrackMetrics.zoomHeight)
            if document.hasCamera { TrackLabel(title: "Camera", height: TrackMetrics.cameraHeight) }
            TrackLabel(title: "Captions", height: TrackMetrics.textHeight)
            if document.hasKeystrokes { TrackLabel(title: "Keys", height: TrackMetrics.textHeight) }
            Spacer(minLength: 0)
        }
        .padding(.top, TrackMetrics.rulerHeight)
        .frame(width: 96, alignment: .leading)
    }
}

enum TrackMetrics {
    static let rulerHeight: CGFloat = 22
    static let clipHeight: CGFloat = 50
    static let zoomHeight: CGFloat = 34
    static let cameraHeight: CGFloat = 30
    static let textHeight: CGFloat = 30
    static var zoomTop: CGFloat { rulerHeight + clipHeight }
    static var cameraTop: CGFloat { zoomTop + zoomHeight }
    static func captionsTop(hasCamera: Bool) -> CGFloat { cameraTop + (hasCamera ? cameraHeight : 0) }
    static func keysTop(hasCamera: Bool) -> CGFloat { captionsTop(hasCamera: hasCamera) + textHeight }
}

/// Scrolls the zoomed-in timeline during playback so the playhead stays in view (a page
/// at a time, like an editing app). Reads the clock on its own so only it updates 60 times
/// a second.
private struct PlayheadFollower: View {
    let document: StudioDocument
    let clock: StudioClock
    let width: CGFloat
    let visible: ClosedRange<CGFloat>
    @Binding var position: ScrollPosition

    var body: some View {
        Color.clear
            .onChange(of: clock.outputTime) { _, time in
                guard clock.isPlaying, document.timelineZoom > 1, visible.upperBound > visible.lowerBound else { return }
                let duration = max(document.sources.duration, 0.01)
                let x = StudioTimelineView.inset + CGFloat(document.timeline.sourceTime(forOutput: time) / duration) * (width - StudioTimelineView.inset * 2)
                let span = visible.upperBound - visible.lowerBound
                guard x < visible.lowerBound + 8 || x > visible.upperBound - 8 else { return }
                // Forwards: the playhead goes back near the left edge; backwards: near the right.
                let target = x > visible.upperBound - 8 ? x - span * 0.1 : x - span * 0.9
                position.scrollTo(x: min(max(0, target), max(0, width - span)))
            }
    }
}

private struct TrackLabel: View {
    let title: LocalizedStringKey
    let height: CGFloat
    var body: some View {
        Text(title)
            .font(.system(size: 11))
            .foregroundStyle(.white.opacity(0.55))
            .padding(.leading, 14)
            .frame(height: height)
    }
}

private struct ToolbarButton: View {
    let title: LocalizedStringKey
    let key: String
    let help: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                Text(verbatim: key).font(Theme.readout(11, .medium)).opacity(0.45)
            }
        }
        .buttonStyle(StudioOutlineButtonStyle(height: 22))
        .help(Text(help))
    }
}

// MARK: - Tracks

private struct TimelineTracks: View {
    let document: StudioDocument
    let width: CGFloat

    @State private var scrubbing = false

    private var duration: Double { max(document.sources.duration, 0.01) }
    private var pixelsPerSecond: CGFloat { (width - StudioTimelineView.inset * 2) / CGFloat(duration) }

    private func x(_ time: Double) -> CGFloat { StudioTimelineView.inset + CGFloat(time) * pixelsPerSecond }
    private func time(_ x: CGFloat) -> Double { min(max(Double((x - StudioTimelineView.inset) / pixelsPerSecond), 0), duration) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Ruler and Clip track: click or drag to scrub.
            Color.clear
                .frame(width: width, height: TrackMetrics.rulerHeight + TrackMetrics.clipHeight)
                .contentShape(Rectangle())
                .gesture(scrub)
            Ruler(duration: duration, pixelsPerSecond: pixelsPerSecond)
                .frame(width: width, height: TrackMetrics.rulerHeight)
                .allowsHitTesting(false)
            ClipTrack(document: document, pixelsPerSecond: pixelsPerSecond, x: x, time: time)
                .frame(width: width, height: TrackMetrics.clipHeight)
                .offset(y: TrackMetrics.rulerHeight)
            ZoomTrack(document: document, width: width, x: x, time: time)
                .frame(width: width, height: TrackMetrics.zoomHeight)
                .offset(y: TrackMetrics.zoomTop)
            if document.hasCamera {
                CameraTrack(document: document, width: width, x: x, time: time)
                    .frame(width: width, height: TrackMetrics.cameraHeight)
                    .offset(y: TrackMetrics.cameraTop)
            }
            CaptionsTrack(document: document, width: width, x: x, time: time)
                .frame(width: width, height: TrackMetrics.textHeight)
                .offset(y: TrackMetrics.captionsTop(hasCamera: document.hasCamera))
            if document.hasKeystrokes {
                KeysTrack(document: document, width: width, x: x, time: time)
                    .frame(width: width, height: TrackMetrics.textHeight)
                    .offset(y: TrackMetrics.keysTop(hasCamera: document.hasCamera))
            }
            Playhead(document: document, clock: document.clock, x: x)
                .allowsHitTesting(false)
        }
        .frame(width: width, alignment: .topLeading)
        .coordinateSpace(.named(TimelineSpace.name))
    }

    private var scrub: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(TimelineSpace.name))
            .onChanged { drag in
                if !scrubbing {
                    scrubbing = true
                    document.pause()
                    document.selection = .none
                }
                document.seek(source: time(drag.location.x))
            }
            .onEnded { _ in scrubbing = false }
    }
}

enum TimelineSpace {
    static let name = "studio.timeline"
}

private struct Ruler: View {
    let duration: Double
    let pixelsPerSecond: CGFloat

    var body: some View {
        Canvas { context, size in
            let step = StudioTimecode.rulerStep(pixelsPerSecond: Double(pixelsPerSecond))
            let minor = step / 5
            var t = 0.0
            while t <= duration + 1e-6 {
                let x = StudioTimelineView.inset + CGFloat(t) * pixelsPerSecond
                let major = abs((t / step).rounded() - t / step) < 1e-6
                let height: CGFloat = major ? 6 : 3
                context.fill(Path(CGRect(x: x, y: size.height - height, width: 1, height: height)), with: .color(.white.opacity(major ? 0.25 : 0.12)))
                if major {
                    let label = Text(verbatim: StudioTimecode.ruler(t)).font(Theme.readout(10, .regular)).foregroundStyle(.white.opacity(0.4))
                    context.draw(label, at: CGPoint(x: x, y: 5), anchor: .topLeading)
                }
                t += minor
            }
        }
    }
}

// MARK: Clip track

private struct ClipTrack: View {
    let document: StudioDocument
    let pixelsPerSecond: CGFloat
    let x: (Double) -> CGFloat
    let time: (CGFloat) -> Double

    @State private var dragging = false
    @State private var scrubbing = false

    private let top: CGFloat = 6
    private let height: CGFloat = 38

    var body: some View {
        let timeline = document.timeline
        ZStack(alignment: .topLeading) {
            Canvas { context, size in
                draw(timeline: timeline, in: &context, size: size)
            }
            .allowsHitTesting(false)
            ForEach(timeline.clips) { clip in
                clipHitArea(clip)
            }
        }
    }

    private func draw(timeline: StudioTimeline, in context: inout GraphicsContext, size: CGSize) {
        // Removed parts (cuts, trims): hatched.
        for range in timeline.removedRanges {
            let rect = CGRect(x: x(range.lowerBound), y: top, width: max(x(range.upperBound) - x(range.lowerBound), 1), height: height)
            let shape = Path(roundedRect: rect.insetBy(dx: 1, dy: 0), cornerRadius: 5)
            context.drawLayer { layer in
                layer.clip(to: shape)
                var hatch = Path()
                var offset = rect.minX - rect.height
                while offset < rect.maxX {
                    hatch.move(to: CGPoint(x: offset, y: rect.maxY))
                    hatch.addLine(to: CGPoint(x: offset + rect.height, y: rect.minY))
                    offset += 9
                }
                layer.stroke(hatch, with: .color(.white.opacity(0.06)), lineWidth: 4)
            }
            context.stroke(shape, with: .color(.white.opacity(0.14)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }

        let thumbnails = document.thumbnails
        let aspect = document.events.pixelSize.width / max(document.events.pixelSize.height, 1)
        let tileWidth = max(24, height * aspect)
        let typing = document.events.keys.filter { $0.kind == .typing }
        for (index, clip) in timeline.clips.enumerated() {
            let rect = CGRect(x: x(clip.start) + 1, y: top, width: max(x(clip.end) - x(clip.start) - 2, 2), height: height)
            let shape = Path(roundedRect: rect, cornerRadius: 5)
            let fast = abs(clip.speed - 1) > 1e-6
            context.fill(shape, with: .color(fast ? StudioColors.fastClip : StudioColors.clip))
            // Thumbnail strip, tiled at source positions.
            context.drawLayer { layer in
                layer.clip(to: shape)
                if fast { layer.opacity = 0.35 }
                var tileX = x(clip.start) - (x(clip.start) - StudioTimelineView.inset).truncatingRemainder(dividingBy: tileWidth)
                while tileX < rect.maxX {
                    let center = time(tileX + tileWidth / 2)
                    if let thumbnail = Self.nearest(thumbnails, to: center) {
                        layer.draw(Image(decorative: thumbnail.image, scale: 1), in: CGRect(x: tileX, y: top, width: tileWidth, height: height))
                    } else {
                        layer.fill(Path(CGRect(x: tileX, y: top, width: tileWidth, height: height)), with: .color(Int(tileX / tileWidth) % 2 == 0 ? StudioColors.clipAlt : StudioColors.clip))
                    }
                    layer.fill(Path(CGRect(x: tileX + tileWidth - 1, y: top, width: 1, height: height)), with: .color(.black.opacity(0.25)))
                    tileX += tileWidth
                }
            }
            if fast {
                let isTyping = typing.contains { $0.t < clip.end && ($0.end ?? $0.t) > clip.start }
                let label = Self.speedLabel(clip.speed) + (isTyping ? " · " + String(localized: "typing") : "")
                context.draw(Text(verbatim: label).font(Theme.readout(11)).foregroundStyle(.white.opacity(0.85)), at: CGPoint(x: rect.midX, y: rect.midY))
            }
            let selected = document.selection == .clip(clip.id)
            context.stroke(shape, with: .color(selected ? Theme.signal : .white.opacity(0.14)), lineWidth: selected ? 1.5 : 1)
            // Split point between two touching clips.
            if index > 0, abs(timeline.clips[index - 1].end - clip.start) < 1e-6 {
                context.fill(Path(CGRect(x: x(clip.start) - 1, y: top, width: 2, height: height)), with: .color(.white.opacity(0.5)))
            }
        }
    }

    static func speedLabel(_ speed: Double) -> String {
        speed == speed.rounded() ? "\(Int(speed))×" : String(format: "%.1f×", speed)
    }

    /// Hit areas: tap selects (and seeks), edges trim.
    private func clipHitArea(_ clip: StudioEdit.Clip) -> some View {
        let left = x(clip.start), right = x(clip.end)
        let handle: CGFloat = min(8, (right - left) / 3)
        return ZStack(alignment: .topLeading) {
            Color.clear
                .frame(width: max(right - left, 1), height: height)
                .contentShape(Rectangle())
                .gesture(
                    // Click selects the clip; dragging along it scrubs.
                    DragGesture(minimumDistance: 0, coordinateSpace: .named(TimelineSpace.name))
                        .onChanged { drag in
                            if !scrubbing {
                                scrubbing = true
                                document.pause()
                                document.selection = .clip(clip.id)
                            }
                            document.seek(source: time(drag.location.x))
                        }
                        .onEnded { _ in scrubbing = false }
                )
            edge(clip, leading: true).offset(x: 0)
            edge(clip, leading: false).offset(x: max(right - left - handle, 0))
        }
        .offset(x: left, y: top)
        .accessibilityElement()
        .accessibilityLabel(Text("Clip \(StudioTimecode.precise(clip.start)) to \(StudioTimecode.precise(clip.end))"))
        .accessibilityValue(Text(verbatim: Self.speedLabel(clip.speed)))
        .accessibilityAddTraits(document.selection == .clip(clip.id) ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { document.selection = .clip(clip.id) }
    }

    private func edge(_ clip: StudioEdit.Clip, leading: Bool) -> some View {
        let width: CGFloat = min(8, (x(clip.end) - x(clip.start)) / 3)
        return Color.clear
            .frame(width: max(width, 2), height: height)
            .contentShape(Rectangle())
            .pointerStyle(.frameResize(position: leading ? .leading : .trailing))
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named(TimelineSpace.name))
                    .onChanged { drag in
                        if !dragging {
                            dragging = true
                            document.pause()
                            document.beginInteractiveChange()
                            document.selection = .clip(clip.id)
                        }
                        document.moveClipEdge(clip.id, leading: leading, to: time(drag.location.x))
                    }
                    .onEnded { _ in
                        dragging = false
                        document.endInteractiveChange(String(localized: "Trim Clip"))
                    }
            )
    }

    static func nearest(_ thumbnails: [StudioThumbnail], to time: Double) -> StudioThumbnail? {
        guard !thumbnails.isEmpty else { return nil }
        var low = 0, high = thumbnails.count - 1
        while low < high {
            let mid = (low + high) / 2
            if thumbnails[mid].time < time { low = mid + 1 } else { high = mid }
        }
        if low > 0, abs(thumbnails[low - 1].time - time) < abs(thumbnails[low].time - time) { return thumbnails[low - 1] }
        return thumbnails[low]
    }
}

// MARK: Zoom track

private struct ZoomTrack: View {
    let document: StudioDocument
    let width: CGFloat
    let x: (Double) -> CGFloat
    let time: (CGFloat) -> Double

    @State private var drag: DragState?

    private struct DragState {
        var id: UUID
        var mode: Mode
        /// Pointer time minus the zoom start, when moving.
        var grab: Double
        enum Mode { case move, leading, trailing }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .frame(width: width, height: TrackMetrics.zoomHeight)
                .contentShape(Rectangle())
                .gesture(
                    SpatialTapGesture(count: 2, coordinateSpace: .named(TimelineSpace.name)).onEnded { tap in
                        document.addZoom(at: time(tap.location.x))
                    }
                )
                .simultaneousGesture(
                    SpatialTapGesture(coordinateSpace: .named(TimelineSpace.name)).onEnded { tap in
                        document.selection = .none
                        document.seek(source: time(tap.location.x))
                    }
                )
                .help(Text("Double-click to add a zoom"))
            ForEach(document.edit.zoom.segments) { segment in
                segmentView(segment)
            }
        }
    }

    private func segmentView(_ segment: StudioEdit.ZoomSegment) -> some View {
        let selected = document.selection == .zoom(segment.id)
        let left = x(segment.start), segmentWidth = max(x(segment.end) - left, 6)
        let handle = min(7, segmentWidth / 3)
        let label = String(format: "%.1f×", segment.scale) + (selected && segment.target.isCursor ? " · " + String(localized: "follow") : "")
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        return ZStack(alignment: .leading) {
            shape.fill(selected ? Theme.signal.opacity(0.14) : .white.opacity(0.08))
            shape.strokeBorder(selected ? Theme.signal : .white.opacity(0.16), lineWidth: selected ? 1.5 : 1)
            Text(verbatim: label)
                .font(Theme.readout(11, selected ? .semibold : .medium))
                .foregroundStyle(selected ? Theme.signal : .white.opacity(0.75))
                .lineLimit(1)
                .padding(.leading, 8)
                .frame(width: segmentWidth, alignment: .leading)
                .clipped()
        }
        .frame(width: segmentWidth, height: 24)
        .contentShape(Rectangle())
        .gesture(dragGesture(segment, mode: .move))
        .simultaneousGesture(TapGesture().onEnded {
            document.selection = .zoom(segment.id)
            document.tab = .zoom
        })
        .overlay(alignment: .leading) {
            Color.clear.frame(width: handle).contentShape(Rectangle())
                .pointerStyle(.frameResize(position: .leading))
                .gesture(dragGesture(segment, mode: .leading))
        }
        .overlay(alignment: .trailing) {
            Color.clear.frame(width: handle).contentShape(Rectangle())
                .pointerStyle(.frameResize(position: .trailing))
                .gesture(dragGesture(segment, mode: .trailing))
        }
        .offset(x: left, y: 5)
        .accessibilityElement()
        .accessibilityLabel(Text("Zoom \(String(format: "%.1f×", segment.scale))"))
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { document.selection = .zoom(segment.id) }
    }

    private func dragGesture(_ segment: StudioEdit.ZoomSegment, mode: DragState.Mode) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named(TimelineSpace.name))
            .onChanged { value in
                let pointer = time(value.location.x)
                if drag?.id != segment.id {
                    drag = DragState(id: segment.id, mode: mode, grab: time(value.startLocation.x) - segment.start)
                    document.pause()
                    document.beginInteractiveChange()
                    document.selection = .zoom(segment.id)
                    document.tab = .zoom
                }
                guard let state = drag else { return }
                switch state.mode {
                case .move: document.moveZoom(segment.id, to: pointer - state.grab)
                case .leading: document.resizeZoom(segment.id, leading: true, to: pointer)
                case .trailing: document.resizeZoom(segment.id, leading: false, to: pointer)
                }
            }
            .onEnded { _ in
                let name = drag?.mode == .move ? String(localized: "Move Zoom") : String(localized: "Resize Zoom")
                drag = nil
                document.endInteractiveChange(name)
            }
    }
}

// MARK: Camera track

private struct CameraTrack: View {
    let document: StudioDocument
    let width: CGFloat
    let x: (Double) -> CGFloat
    let time: (CGFloat) -> Double

    @State private var creating: UUID?

    var body: some View {
        let hidden = document.edit.camera.hidden
        let visible = Self.visibleRanges(hidden: hidden, duration: document.sources.duration)
        ZStack(alignment: .topLeading) {
            Color.clear
                .frame(width: width, height: TrackMetrics.cameraHeight)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 3, coordinateSpace: .named(TimelineSpace.name))
                        .onChanged { drag in
                            let id = creating ?? UUID()
                            if creating == nil {
                                creating = id
                                document.pause()
                                document.beginInteractiveChange()
                            }
                            document.dragHiddenRange(id: id, from: time(drag.startLocation.x), to: time(drag.location.x))
                        }
                        .onEnded { _ in
                            if let id = creating { document.finishHiddenRange(id: id) }
                            creating = nil
                        }
                )
                .simultaneousGesture(
                    SpatialTapGesture(coordinateSpace: .named(TimelineSpace.name)).onEnded { tap in
                        document.selection = .none
                        document.seek(source: time(tap.location.x))
                    }
                )
                .help(Text("Drag to hide the camera"))
            ForEach(Array(visible.enumerated()), id: \.offset) { _, range in
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(.white.opacity(document.edit.camera.visible ? 0.12 : 0.05))
                    .frame(width: max(x(range.upperBound) - x(range.lowerBound) - 2, 1), height: 14)
                    .offset(x: x(range.lowerBound) + 1, y: 8)
                    .allowsHitTesting(false)
            }
            ForEach(hidden) { range in
                let selected = document.selection == .hidden(range.id)
                let rangeWidth = max(x(range.end) - x(range.start) - 2, 4)
                ZStack {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(selected ? Theme.signal : .white.opacity(0.18), style: StrokeStyle(lineWidth: selected ? 1.5 : 1, dash: selected ? [] : [3, 3]))
                    if rangeWidth > 50 {
                        Text("hidden").font(.system(size: 10)).foregroundStyle(selected ? Theme.signal : .white.opacity(0.4))
                    }
                }
                .frame(width: rangeWidth, height: 14)
                .contentShape(Rectangle())
                .onTapGesture {
                    document.selection = .hidden(range.id)
                    document.tab = .camera
                }
                .offset(x: x(range.start) + 1, y: 8)
                .accessibilityElement()
                .accessibilityLabel(Text("Camera hidden"))
                .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
            }
        }
    }

    static func visibleRanges(hidden: [StudioEdit.SourceRange], duration: Double) -> [ClosedRange<Double>] {
        var ranges: [ClosedRange<Double>] = []
        var cursor = 0.0
        for range in hidden.sorted(by: { $0.start < $1.start }) {
            if range.start > cursor { ranges.append(cursor...range.start) }
            cursor = max(cursor, range.end)
        }
        if duration > cursor { ranges.append(cursor...duration) }
        return ranges
    }
}

// MARK: Playhead

private struct Playhead: View {
    let document: StudioDocument
    let clock: StudioClock
    let x: (Double) -> CGFloat

    var body: some View {
        let position = x(document.timeline.sourceTime(forOutput: clock.outputTime))
        ZStack(alignment: .topLeading) {
            Rectangle().fill(.white).frame(width: 1).frame(maxHeight: .infinity)
                .offset(x: position)
            Text(verbatim: StudioTimecode.short(clock.outputTime))
                .font(Theme.readout(10, .bold))
                .foregroundStyle(Color(white: 0.08))
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 3).fill(.white))
                .fixedSize()
                .alignmentGuide(.leading) { $0.width / 2 }
                .offset(x: position, y: 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
