import AppKit

extension StudioEdit {
    /// Edits one zoom; any edit makes it manual, so automatic regeneration keeps it.
    mutating func updateZoom(_ id: UUID, _ body: (inout ZoomSegment) -> Void) {
        guard let index = zoom.segments.firstIndex(where: { $0.id == id }) else { return }
        body(&zoom.segments[index])
        zoom.segments[index].manual = true
    }
}

/// The editing actions of the window (timeline toolbar, inspector, keyboard).
extension StudioDocument {
    /// Shortest zoom the timeline lets you make.
    static let minimumZoom = 0.5

    // MARK: - Zoom

    func setAutomaticZoom(_ enabled: Bool) {
        let generated = AutoZoom.segments(for: events, duration: sources.duration, sensitivity: edit.zoom.sensitivity)
        change(enabled ? String(localized: "Turn On Automatic Zoom") : String(localized: "Turn Off Automatic Zoom")) {
            $0.zoom.automatic = enabled
            $0.zoom.segments = AutoZoom.regenerate($0.zoom.segments, automatic: generated, enabled: enabled)
        }
        validateZoomSelection()
    }

    func setZoomSensitivity(_ sensitivity: StudioEdit.Sensitivity) {
        let generated = AutoZoom.segments(for: events, duration: sources.duration, sensitivity: sensitivity)
        change(String(localized: "Change Zoom Sensitivity")) {
            $0.zoom.sensitivity = sensitivity
            $0.zoom.segments = AutoZoom.regenerate($0.zoom.segments, automatic: generated, enabled: $0.zoom.automatic)
        }
        validateZoomSelection()
    }

    /// Drops the user's version of a zoom and lets automatic zooms fill its place again.
    func resetZoomToAutomatic(_ id: UUID) {
        let generated = AutoZoom.segments(for: events, duration: sources.duration, sensitivity: edit.zoom.sensitivity)
        let segment = edit.zoom.segments.first { $0.id == id }
        change(String(localized: "Reset Zoom")) {
            $0.zoom.segments.removeAll { $0.id == id }
            $0.zoom.segments = AutoZoom.regenerate($0.zoom.segments, automatic: generated, enabled: $0.zoom.automatic)
        }
        // Selects the automatic zoom that replaced it, if any.
        if let segment, let replacement = edit.zoom.segments.first(where: { !$0.manual && $0.start < segment.end && segment.start < $0.end }) {
            selection = .zoom(replacement.id)
        } else {
            selection = .none
        }
    }

    func deleteZoom(_ id: UUID) {
        change(String(localized: "Delete Zoom")) { $0.zoom.segments.removeAll { $0.id == id } }
        if selection == .zoom(id) { selection = .none }
    }

    /// Adds a manual zoom starting at source `time`, in the free room around it.
    func addZoom(at time: Double) {
        let segments = edit.zoom.segments
        let duration = sources.duration
        guard !segments.contains(where: { time >= $0.start && time < $0.end }) else { return NSSound.beep() }
        let next = segments.first { $0.start >= time }?.start ?? duration
        let previous = segments.last { $0.end <= time }?.end ?? 0
        var start = max(previous, time)
        let end = min(next, start + 2.5)
        if end - start < Self.minimumZoom { start = max(previous, end - 2.5) }
        guard end - start >= Self.minimumZoom else { return NSSound.beep() }
        let segment = StudioEdit.ZoomSegment(
            start: start, end: end,
            scale: AutoZoom.Tuning.for(edit.zoom.sensitivity).scale,
            target: hasCursor ? .cursor : .point(x: 0.5, y: 0.5),
            manual: true
        )
        change(String(localized: "Add Zoom")) {
            $0.zoom.segments.append(segment)
            $0.zoom.segments.sort { $0.start < $1.start }
        }
        selection = .zoom(segment.id)
        tab = .zoom
    }

    /// Where a zoom switching to "Fixed" points: where the pointer was in its middle.
    func defaultFixedTarget(for segment: StudioEdit.ZoomSegment) -> StudioEdit.ZoomTarget {
        let point = CursorPath.rawPosition(events.cursor, at: (segment.start + segment.end) / 2) ?? CGPoint(x: 0.5, y: 0.5)
        return .point(x: min(max(point.x, 0), 1), y: min(max(point.y, 0), 1))
    }

    /// Moves a zoom (drag), keeping its length, between its neighbours.
    func moveZoom(_ id: UUID, to start: Double) {
        guard let index = edit.zoom.segments.firstIndex(where: { $0.id == id }) else { return }
        let segments = edit.zoom.segments
        let length = segments[index].duration
        let lower = index > 0 ? segments[index - 1].end : 0
        let upper = index + 1 < segments.count ? segments[index + 1].start : sources.duration
        let clamped = min(max(start, lower), upper - length)
        guard upper - lower >= length else { return }
        interactiveChange { edit in edit.updateZoom(id) { $0.start = clamped; $0.end = clamped + length } }
    }

    /// Moves one edge of a zoom (drag).
    func resizeZoom(_ id: UUID, leading: Bool, to time: Double) {
        guard let index = edit.zoom.segments.firstIndex(where: { $0.id == id }) else { return }
        let segments = edit.zoom.segments
        let segment = segments[index]
        if leading {
            let lower = index > 0 ? segments[index - 1].end : 0
            let start = min(max(time, lower), segment.end - Self.minimumZoom)
            interactiveChange { edit in edit.updateZoom(id) { $0.start = start } }
        } else {
            let upper = index + 1 < segments.count ? segments[index + 1].start : sources.duration
            let end = max(min(time, upper), segment.start + Self.minimumZoom)
            interactiveChange { edit in edit.updateZoom(id) { $0.end = end } }
        }
    }

    private func validateZoomSelection() {
        if case let .zoom(id) = selection, !edit.zoom.segments.contains(where: { $0.id == id }) { selection = .none }
    }

    // MARK: - Clips

    /// Splits the clip under the playhead.
    func splitAtPlayhead() {
        let time = sourceTime
        var timeline = timeline
        guard timeline.split(atSource: time) else { return NSSound.beep() }
        change(String(localized: "Split")) { $0.clips = timeline.clips }
        if let index = timeline.clipIndex(atSource: time) { selection = .clip(timeline.clips[index].id) }
    }

    /// Next speed preset for the selected clip, or the clip under the playhead.
    func cycleSpeed() {
        let timeline = timeline
        let id = selectedClip?.id ?? timeline.clipIndex(atSource: sourceTime).map { timeline.clips[$0].id }
        guard let id, let clip = timeline.clips.first(where: { $0.id == id }) else { return NSSound.beep() }
        setSpeed(StudioTimeline.nextSpeed(after: clip.speed), clipID: id)
        selection = .clip(id)
    }

    func setSpeed(_ speed: Double, clipID: UUID) {
        var timeline = timeline
        timeline.setSpeed(speed, clipID: clipID)
        change(String(localized: "Change Speed")) { $0.clips = timeline.clips }
    }

    /// Removes a clip (it becomes a cut). The last clip can't go: there would be no video.
    func deleteClip(_ id: UUID) {
        guard timeline.clips.count > 1 else { return NSSound.beep() }
        var timeline = timeline
        timeline.deleteClip(id: id)
        change(String(localized: "Delete Clip")) { $0.clips = timeline.clips }
        if selection == .clip(id) { selection = .none }
    }

    /// Drag of a clip edge: trims or restores (interactive).
    func moveClipEdge(_ id: UUID, leading: Bool, to time: Double) {
        var timeline = timeline
        timeline.moveEdge(clipID: id, leading: leading, to: time)
        interactiveChange { $0.clips = timeline.clips }
    }

    // MARK: - Camera

    /// Starts or extends a hidden camera range while dragging on the Camera track.
    func dragHiddenRange(id: UUID, from start: Double, to end: Double) {
        let lower = max(0, min(start, end)), upper = min(sources.duration, max(start, end))
        interactiveChange { edit in
            if let index = edit.camera.hidden.firstIndex(where: { $0.id == id }) {
                edit.camera.hidden[index].start = lower
                edit.camera.hidden[index].end = upper
            } else {
                edit.camera.hidden.append(StudioEdit.SourceRange(id: id, start: lower, end: upper))
            }
        }
    }

    /// Ends a hidden-range drag: too short is dropped, overlapping ranges are merged.
    func finishHiddenRange(id: UUID) {
        interactiveChange { edit in
            edit.camera.hidden.removeAll { $0.id == id && $0.end - $0.start < 0.2 }
            edit.camera.hidden = Self.merged(edit.camera.hidden, keeping: id)
        }
        endInteractiveChange(String(localized: "Hide Camera"))
        selection = edit.camera.hidden.contains { $0.id == id } ? .hidden(id) : .none
    }

    func deleteHiddenRange(_ id: UUID) {
        change(String(localized: "Show Camera")) { $0.camera.hidden.removeAll { $0.id == id } }
        if selection == .hidden(id) { selection = .none }
    }

    private static func merged(_ ranges: [StudioEdit.SourceRange], keeping id: UUID) -> [StudioEdit.SourceRange] {
        var result: [StudioEdit.SourceRange] = []
        for range in ranges.sorted(by: { $0.start < $1.start }) {
            if var last = result.last, range.start <= last.end {
                last.end = max(last.end, range.end)
                if range.id == id { last.id = id }
                result[result.count - 1] = last
            } else {
                result.append(range)
            }
        }
        return result
    }

    // MARK: - Selection

    /// Delete key: removes what is selected.
    func deleteSelection() {
        switch selection {
        case let .clip(id): deleteClip(id)
        case let .zoom(id): deleteZoom(id)
        case let .hidden(id): deleteHiddenRange(id)
        case let .caption(id): deleteCaption(id)
        case let .keystroke(index): hideKeystroke(index)
        case .none: NSSound.beep()
        }
    }

    func zoomTimeline(by factor: CGFloat) {
        timelineZoom = min(max(timelineZoom * factor, 1), 40)
    }
}
