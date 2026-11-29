import AppKit
import Observation

/// State of the on-device transcription behind "Generate Captions".
@Observable
final class CaptionGenerator {
    enum State: Equatable {
        case idle
        case preparing
        case downloading(Double)
        case transcribing(Double)
    }

    private(set) var state: State = .idle
    /// Languages the transcriber supports, loaded when the Text tab first shows.
    private(set) var locales: [Locale] = []
    /// Chosen language (BCP 47); remembered for the next projects.
    var localeID: String? {
        didSet { UserDefaults.standard.set(localeID, forKey: Self.localeKey) }
    }
    let isAvailable = CaptionTranscriber.isAvailable

    @ObservationIgnored fileprivate var task: Task<Void, Never>?
    @ObservationIgnored private var loadedLocales = false

    private static let localeKey = "studioCaptionLocale"

    init() {
        localeID = UserDefaults.standard.string(forKey: Self.localeKey)
    }

    var isRunning: Bool { state != .idle }

    var locale: Locale? {
        localeID.flatMap { id in locales.first { $0.identifier(.bcp47) == id } }
    }

    func loadLocales() async {
        guard isAvailable, !loadedLocales else { return }
        loadedLocales = true
        let supported = await CaptionTranscriber.supportedLocales()
        locales = supported
        if locale == nil {
            localeID = await CaptionTranscriber.defaultLocale(among: supported)?.identifier(.bcp47)
        }
    }

    fileprivate func update(_ phase: CaptionTranscriber.Phase) {
        // Late progress from a finished or cancelled run is ignored.
        guard task != nil else { return }
        switch phase {
        case let .downloading(value): state = .downloading(value)
        case let .transcribing(value): state = .transcribing(value)
        }
    }

    fileprivate func start(_ task: Task<Void, Never>) {
        state = .preparing
        self.task = task
    }

    fileprivate func finish() {
        task = nil
        state = .idle
    }

    func cancel() {
        task?.cancel()
    }
}

/// Captions and keystrokes: generation, editing from the Text tab and the timeline.
extension StudioDocument {
    var hasKeystrokes: Bool { !events.keys.isEmpty }
    var hasAudio: Bool { !sources.audioTracks.isEmpty }

    var selectedCaption: StudioEdit.Caption? {
        guard case let .caption(id) = selection else { return nil }
        return edit.captions.segments.first { $0.id == id }
    }

    // MARK: - Generation

    /// Transcribes the recording's sound on this Mac and replaces the captions (one undo step).
    func generateCaptions() {
        let generator = captionGenerator
        guard !generator.isRunning, let locale = generator.locale else { return }
        guard hasAudio else {
            return HUD.shared.show(symbol: "waveform.slash", title: "No sound to transcribe", detail: CaptionTranscriber.Failure.noAudio.localizedDescription)
        }
        pause()
        let recording = bundle.recording, offset = events.audioOffset, duration = sources.duration
        generator.start(Task { [weak self] in
            defer { generator.finish() }
            do {
                let words = try await CaptionTranscriber.transcribe(recording: recording, offset: offset, locale: locale) { phase in
                    Task { @MainActor in generator.update(phase) }
                }
                let captions = CaptionSegmenter.captions(from: words.filter { $0.end > 0 && $0.start < duration })
                guard let self, !Task.isCancelled else { return }
                guard !captions.isEmpty else {
                    return HUD.shared.show(symbol: "waveform", title: "No speech found", detail: String(localized: "Nothing was said in this language, or the sound is too quiet."))
                }
                change(String(localized: "Generate Captions")) {
                    $0.captions.segments = captions
                    $0.captions.visible = true
                    $0.captions.locale = locale.identifier(.bcp47)
                }
                selection = .none
            } catch is CancellationError {
                return
            } catch {
                // Stopping the analyzer may surface as its own error rather than a cancellation.
                guard !Task.isCancelled else { return }
                HUD.shared.show(symbol: "exclamationmark.triangle", title: "Couldn't generate captions", detail: error.localizedDescription)
            }
        })
    }

    // MARK: - Editing

    /// Adds a caption at source `time`, in the free room around it, ready to be typed.
    func addCaption(at time: Double) {
        let segments = edit.captions.segments
        guard !segments.contains(where: { time >= $0.start && time < $0.end }) else { return NSSound.beep() }
        let previous = segments.last { $0.end <= time }?.end ?? 0
        let next = segments.first { $0.start >= time }?.start ?? sources.duration
        let start = max(previous, time)
        let end = min(next, start + 2)
        guard end - start >= StudioEdit.Caption.minimumDuration else { return NSSound.beep() }
        let caption = StudioEdit.Caption(start: start, end: end, text: String(localized: "New caption"))
        change(String(localized: "Add Caption")) {
            $0.captions.segments.append(caption)
            $0.captions.segments.sort { $0.start < $1.start }
        }
        selectCaption(caption.id)
    }

    func setCaptionText(_ id: UUID, _ text: String) {
        change(String(localized: "Edit Caption")) { edit in
            guard let index = edit.captions.segments.firstIndex(where: { $0.id == id }) else { return }
            edit.captions.segments[index].text = text
        }
    }

    /// Moves a caption's start or end by `delta` seconds, between its neighbours.
    func nudgeCaption(_ id: UUID, leading: Bool, by delta: Double) {
        guard let caption = edit.captions.segments.first(where: { $0.id == id }) else { return }
        beginInteractiveChange()
        resizeCaption(id, leading: leading, to: (leading ? caption.start : caption.end) + delta)
        endInteractiveChange(String(localized: "Adjust Caption Timing"))
    }

    func deleteCaption(_ id: UUID) {
        change(String(localized: "Delete Caption")) { $0.captions.segments.removeAll { $0.id == id } }
        if selection == .caption(id) { selection = .none }
    }

    /// Moves a caption (drag), keeping its length, between its neighbours.
    func moveCaption(_ id: UUID, to start: Double) {
        let segments = edit.captions.segments
        guard let index = segments.firstIndex(where: { $0.id == id }) else { return }
        let length = segments[index].duration
        let lower = index > 0 ? segments[index - 1].end : 0
        let upper = index + 1 < segments.count ? segments[index + 1].start : sources.duration
        guard upper - lower >= length else { return }
        let clamped = min(max(start, lower), upper - length)
        interactiveChange { edit in
            edit.captions.segments[index].start = clamped
            edit.captions.segments[index].end = clamped + length
        }
    }

    /// Moves one edge of a caption (drag), between its neighbours.
    func resizeCaption(_ id: UUID, leading: Bool, to time: Double) {
        let segments = edit.captions.segments
        guard let index = segments.firstIndex(where: { $0.id == id }) else { return }
        let caption = segments[index]
        let minimum = StudioEdit.Caption.minimumDuration
        if leading {
            let lower = index > 0 ? segments[index - 1].end : 0
            let start = min(max(time, lower), caption.end - minimum)
            interactiveChange { $0.captions.segments[index].start = start }
        } else {
            let upper = index + 1 < segments.count ? segments[index + 1].start : sources.duration
            let end = max(min(time, upper), caption.start + minimum)
            interactiveChange { $0.captions.segments[index].end = end }
        }
    }

    func selectCaption(_ id: UUID) {
        selection = .caption(id)
        tab = .text
    }

    // MARK: - Keystrokes

    /// Removes one keystroke from the video (it stays in the recording's data).
    func hideKeystroke(_ index: Int) {
        change(String(localized: "Hide Keystroke")) {
            guard !$0.keystrokes.hidden.contains(index) else { return }
            $0.keystrokes.hidden.append(index)
            $0.keystrokes.hidden.sort()
        }
        if selection == .keystroke(index) { selection = .none }
    }

    func showAllKeystrokes() {
        change(String(localized: "Show All Keystrokes")) { $0.keystrokes.hidden = [] }
    }

    // MARK: - Subtitles file

    /// Writes the captions as an .srt file next to `video`, in the edited video's time.
    /// Returns its URL, or nil when no caption is left after the cuts.
    static func writeSubtitles(_ captions: [StudioEdit.Caption], timeline: StudioTimeline, nextTo video: URL) throws -> URL? {
        let text = SRTWriter.srt(captions, timeline: timeline)
        guard !text.isEmpty else { return nil }
        let url = video.deletingPathExtension().appendingPathExtension("srt")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
