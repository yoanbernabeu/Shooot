import Foundation

/// Keystroke and caption settings of a studio project. Captions are kept in source time,
/// like everything else in `StudioEdit`, so cuts and speed changes never shift them.
nonisolated extension StudioEdit {
    /// Where an overlay sits in the recording area.
    enum OverlayPosition: String, Codable, CaseIterable, Identifiable, Sendable {
        case bottom, top
        var id: String { rawValue }
    }

    enum OverlaySize: String, Codable, CaseIterable, Identifiable, Sendable {
        case small, medium, large
        var id: String { rawValue }
    }

    // MARK: - Keystrokes

    struct KeystrokeSettings: Codable, Equatable, Sendable {
        /// Only has an effect when keystrokes were recorded.
        var visible = true
        var position: OverlayPosition = .bottom
        var size: OverlaySize = .medium
        /// A discreet "typing…" badge while plain typing happens (the characters are never known).
        var showTyping = false
        /// Indices in `RecordingEvents.keys` the user removed from the video.
        var hidden: [Int] = []

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            visible = c.tolerant(Bool.self, .visible) ?? true
            position = c.tolerant(OverlayPosition.self, .position) ?? .bottom
            size = c.tolerant(OverlaySize.self, .size) ?? .medium
            showTyping = c.tolerant(Bool.self, .showTyping) ?? false
            hidden = Array(Set(c.lossy(Int.self, .hidden) ?? [])).sorted()
        }
    }

    // MARK: - Captions

    struct CaptionSettings: Codable, Equatable, Sendable {
        var visible = true
        var position: OverlayPosition = .bottom
        var size: OverlaySize = .medium
        /// Language the captions were transcribed in (BCP 47), for display and regeneration.
        var locale: String?
        /// Ordered, never overlapping.
        var segments: [Caption] = []

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            visible = c.tolerant(Bool.self, .visible) ?? true
            position = c.tolerant(OverlayPosition.self, .position) ?? .bottom
            size = c.tolerant(OverlaySize.self, .size) ?? .medium
            locale = c.tolerant(String.self, .locale)
            segments = (c.lossy(Caption.self, .segments) ?? []).filter { $0.end > $0.start }.sorted { $0.start < $1.start }
        }
    }

    /// One caption on screen: a sentence or part of one, at most two short lines.
    struct Caption: Codable, Equatable, Identifiable, Sendable {
        var id = UUID()
        /// Source range, in seconds.
        var start: Double
        var end: Double
        var text: String

        /// Shortest caption the editor lets you make.
        static let minimumDuration = 0.3

        init(id: UUID = UUID(), start: Double, end: Double, text: String) {
            self.id = id
            self.start = start
            self.end = end
            self.text = text
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = c.tolerant(UUID.self, .id) ?? UUID()
            start = try c.decode(Double.self, forKey: .start)
            end = try c.decode(Double.self, forKey: .end)
            text = c.tolerant(String.self, .text) ?? ""
        }

        var duration: Double { end - start }
    }
}
