import CoreGraphics
import Foundation
import Testing

@Suite struct StudioEditTests {
    @Test func roundTrips() throws {
        var edit = StudioEdit(sourceDuration: 42)
        edit.frame = .vertical
        edit.style.background = "ocean"
        edit.style.customColor = StudioEdit.Color(red: 0.1, green: 0.2, blue: 0.3)
        edit.clips = [StudioEdit.Clip(start: 0, end: 10), StudioEdit.Clip(start: 12, end: 40, speed: 2)]
        edit.zoom.sensitivity = .lively
        edit.zoom.segments = [
            StudioEdit.ZoomSegment(start: 2, end: 5, scale: 2.2, target: .point(x: 0.25, y: 0.75), manual: true),
            StudioEdit.ZoomSegment(start: 8, end: 11),
        ]
        edit.cursor.size = 2.5
        edit.cursor.smoothing = .high
        edit.camera.shape = .rounded
        edit.camera.hidden = [StudioEdit.SourceRange(start: 3, end: 7)]
        let decoded = try JSONDecoder().decode(StudioEdit.self, from: edit.encoded())
        #expect(decoded == edit)
    }

    @Test func emptyObjectGivesDefaults() throws {
        let decoded = try JSONDecoder().decode(StudioEdit.self, from: Data("{}".utf8))
        #expect(decoded == StudioEdit())
        #expect(decoded.version == StudioEdit.currentVersion)
    }

    @Test func unknownAndBrokenFieldsAreTolerated() throws {
        let json = """
        {
          "version": 7,
          "frame": "cinemascope",
          "futureFeature": {"anything": [1, 2, 3]},
          "style": {"padding": "wide", "shadow": 4, "background": "night"},
          "clips": [{"start": 4, "end": 2}, {"start": 0, "end": 3, "speed": -1}, {"end": 9}],
          "zoom": {"automatic": false, "segments": [{"start": 1, "end": 2, "scale": 99, "target": {"weird": {}}}]},
          "cursor": {"size": 0.2, "smoothing": "ultra"},
          "camera": {"x": 3, "size": 2, "hidden": [{"start": 5, "end": 6}]}
        }
        """
        let edit = try JSONDecoder().decode(StudioEdit.self, from: Data(json.utf8))
        #expect(edit.version == 7)
        #expect(edit.frame == .wide)
        #expect(edit.style.background == "night")
        #expect(edit.style.padding == 0.07)
        #expect(edit.style.shadow == 1)
        // The inverted clip is dropped, the invalid speed falls back to 1, the incomplete one is skipped.
        #expect(edit.clips.count == 1)
        #expect(edit.clips.first?.start == 0 && edit.clips.first?.speed == 1)
        #expect(edit.zoom.automatic == false)
        #expect(edit.zoom.segments.first?.scale == StudioEdit.ZoomSegment.scaleRange.upperBound)
        #expect(edit.zoom.segments.first?.target == .cursor)
        #expect(edit.cursor.size == 1)
        #expect(edit.cursor.smoothing == .low)
        #expect(edit.camera.x == 1)
        #expect(edit.camera.size == StudioEdit.CameraSettings.sizeRange.upperBound)
        #expect(edit.camera.hidden.count == 1)
    }

    @Test func validClipsSurviveASingleBrokenOne() throws {
        let json = #"{"clips": [{"start": 0, "end": 3, "speed": -1}, {"start": 5, "end": 8, "speed": 2}]}"#
        let edit = try JSONDecoder().decode(StudioEdit.self, from: Data(json.utf8))
        #expect(edit.clips.count == 2)
        #expect(edit.clips[0].speed == 1)
        #expect(edit.clips[1].speed == 2)
    }

    @Test func zoomTargetEncodingIsStable() throws {
        let point = try JSONDecoder().decode(StudioEdit.ZoomTarget.self, from: JSONEncoder().encode(StudioEdit.ZoomTarget.point(x: 0.1, y: 0.9)))
        #expect(point == .point(x: 0.1, y: 0.9))
        let cursor = try JSONDecoder().decode(StudioEdit.ZoomTarget.self, from: JSONEncoder().encode(StudioEdit.ZoomTarget.cursor))
        #expect(cursor == .cursor)
    }

    @Test func cameraHiddenRanges() {
        var camera = StudioEdit.CameraSettings()
        camera.hidden = [StudioEdit.SourceRange(start: 2, end: 4)]
        #expect(!camera.isHidden(at: 1.9))
        #expect(camera.isHidden(at: 2))
        #expect(!camera.isHidden(at: 4))
    }
}
