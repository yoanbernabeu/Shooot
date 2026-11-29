import AppKit
import AVFoundation
import Observation

/// Playback position, observed separately so only the readouts and the playhead redraw
/// 60 times a second, not the whole window.
@Observable
final class StudioClock {
    /// Output time (the edited video).
    var outputTime = 0.0
    var isPlaying = false
}

/// A thumbnail of the recording for the timeline's clip track.
struct StudioThumbnail {
    let time: Double
    let image: CGImage
}

/// One open studio project: the edit (with undo), the preview player and the actions of
/// the window. Every change goes through `change` so it is undoable, autosaved and shown
/// in the preview right away.
@Observable
final class StudioDocument {
    enum Selection: Equatable {
        case none
        case clip(UUID)
        case zoom(UUID)
        case hidden(UUID)
        case caption(UUID)
        /// Index in `RecordingEvents.keys`.
        case keystroke(Int)
    }

    enum InspectorTab: String, CaseIterable, Identifiable {
        case style, zoom, cursor, camera, text
        var id: String { rawValue }
    }

    let projectID: UUID
    let bundle: StudioBundle
    let events: RecordingEvents
    let sources: StudioSources
    let createdAt: Date
    let kind: CaptureKind
    /// File name of the plain recording, shown as the title.
    let name: String
    /// Saved recording (for naming the edited export next to it).
    let exportURL: URL?

    private(set) var edit: StudioEdit
    var selection: Selection = .none
    var tab: InspectorTab = .zoom
    var exportSettings: StudioExportSettings {
        didSet { Self.storeExportSettings(exportSettings) }
    }
    var isExportSheetPresented = false
    /// Progress of the running export (sheet) or copy, nil when idle.
    var exportProgress: Double?
    var copyProgress: Double?
    /// Horizontal magnification of the timeline (1 = whole recording fits).
    var timelineZoom: CGFloat = 1
    private(set) var thumbnails: [StudioThumbnail] = []
    /// Bumped on every undo registration, undo and redo (UndoManager isn't observable).
    private(set) var undoRevision = 0

    @ObservationIgnored let clock = StudioClock()
    @ObservationIgnored let player = AVPlayer()
    @ObservationIgnored let undoManager = UndoManager()
    @ObservationIgnored let builder: StudioPlanBuilder
    /// On-device transcription for the captions (Text tab).
    let captionGenerator = CaptionGenerator()
    @ObservationIgnored private var composition: StudioComposition?
    @ObservationIgnored private var planBox: StudioPlanBox?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var rateObserver: NSObjectProtocol?
    @ObservationIgnored private var gestureStart: StudioEdit?
    /// Source time to keep under the playhead once a deferred rebuild happens.
    @ObservationIgnored private var pendingRebuildSource: Double?
    @ObservationIgnored private var planUpdateScheduled = false
    @ObservationIgnored private var isSeeking = false
    @ObservationIgnored private var pendingSeek: Double?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var exportTask: Task<Void, Never>?
    @ObservationIgnored private let writer: StudioEditWriter
    /// Bumped on every change of the edit; compared with what reached the disk.
    @ObservationIgnored private var editRevision = 0
    @ObservationIgnored private var savedRevision = 0
    /// Latest revision handed to the writer (not written yet, or written).
    @ObservationIgnored private var queuedRevision = 0

    var hasUnsavedChanges: Bool { editRevision != savedRevision }

    /// Preview frame rate: zoom and cursor motion stay fluid even on a 30 fps recording.
    static let previewFrameRate = 60

    init(projectID: UUID, project: CaptureProject, bundle: StudioBundle, events: RecordingEvents, edit: StudioEdit?, sources: StudioSources, firstFrame: CGImage?) {
        self.projectID = projectID
        self.bundle = bundle
        self.events = events
        self.sources = sources
        createdAt = project.createdAt
        kind = project.kind
        exportURL = CaptureStore.resolveExport(project)
        name = exportURL?.deletingPathExtension().lastPathComponent ?? String(localized: "Recording")
        exportSettings = Self.storedExportSettings()
        writer = StudioEditWriter(url: bundle.edit, folder: bundle.folder)
        builder = StudioPlanBuilder(events: events, bundle: bundle, sourceDuration: sources.duration, hasCamera: sources.cameraTrack != nil, firstFrame: firstFrame)

        if let edit {
            self.edit = edit
        } else {
            // First opening: whole recording, automatic zooms, the editor's last background.
            var fresh = StudioEdit(sourceDuration: sources.duration)
            let last = Preferences.shared.lastBackground
            if last.preset != .blurred { fresh.style.background = last.preset.rawValue }
            fresh.style.customColor = last.customColor.map { StudioEdit.Color(red: $0.red, green: $0.green, blue: $0.blue) }
            fresh.camera.visible = sources.cameraTrack != nil
            fresh.zoom.segments = AutoZoom.segments(for: events, duration: sources.duration, sensitivity: fresh.zoom.sensitivity)
            self.edit = fresh
        }
        player.actionAtItemEnd = .pause
        startPlayer()
        loadThumbnails()
    }

    // MARK: - Derived

    var timeline: StudioTimeline { StudioTimeline(clips: edit.clips, sourceDuration: sources.duration) }

    var hasCamera: Bool { sources.cameraTrack != nil }
    var hasCursor: Bool { !events.cursor.isEmpty }
    var canUndo: Bool { _ = undoRevision; return undoManager.canUndo }
    var canRedo: Bool { _ = undoRevision; return undoManager.canRedo }

    /// Source time under the playhead.
    var sourceTime: Double { timeline.sourceTime(forOutput: clock.outputTime) }

    /// Short side of the preview frames: sharp in the window, cheap enough for 60 fps.
    var previewShortSide: Int {
        min(1080, max(360, nativeShortSide))
    }

    var nativeShortSide: Int {
        StudioLayout.nativeShortSide(aspect: edit.frame, style: edit.style, source: events.pixelSize, framing: framing)
    }

    /// Fit or Fill, as chosen or as the frame suggests.
    var framing: StudioEdit.Framing { edit.resolvedFraming(source: events.pixelSize) }

    var previewCanvas: CGSize {
        StudioLayout.canvasSize(aspect: edit.frame, style: edit.style, source: events.pixelSize, shortSide: previewShortSide)
    }

    var selectedZoom: StudioEdit.ZoomSegment? {
        guard case let .zoom(id) = selection else { return nil }
        return edit.zoom.segments.first { $0.id == id }
    }

    var selectedClip: StudioEdit.Clip? {
        guard case let .clip(id) = selection else { return nil }
        return timeline.clips.first { $0.id == id }
    }

    // MARK: - Changes

    /// Applies an undoable change. A gesture left open (a drag whose end never came) is
    /// closed first, so its steps don't merge with this change.
    func change(_ name: String, _ body: (inout StudioEdit) -> Void) {
        finishOpenGesture()
        let before = edit
        var updated = edit
        body(&updated)
        guard updated != before else { return }
        edit = updated
        registerUndo(before, name: name)
        didChange(from: before)
    }

    /// Starts a continuous change (drag, slider): one undo step for the whole gesture.
    func beginInteractiveChange() {
        finishOpenGesture()
        gestureStart = edit
    }

    /// Applies a step of a continuous change, without its own undo step. Outside a gesture
    /// (a slider moved with the keyboard or VoiceOver, which never begins one) it is an
    /// ordinary undoable change named `name`.
    func interactiveChange(_ name: String? = nil, _ body: (inout StudioEdit) -> Void) {
        guard gestureStart != nil else { return change(name ?? "", body) }
        let before = edit
        var updated = edit
        body(&updated)
        guard updated != before else { return }
        edit = updated
        didChange(from: before)
    }

    func endInteractiveChange(_ name: String) {
        guard let start = gestureStart else { return }
        gestureStart = nil
        if start != edit { registerUndo(start, name: name) }
        if let source = pendingRebuildSource {
            pendingRebuildSource = nil
            rebuildComposition(keepingSource: source)
        }
    }

    /// Ends a gesture still open: its undo step is registered and a deferred rebuild of the
    /// player happens now.
    private func finishOpenGesture() {
        guard gestureStart != nil else { return }
        endInteractiveChange("")
    }

    private func registerUndo(_ previous: StudioEdit, name: String) {
        undoManager.registerUndo(withTarget: self) { document in
            MainActor.assumeIsolated { document.restore(previous, name: name) }
        }
        undoManager.setActionName(name)
        undoRevision += 1
    }

    /// Undo/redo: swaps the edit and registers the opposite step.
    private func restore(_ previous: StudioEdit, name: String) {
        let current = edit
        edit = previous
        registerUndo(current, name: name)
        validateSelection()
        didChange(from: current)
    }

    func undo() {
        finishOpenGesture()
        guard undoManager.canUndo else { return }
        undoManager.undo()
        undoRevision += 1
    }

    func redo() {
        finishOpenGesture()
        guard undoManager.canRedo else { return }
        undoManager.redo()
        undoRevision += 1
    }

    private func validateSelection() {
        switch selection {
        case let .clip(id) where !timeline.clips.contains(where: { $0.id == id }): selection = .none
        case let .zoom(id) where !edit.zoom.segments.contains(where: { $0.id == id }): selection = .none
        case let .hidden(id) where !edit.camera.hidden.contains(where: { $0.id == id }): selection = .none
        case let .caption(id) where !edit.captions.segments.contains(where: { $0.id == id }): selection = .none
        case let .keystroke(index) where edit.keystrokes.hidden.contains(index): selection = .none
        default: break
        }
    }

    /// Brings the preview up to date with the edit, as cheaply as the change allows.
    private func didChange(from previous: StudioEdit) {
        editRevision += 1
        scheduleSave()
        if previous.clips != edit.clips {
            let source = pendingRebuildSource
                ?? StudioTimeline(clips: previous.clips, sourceDuration: sources.duration).sourceTime(forOutput: clock.outputTime)
            if gestureStart != nil {
                // Trimming by dragging: the timeline follows live, the player is rebuilt
                // once on release (replacing it on every step would stutter).
                pendingRebuildSource = source
            } else {
                pendingRebuildSource = nil
                rebuildComposition(keepingSource: source)
            }
        } else {
            schedulePlanUpdate()
        }
    }

    // MARK: - Preview

    private func startPlayer() {
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 60), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, !self.isSeeking else { return }
                self.clock.outputTime = time.seconds.isFinite ? time.seconds : 0
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] notification in
            let item = (notification.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self, let current = self.player.currentItem, item == ObjectIdentifier(current) else { return }
                self.clock.isPlaying = false
            }
        }
        // Reverse play stopping at the start, or any other stop the player decides itself.
        rateObserver = NotificationCenter.default.addObserver(forName: AVPlayer.rateDidChangeNotification, object: player, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.clock.isPlaying = self.player.rate != 0
            }
        }
        rebuildComposition(keepingSource: 0)
    }

    /// New tracks (clips changed): rebuilds the composition and keeps the playhead on the
    /// same moment of the recording.
    private func rebuildComposition(keepingSource source: Double) {
        let plan = builder.plan(for: edit, shortSide: previewShortSide)
        let box = planBox ?? StudioPlanBox(plan)
        box.plan = plan
        planBox = box
        do {
            let composition = try StudioComposition.build(
                sources: sources, timeline: plan.timeline, audioOffset: events.audioOffset,
                cameraOffset: events.camera?.offset, plan: box, frameRate: Self.previewFrameRate
            )
            self.composition = composition
            let item = AVPlayerItem(asset: composition.asset)
            item.videoComposition = composition.videoComposition
            item.audioTimePitchAlgorithm = .spectral
            let wasPlaying = clock.isPlaying
            player.replaceCurrentItem(with: item)
            let output = plan.timeline.nearestOutputTime(forSource: source)
            seek(output: min(output, max(0, plan.timeline.outputDuration - 0.001)))
            if wasPlaying { player.play() }
        } catch {
            composition = nil
            player.replaceCurrentItem(with: nil)
        }
    }

    /// Style, zoom, cursor or camera change: swaps the plan; a new frame shape also
    /// resizes the video composition. Coalesced to one update per run loop pass.
    private func schedulePlanUpdate() {
        guard !planUpdateScheduled else { return }
        planUpdateScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            planUpdateScheduled = false
            applyPlan()
        }
    }

    private func applyPlan() {
        guard let box = planBox, let composition, let item = player.currentItem else { return }
        let plan = builder.plan(for: edit, shortSide: previewShortSide)
        box.plan = plan
        let sizeChanged = plan.layout.canvas != composition.videoComposition.renderSize
        // While playing, the compositor picks the new plan up on the next frame by itself.
        // Paused (or resized), a new video composition object makes the player draw the
        // current frame again.
        guard sizeChanged || !clock.isPlaying else { return }
        let resized = composition.resized(to: plan.layout.canvas, frameRate: Self.previewFrameRate)
        if sizeChanged { self.composition = resized }
        item.videoComposition = resized.videoComposition
    }

    func togglePlay() {
        if clock.isPlaying {
            player.pause()
            clock.isPlaying = false
        } else {
            let duration = timeline.outputDuration
            if clock.outputTime >= duration - 0.05 { seek(output: 0) }
            player.play()
            clock.isPlaying = true
        }
    }

    func pause() {
        player.pause()
        clock.isPlaying = false
    }

    /// Seeks to output `time`, coalescing rapid requests (scrubbing) so the player always
    /// lands on the latest position without queueing seeks.
    func seek(output time: Double) {
        let target = min(max(0, time), max(0, timeline.outputDuration))
        clock.outputTime = target
        pendingSeek = target
        if !isSeeking { performPendingSeek() }
    }

    private func performPendingSeek() {
        guard let target = pendingSeek else { return }
        pendingSeek = nil
        isSeeking = true
        player.seek(to: StudioComposition.time(target), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                isSeeking = false
                if pendingSeek != nil { performPendingSeek() }
            }
        }
    }

    /// Seeks to the moment showing source `time` (the next kept moment when it was cut).
    func seek(source time: Double) {
        seek(output: timeline.nearestOutputTime(forSource: time))
    }

    /// J / L: plays backwards or forwards, faster on each press (1×, 2×, 4×); the other
    /// direction starts again at 1×. Without reverse playback, J steps back a second.
    func shuttle(forward: Bool) {
        guard let item = player.currentItem else { return }
        let rate = player.rate
        let speeds: [Float] = [1, 2, 4]
        if forward {
            var next = rate > 0 ? speeds.first { $0 > rate + 0.01 } ?? 4 : 1
            if next > 1, !item.canPlayFastForward { next = 1 }
            if rate <= 0, clock.outputTime >= timeline.outputDuration - 0.05 { seek(output: 0) }
            player.rate = next
        } else {
            guard item.canPlayReverse else { return skip(seconds: -1) }
            var next = rate < 0 ? speeds.first { $0 > -rate + 0.01 } ?? 4 : 1
            if next > 1, !item.canPlayFastReverse { next = 1 }
            player.rate = -next
        }
        clock.isPlaying = true
    }

    func step(frames: Int) {
        pause()
        player.currentItem?.step(byCount: frames)
    }

    func skip(seconds: Double) {
        seek(output: clock.outputTime + seconds)
    }

    // MARK: - Thumbnails

    private func loadThumbnails() {
        let asset = sources.screenAsset
        let duration = sources.duration
        guard duration > 0 else { return }
        let count = min(160, max(12, Int(duration)))
        let times = (0..<count).map { duration * (Double($0) + 0.5) / Double(count) }
        Task.detached(priority: .utility) { [weak self] in
            let generator = AVAssetImageGenerator(asset: asset)
            generator.maximumSize = CGSize(width: 192, height: 120)
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
            var batch: [StudioThumbnail] = []
            for await result in generator.images(for: times.map { CMTime(seconds: $0, preferredTimescale: 600) }) {
                guard let image = try? result.image else { continue }
                batch.append(StudioThumbnail(time: result.requestedTime.seconds, image: image))
                if batch.count % 16 == 0 || batch.count == count {
                    let snapshot = batch
                    await MainActor.run { self?.thumbnails = snapshot.sorted { $0.time < $1.time } }
                }
            }
            let snapshot = batch
            await MainActor.run { self?.thumbnails = snapshot.sorted { $0.time < $1.time } }
        }
    }

    // MARK: - Saving

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.8))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    /// Queues a write of `edit.json` (atomic, off the main thread, in order).
    func save() {
        saveTask?.cancel()
        saveTask = nil
        let revision = editRevision
        guard revision != savedRevision, revision != queuedRevision, let data = try? edit.encoded() else { return }
        queuedRevision = revision
        writer.write(data) { [weak self] result in
            Task { @MainActor in self?.didSave(result, revision: revision) }
        }
    }

    private func didSave(_ result: Result<StudioEditWriter.Outcome, Error>, revision: Int) {
        switch result {
        case .success(.written):
            savedRevision = max(savedRevision, revision)
            CaptureStore.shared.markStudioEdited(projectID)
        case .success(.skipped):
            break
        case let .failure(error):
            // A newer save already succeeded: nothing is lost.
            guard revision > savedRevision else { return }
            // Still unsaved: the next change (or closing) tries again.
            if queuedRevision == revision { queuedRevision = savedRevision }
            HUD.shared.show(symbol: "exclamationmark.triangle", title: "Couldn't save the studio edits", detail: error.localizedDescription)
        }
    }

    /// Writes pending edits right away, after the saves still queued, and waits.
    private func saveNow() {
        saveTask?.cancel()
        saveTask = nil
        let revision = editRevision
        guard revision != savedRevision, let data = try? edit.encoded() else { return }
        do {
            guard try writer.writeNow(data) == .written else { return }
            savedRevision = revision
            queuedRevision = revision
            CaptureStore.shared.markStudioEdited(projectID)
        } catch {
            HUD.shared.show(symbol: "exclamationmark.triangle", title: "Couldn't save the studio edits", detail: error.localizedDescription)
        }
    }

    /// Stops playback and observers; saves pending edits right away.
    func close() {
        exportTask?.cancel()
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let rateObserver { NotificationCenter.default.removeObserver(rateObserver) }
        timeObserver = nil
        endObserver = nil
        rateObserver = nil
        captionGenerator.cancel()
        finishOpenGesture()
        saveNow()
        player.replaceCurrentItem(with: nil)
    }

    /// Quitting: saves pending edits now and stops the export and the transcription.
    /// Returns the export still winding down (it removes its temporary file), if any.
    func prepareForQuit() -> Task<Void, Never>? {
        exportTask?.cancel()
        captionGenerator.cancel()
        pause()
        finishOpenGesture()
        saveNow()
        return exportTask
    }

    // MARK: - Export settings

    private static let exportSettingsKey = "studioExportSettings"

    private static func storedExportSettings() -> StudioExportSettings {
        guard let data = UserDefaults.standard.data(forKey: exportSettingsKey),
              let settings = try? JSONDecoder().decode(StudioExportSettings.self, from: data)
        else { return StudioExportSettings() }
        return settings
    }

    private static func storeExportSettings(_ settings: StudioExportSettings) {
        UserDefaults.standard.set(try? JSONEncoder().encode(settings), forKey: exportSettingsKey)
    }

    /// Settings bounded by the source (no 4K for a 1080p recording).
    var effectiveExportSettings: StudioExportSettings {
        var settings = exportSettings
        // A GIF's size follows the GIF recording setting until one is picked here.
        if settings.format == .gif {
            settings.resolution = settings.gifResolution ?? StudioExportSettings.Resolution(gifWidth: Preferences.shared.gifSize.rawValue)
        }
        let available = StudioExportSettings.available(native: nativeShortSide, format: settings.format)
        if !available.contains(settings.resolution) { settings.resolution = available.last ?? .p720 }
        // A GIF can't carry subtitles: they are burned in instead.
        if settings.format == .gif, settings.captions == .srt { settings.captions = .burnedIn }
        return settings
    }

    // MARK: - Export

    /// Renders the edited video with `settings` to `url`. Progress lands in `progress`.
    func render(_ settings: StudioExportSettings, to url: URL, progress: @escaping @MainActor (Double) -> Void) async throws {
        var edit = edit
        if settings.captions != .burnedIn { edit.captions.visible = false }
        let plan = builder.plan(for: edit, shortSide: settings.shortSide)
        let gif = settings.format == .gif
        let composition = try StudioComposition.build(
            sources: sources, timeline: plan.timeline, audioOffset: events.audioOffset,
            cameraOffset: events.camera?.offset, plan: StudioPlanBox(plan),
            frameRate: gif ? Int(RecordingMath.gifFrameRate) : settings.fps, includeAudio: !gif
        )
        // Reported on the main actor at most every half percent (frames arrive much faster).
        let throttle = ProgressThrottle()
        let report: @Sendable (Double) -> Void = { value in
            guard throttle.shouldReport(value) else { return }
            Task { @MainActor in progress(value) }
        }
        let fps = settings.fps
        let work = Task.detached(priority: .userInitiated) {
            if gif {
                try await StudioExporter.exportGIF(composition, to: url, progress: report)
            } else {
                try await StudioExporter.exportMP4(composition, fps: fps, to: url, progress: report)
            }
        }
        try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    /// Exports and delivers like a capture: saved to the captures folder, copied when the
    /// preferences say so, with a HUD to show the file. The original recording is untouched.
    ///
    /// Rendered into a temporary folder and moved into place only once complete, so a
    /// cancelled or failed export (or a quit) never leaves a truncated file behind.
    func export() {
        guard exportTask == nil else { return }
        pause()
        let settings = effectiveExportSettings
        let format: RecordingFormat = settings.format == .gif ? .gif : .mp4
        let name = name
        let subtitles = subtitlesToWrite(settings)
        let work = StudioDelivery.workFolder()
        let rendered = work.appendingPathComponent("export").appendingPathExtension(format.fileExtension)
        exportProgress = 0
        exportTask = Task { [weak self] in
            guard let self else { return }
            defer {
                try? FileManager.default.removeItem(at: work)
                exportTask = nil
                exportProgress = nil
            }
            do {
                try await render(settings, to: rendered) { [weak self] value in
                    if self?.exportProgress != nil { self?.exportProgress = value }
                }
                let srt = try subtitles.flatMap { try Self.writeSubtitles($0.captions, timeline: $0.timeline, nextTo: rendered) }
                try Task.checkCancellation()
                let destination = try StudioDelivery.moveIntoPlace(rendered, subtitles: srt, name: name, format: format)
                isExportSheetPresented = false
                StudioDelivery.deliver(destination)
            } catch is CancellationError {
                return
            } catch {
                HUD.shared.show(symbol: "exclamationmark.triangle", title: "Couldn't export the video", detail: error.localizedDescription)
            }
        }
    }

    /// Captions and timeline to write as an .srt file, taken when the export starts.
    private func subtitlesToWrite(_ settings: StudioExportSettings) -> (captions: [StudioEdit.Caption], timeline: StudioTimeline)? {
        guard settings.format == .mp4, settings.captions == .srt, !edit.captions.segments.isEmpty else { return nil }
        return (edit.captions.segments, timeline)
    }

    func cancelExport() {
        exportTask?.cancel()
    }

    var isExporting: Bool { exportProgress != nil || copyProgress != nil }

    /// Exports with the current settings to a temporary file and copies that file.
    func copy() {
        guard exportTask == nil else { return }
        pause()
        let settings = effectiveExportSettings
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Shooot Studio", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name + " " + String(localized: "edited", comment: "Suffix of a video exported from the Video studio"))
            .appendingPathExtension(settings.format == .gif ? "gif" : "mp4")
        let subtitles = subtitlesToWrite(settings)
        copyProgress = 0
        exportTask = Task { [weak self] in
            guard let self else { return }
            defer {
                exportTask = nil
                copyProgress = nil
            }
            do {
                try await render(settings, to: url) { [weak self] value in
                    if self?.copyProgress != nil { self?.copyProgress = value }
                }
                let srt = try subtitles.flatMap { try Self.writeSubtitles($0.captions, timeline: $0.timeline, nextTo: url) }
                RecordingFiles.copy([url] + (srt.map { [$0] } ?? []))
                HUD.shared.show(symbol: "doc.on.doc", title: "Copied to clipboard")
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: url)
            } catch {
                try? FileManager.default.removeItem(at: url)
                HUD.shared.show(symbol: "exclamationmark.triangle", title: "Couldn't export the video", detail: error.localizedDescription)
            }
        }
    }
}

/// Lets a progress value through only when it moved enough to show.
private nonisolated final class ProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var last = -1.0

    func shouldReport(_ value: Double) -> Bool {
        lock.withLock {
            guard value >= 1 || value - last >= 0.005 else { return false }
            last = value
            return true
        }
    }
}

/// Where an edited video goes, and how it is announced.
enum StudioDelivery {
    /// The captures folder, or a temporary one when saving is off.
    private static var folder: URL {
        if Preferences.shared.saveToFolder { return CaptureOutput.folder }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Shooot Studio", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// A new temporary folder to render into, on the destination's volume when possible
    /// (the final move is then instant).
    static func workFolder() -> URL {
        let manager = FileManager.default
        if let folder = try? manager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true) {
            return folder
        }
        let folder = manager.temporaryDirectory.appendingPathComponent("Shooot Studio \(UUID().uuidString)", isDirectory: true)
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Moves a finished export (and its subtitles) to a free name in the destination folder,
    /// named after the recording with an "edited" suffix. The .srt file keeps the video's name.
    static func moveIntoPlace(_ video: URL, subtitles: URL?, name: String, format: RecordingFormat) throws -> URL {
        let folder = folder
        let manager = FileManager.default
        let base = name + " " + String(localized: "edited", comment: "Suffix of a video exported from the Video studio")
        let fileName = RecordingMath.availableFileName(base: FileNaming.sanitize(base, date: .now), format: format) { candidate in
            let url = folder.appendingPathComponent(candidate)
            return manager.fileExists(atPath: url.path)
                || (subtitles != nil && manager.fileExists(atPath: url.deletingPathExtension().appendingPathExtension("srt").path))
        }
        let destination = folder.appendingPathComponent(fileName)
        try manager.moveItem(at: video, to: destination)
        if let subtitles {
            // The video is what counts: subtitles that can't be moved are left out.
            try? manager.moveItem(at: subtitles, to: destination.deletingPathExtension().appendingPathExtension("srt"))
        }
        return destination
    }

    static func deliver(_ url: URL) {
        let preferences = Preferences.shared
        if preferences.copyToClipboard { RecordingFiles.copy(url) }
        let show = HUD.Action(title: "Show") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        // The real size of what was written, next to where it went.
        let size = ((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize).map {
            ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file)
        }
        if preferences.saveToFolder {
            let folder = CaptureOutput.friendlyPath(url.deletingLastPathComponent())
            HUD.shared.show(
                symbol: "checkmark",
                title: preferences.copyToClipboard ? "Copied and saved" : "Saved",
                detail: [String(localized: "In \(folder)"), size].compactMap { $0 }.joined(separator: " · "),
                action: show,
                duration: 4
            )
        } else if preferences.copyToClipboard {
            HUD.shared.show(symbol: "checkmark", title: "Copied to clipboard", detail: size, action: show, duration: 4)
        } else {
            // Only in the temporary folder (macOS keeps it for days): Show is the way to
            // keep it, so the notice stays up longer.
            HUD.shared.show(
                symbol: "checkmark",
                title: "Exported",
                detail: [String(localized: "Not saved to a folder: use Show to keep it."), size].compactMap { $0 }.joined(separator: " · "),
                action: show,
                duration: 8
            )
        }
    }
}
