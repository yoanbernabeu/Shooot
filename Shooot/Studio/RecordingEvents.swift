import CoreGraphics
import Foundation

/// Where the Video studio keeps a recording's raw tracks, inside the capture bundle.
///
/// ```
/// <id>.shooot/
///   recording.mp4          plain video, delivered right away (cursor, clicks, camera bubble baked in)
///   studio/
///     screen.mp4           same capture without cursor, click rings or camera bubble; no audio
///     camera.mov           webcam, when the camera was on (no audio)
///     events.json          `RecordingEvents`
///     cursors/<n>.png      cursor images referenced by `RecordingEvents.cursorImages`
///     edit.json            studio edits (`StudioEdit`), absent until the studio saves once
/// ```
///
/// A recording without a `studio/` folder (GIF, older versions, studio data turned off)
/// simply can't be opened in the studio.
nonisolated enum StudioFiles {
    static let folder = "studio"
    static let screen = "screen.mp4"
    static let camera = "camera.mov"
    static let events = "events.json"
    static let cursors = "cursors"
    static let edit = "edit.json"
}

/// Everything recorded next to the video, used by the studio to redraw the cursor,
/// place automatic zooms and show keystrokes.
///
/// Times are seconds from the first frame of `studio/screen.mp4` (source time).
/// Positions are normalised in the recorded content: (0, 0) top-left, (1, 1) bottom-right.
/// They may fall slightly outside 0...1 when the pointer leaves the recorded area.
nonisolated struct RecordingEvents: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version = RecordingEvents.currentVersion
    /// Recorded content, in points (area, window or display size).
    var pointSize: CGSize
    /// Pixel size of `studio/screen.mp4`.
    var pixelSize: CGSize
    /// Pointer samples, about 120 per second while it moves, ordered by time.
    var cursor: [CursorSample] = []
    var clicks: [Click] = []
    /// Keystrokes, only when "Show keystrokes" was on. Never the characters typed:
    /// plain typing is a `typing` span, only shortcuts and special keys are named.
    var keys: [Keystroke] = []
    /// Distinct cursor shapes seen during the recording.
    var cursorImages: [CursorImage] = []
    /// The camera file, when the camera was on.
    var camera: CameraTrack?
    /// Source time at which `recording.mp4` starts. The studio takes its audio tracks
    /// (computer audio, microphone) from that file, shifted by this offset.
    var audioOffset: Double = 0

    init(pointSize: CGSize, pixelSize: CGSize) {
        self.pointSize = pointSize
        self.pixelSize = pixelSize
    }

    struct CursorSample: Codable, Equatable, Sendable {
        var t: Double
        var x: Double
        var y: Double
        /// Index in `cursorImages`; `nil` = unchanged since the previous sample (or the arrow).
        var image: Int?
    }

    struct Click: Codable, Equatable, Sendable {
        enum Button: String, Codable, Sendable { case left, right, other }
        var t: Double
        var x: Double
        var y: Double
        var button: Button = .left
        /// Mouse-up time, for drags (`nil` = released right away).
        var end: Double?
    }

    struct Keystroke: Codable, Equatable, Sendable {
        enum Kind: String, Codable, Sendable {
            /// A shortcut with modifiers, e.g. "⌘K", "⇧⌘4".
            case shortcut
            /// A named key without modifiers, e.g. "↩", "⎋", "⌫", "Tab".
            case special
            /// Plain typing between `t` and `end`; the characters are never recorded.
            case typing
        }
        var t: Double
        var kind: Kind
        /// What to display ("⌘K"); empty for `typing`.
        var label: String = ""
        /// End of a `typing` span.
        var end: Double?
    }

    struct CursorImage: Codable, Equatable, Sendable {
        /// File name in `studio/cursors/`.
        var file: String
        /// Size in points.
        var size: CGSize
        /// Hot spot in points, from the image's top-left corner.
        var hotSpot: CGPoint
    }

    struct CameraTrack: Codable, Equatable, Sendable {
        /// Source time (screen clock) of the camera file's first frame.
        var offset: Double
        /// Pixel size of `studio/camera.mov`.
        var pixelSize: CGSize
        /// The live preview was mirrored; the file is not.
        var mirrored: Bool
        /// Device name, for display only.
        var deviceName: String?
    }
}

extension RecordingEvents {
    static func load(from url: URL) throws -> RecordingEvents {
        try JSONDecoder().decode(RecordingEvents.self, from: Data(contentsOf: url))
    }

    func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}
