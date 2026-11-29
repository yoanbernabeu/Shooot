import CoreGraphics
import Foundation

/// Everything the Video studio lets the user change, stored in `studio/edit.json`.
///
/// All times are **source time** (seconds in `studio/screen.mp4`), so cutting or speeding up
/// a clip never moves a zoom, a camera range or a caption. `StudioTimeline` maps
/// source time to output time.
///
/// Decoding is tolerant: every field falls back to its default when it is missing or
/// unreadable, so a newer or older `edit.json` still opens (fields such as keystrokes or
/// captions were added without bumping anything here).
nonisolated struct StudioEdit: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version = StudioEdit.currentVersion
    var frame: FrameAspect = .wide
    /// How the recording sits in the frame, as chosen by the user; nil follows
    /// `automaticFraming` (Fill only when the frame and the recording disagree strongly).
    var framing: Framing?
    var style = Style()
    /// Kept parts of the recording, ordered, never overlapping. Gaps between clips are cuts;
    /// a first clip starting after 0 or a last clip ending before the end are trims.
    var clips: [Clip] = []
    var zoom = ZoomSettings()
    var cursor = CursorSettings()
    var camera = CameraSettings()
    var keystrokes = KeystrokeSettings()
    var captions = CaptionSettings()
    /// Blurs fast zooms, pans and pointer moves a little, like a real camera would.
    var motionBlur = true

    init() {}

    /// A fresh edit for a recording: one clip covering everything.
    init(sourceDuration: Double) {
        clips = [Clip(start: 0, end: max(0, sourceDuration))]
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = c.tolerant(Int.self, .version) ?? StudioEdit.currentVersion
        frame = c.tolerant(FrameAspect.self, .frame) ?? .wide
        framing = c.tolerant(Framing.self, .framing)
        style = c.tolerant(Style.self, .style) ?? Style()
        clips = (c.lossy(Clip.self, .clips) ?? []).filter { $0.end > $0.start }.sorted { $0.start < $1.start }
        zoom = c.tolerant(ZoomSettings.self, .zoom) ?? ZoomSettings()
        cursor = c.tolerant(CursorSettings.self, .cursor) ?? CursorSettings()
        camera = c.tolerant(CameraSettings.self, .camera) ?? CameraSettings()
        keystrokes = c.tolerant(KeystrokeSettings.self, .keystrokes) ?? KeystrokeSettings()
        captions = c.tolerant(CaptionSettings.self, .captions) ?? CaptionSettings()
        motionBlur = c.tolerant(Bool.self, .motionBlur) ?? true
    }

    // MARK: - Frame

    /// Shape of the exported video.
    enum FrameAspect: String, Codable, CaseIterable, Identifiable, Sendable {
        case wide, vertical, square, original

        var id: String { rawValue }

        /// Width / height, or nil to follow the recording.
        var ratio: Double? {
            switch self {
            case .wide: 16.0 / 9
            case .vertical: 9.0 / 16
            case .square: 1
            case .original: nil
            }
        }

        var title: String {
            switch self {
            case .wide: "16:9"
            case .vertical: "9:16"
            case .square: "1:1"
            case .original: String(localized: "Original")
            }
        }
    }

    /// Fit shows the whole recording inside the frame; Fill crops it to the frame's shape
    /// and moves the crop with the action (a landscape recording in a vertical frame).
    enum Framing: String, Codable, CaseIterable, Identifiable, Sendable {
        case fit, fill
        var id: String { rawValue }
    }

    /// The framing in effect for a recording of `source` size. "Original" always fits:
    /// the frame already has the recording's shape.
    func resolvedFraming(source: CGSize) -> Framing {
        guard frame != .original else { return .fit }
        return framing ?? Self.automaticFraming(frame: frame, source: source)
    }

    /// Fill when the frame's orientation is the opposite of a clearly landscape or clearly
    /// portrait recording (9:16 for a screen, 16:9 for a phone-shaped window): fitting
    /// would leave a thin strip in a sea of background. Fit otherwise.
    static func automaticFraming(frame: FrameAspect, source: CGSize) -> Framing {
        guard let ratio = frame.ratio, source.width > 0, source.height > 0 else { return .fit }
        let sourceRatio = source.width / source.height
        let landscapeInPortrait = ratio < 1 && sourceRatio > 1.2
        let portraitInLandscape = ratio > 1 && sourceRatio < 1 / 1.2
        return landscapeInPortrait || portraitInLandscape ? .fill : .fit
    }

    /// Staging around the recording. The background reuses the editor's presets
    /// (`BackgroundPreset` raw values) so captures and videos share the same look.
    struct Style: Codable, Equatable, Sendable {
        /// `BackgroundPreset.rawValue`.
        var background = "graphite"
        /// Solid color picked by the user; overrides the preset.
        var customColor: Color?
        /// Margin around the recording, as a fraction of the frame's shorter side.
        var padding = 0.07
        /// Corner radius in points of a 1080-pixel-tall frame (scaled with the output).
        var cornerRadius = 12.0
        /// Shadow intensity, 0…1.
        var shadow = 0.6

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            background = c.tolerant(String.self, .background) ?? "graphite"
            customColor = c.tolerant(Color.self, .customColor)
            padding = min(max(c.tolerant(Double.self, .padding) ?? 0.07, 0), 0.3)
            cornerRadius = max(c.tolerant(Double.self, .cornerRadius) ?? 12, 0)
            shadow = min(max(c.tolerant(Double.self, .shadow) ?? 0.6, 0), 1)
        }
    }

    /// sRGB color, 0…1.
    struct Color: Codable, Equatable, Sendable {
        var red: Double
        var green: Double
        var blue: Double
    }

    // MARK: - Clips

    struct Clip: Codable, Equatable, Identifiable, Sendable {
        var id = UUID()
        /// Source range kept, in seconds.
        var start: Double
        var end: Double
        /// Playback speed: 1, 1.5, 2 or 4.
        var speed: Double = 1

        static let speeds: [Double] = [1, 1.5, 2, 4]

        init(id: UUID = UUID(), start: Double, end: Double, speed: Double = 1) {
            self.id = id
            self.start = start
            self.end = end
            self.speed = speed
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = c.tolerant(UUID.self, .id) ?? UUID()
            start = try c.decode(Double.self, forKey: .start)
            end = try c.decode(Double.self, forKey: .end)
            let speed = c.tolerant(Double.self, .speed) ?? 1
            self.speed = speed.isFinite && speed > 0 ? min(max(speed, 0.25), 16) : 1
        }

        var sourceDuration: Double { end - start }
        var outputDuration: Double { (end - start) / speed }
    }

    // MARK: - Zoom

    struct ZoomSettings: Codable, Equatable, Sendable {
        /// Zooms placed from clicks and typing; turning it off keeps only manual zooms.
        var automatic = true
        var sensitivity: Sensitivity = .balanced
        var segments: [ZoomSegment] = []

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            automatic = c.tolerant(Bool.self, .automatic) ?? true
            sensitivity = c.tolerant(Sensitivity.self, .sensitivity) ?? .balanced
            segments = (c.lossy(ZoomSegment.self, .segments) ?? []).filter { $0.end > $0.start }.sorted { $0.start < $1.start }
        }
    }

    enum Sensitivity: String, Codable, CaseIterable, Identifiable, Sendable {
        case calm, balanced, lively
        var id: String { rawValue }
    }

    struct ZoomSegment: Codable, Equatable, Identifiable, Sendable {
        var id = UUID()
        var start: Double
        var end: Double
        /// Magnification, 1.1…4.
        var scale: Double = 1.8
        var target: ZoomTarget = .cursor
        /// Duration of the ease in and of the ease out, in seconds.
        var transition: Double = 0.6
        /// Placed or edited by the user: automatic regeneration never touches it.
        var manual = false

        static let scaleRange: ClosedRange<Double> = 1.1...4

        init(id: UUID = UUID(), start: Double, end: Double, scale: Double = 1.8, target: ZoomTarget = .cursor, transition: Double = 0.6, manual: Bool = false) {
            self.id = id
            self.start = start
            self.end = end
            self.scale = scale
            self.target = target
            self.transition = transition
            self.manual = manual
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = c.tolerant(UUID.self, .id) ?? UUID()
            start = try c.decode(Double.self, forKey: .start)
            end = try c.decode(Double.self, forKey: .end)
            scale = min(max(c.tolerant(Double.self, .scale) ?? 1.8, Self.scaleRange.lowerBound), Self.scaleRange.upperBound)
            target = c.tolerant(ZoomTarget.self, .target) ?? .cursor
            transition = min(max(c.tolerant(Double.self, .transition) ?? 0.6, 0.1), 2)
            manual = c.tolerant(Bool.self, .manual) ?? false
        }

        var duration: Double { end - start }
    }

    /// What a zoom frames: the moving pointer, or a fixed point of the recording.
    enum ZoomTarget: Codable, Equatable, Sendable {
        case cursor
        /// Normalised point in the recording, top-left origin.
        case point(x: Double, y: Double)

        var isCursor: Bool { self == .cursor }
    }

    // MARK: - Cursor

    struct CursorSettings: Codable, Equatable, Sendable {
        var visible = true
        /// Multiplier of the recorded cursor size, 1…3.
        var size = 1.5
        var smoothing: Smoothing = .low
        var clickEffect = true
        var hideWhenIdle = false

        static let sizeRange: ClosedRange<Double> = 1...3

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            visible = c.tolerant(Bool.self, .visible) ?? true
            size = min(max(c.tolerant(Double.self, .size) ?? 1.5, Self.sizeRange.lowerBound), Self.sizeRange.upperBound)
            smoothing = c.tolerant(Smoothing.self, .smoothing) ?? .low
            clickEffect = c.tolerant(Bool.self, .clickEffect) ?? true
            hideWhenIdle = c.tolerant(Bool.self, .hideWhenIdle) ?? false
        }
    }

    enum Smoothing: String, Codable, CaseIterable, Identifiable, Sendable {
        case off, low, high
        var id: String { rawValue }
    }

    // MARK: - Camera

    struct CameraSettings: Codable, Equatable, Sendable {
        var visible = true
        /// Center of the bubble, normalised in the frame (top-left origin). Snapped to corners by the UI.
        var x = 0.12
        var y = 0.82
        /// Bubble diameter as a fraction of the frame's shorter side.
        var size = 0.24
        var shape: CameraShape = .circle
        /// Source ranges during which the camera is hidden.
        var hidden: [SourceRange] = []

        static let sizeRange: ClosedRange<Double> = 0.12...0.45

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            visible = c.tolerant(Bool.self, .visible) ?? true
            x = min(max(c.tolerant(Double.self, .x) ?? 0.12, 0), 1)
            y = min(max(c.tolerant(Double.self, .y) ?? 0.82, 0), 1)
            size = min(max(c.tolerant(Double.self, .size) ?? 0.24, Self.sizeRange.lowerBound), Self.sizeRange.upperBound)
            shape = c.tolerant(CameraShape.self, .shape) ?? .circle
            hidden = (c.lossy(SourceRange.self, .hidden) ?? []).filter { $0.end > $0.start }.sorted { $0.start < $1.start }
        }

        /// Whether the camera is hidden at `time` (source).
        func isHidden(at time: Double) -> Bool {
            hidden.contains { time >= $0.start && time < $0.end }
        }
    }

    enum CameraShape: String, Codable, CaseIterable, Identifiable, Sendable {
        case circle, rounded
        var id: String { rawValue }
    }

    struct SourceRange: Codable, Equatable, Identifiable, Sendable {
        var id = UUID()
        var start: Double
        var end: Double

        init(id: UUID = UUID(), start: Double, end: Double) {
            self.id = id
            self.start = start
            self.end = end
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = c.tolerant(UUID.self, .id) ?? UUID()
            start = try c.decode(Double.self, forKey: .start)
            end = try c.decode(Double.self, forKey: .end)
        }
    }
}

nonisolated extension StudioEdit {
    static func load(from url: URL) throws -> StudioEdit {
        try JSONDecoder().decode(StudioEdit.self, from: Data(contentsOf: url))
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return try encoder.encode(self)
    }
}

extension KeyedDecodingContainer {
    /// The value for `key`, or nil when it is missing or can't be decoded.
    nonisolated func tolerant<T: Decodable>(_ type: T.Type, _ key: Key) -> T? {
        (try? decodeIfPresent(type, forKey: key)) ?? nil
    }

    /// The readable elements of the array for `key`: one broken element doesn't lose the others.
    nonisolated func lossy<T: Decodable>(_ type: T.Type, _ key: Key) -> [T]? {
        tolerant([Lossy<T>].self, key)?.compactMap(\.value)
    }
}

/// Decodes to nil instead of failing.
private nonisolated struct Lossy<T: Decodable>: Decodable {
    let value: T?

    init(from decoder: Decoder) throws {
        value = try? T(from: decoder)
    }
}
