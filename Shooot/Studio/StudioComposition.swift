import AVFoundation
import Foundation

/// Files of a studio project inside its capture bundle.
nonisolated struct StudioBundle: Equatable, Sendable {
    /// `<id>.shooot/studio/`
    let folder: URL
    /// `<id>.shooot/recording.mp4`: its audio is used by the studio.
    let recording: URL

    var screen: URL { folder.appendingPathComponent(StudioFiles.screen) }
    var camera: URL { folder.appendingPathComponent(StudioFiles.camera) }
    var events: URL { folder.appendingPathComponent(StudioFiles.events) }
    var cursors: URL { folder.appendingPathComponent(StudioFiles.cursors, isDirectory: true) }
    var edit: URL { folder.appendingPathComponent(StudioFiles.edit) }

    /// A bundle is usable once the screen track and the events exist.
    var isComplete: Bool {
        FileManager.default.fileExists(atPath: screen.path) && FileManager.default.fileExists(atPath: events.path)
    }
}

/// The media of a studio project, loaded once: tracks and durations.
nonisolated final class StudioSources: @unchecked Sendable {
    let screenAsset: AVURLAsset
    let screenTrack: AVAssetTrack
    /// Duration of `screen.mp4`, the source timeline.
    let duration: Double
    /// Frame rate of the recording (for stepping frame by frame).
    let frameRate: Double
    /// Tracks only keep a weak reference to their asset: the assets are retained here.
    private let otherAssets: [AVURLAsset]
    let cameraTrack: AVAssetTrack?
    let cameraDuration: Double
    let audioTracks: [AVAssetTrack]
    let audioDuration: Double

    enum Failure: LocalizedError {
        case noVideo
        var errorDescription: String? { String(localized: "The recording's studio files can't be read.") }
    }

    private init(screenAsset: AVURLAsset, screenTrack: AVAssetTrack, duration: Double, frameRate: Double, otherAssets: [AVURLAsset], cameraTrack: AVAssetTrack?, cameraDuration: Double, audioTracks: [AVAssetTrack], audioDuration: Double) {
        self.screenAsset = screenAsset
        self.otherAssets = otherAssets
        self.screenTrack = screenTrack
        self.duration = duration
        self.frameRate = frameRate
        self.cameraTrack = cameraTrack
        self.cameraDuration = cameraDuration
        self.audioTracks = audioTracks
        self.audioDuration = audioDuration
    }

    static func load(_ bundle: StudioBundle) async throws -> StudioSources {
        let screenAsset = AVURLAsset(url: bundle.screen, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let screenTrack = try await screenAsset.loadTracks(withMediaType: .video).first else { throw Failure.noVideo }
        let range = try await screenTrack.load(.timeRange)
        let nominal = try await screenTrack.load(.nominalFrameRate)
        let duration = range.end.seconds

        var otherAssets: [AVURLAsset] = []
        var cameraTrack: AVAssetTrack?
        var cameraDuration = 0.0
        if FileManager.default.fileExists(atPath: bundle.camera.path) {
            let asset = AVURLAsset(url: bundle.camera, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            otherAssets.append(asset)
            if let track = try? await asset.loadTracks(withMediaType: .video).first {
                cameraTrack = track
                cameraDuration = (try? await track.load(.timeRange).end.seconds) ?? 0
            }
        }

        var audioTracks: [AVAssetTrack] = []
        var audioDuration = 0.0
        if FileManager.default.fileExists(atPath: bundle.recording.path) {
            let asset = AVURLAsset(url: bundle.recording, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            otherAssets.append(asset)
            audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
            audioDuration = (try? await asset.load(.duration).seconds) ?? 0
        }
        return StudioSources(
            screenAsset: screenAsset, screenTrack: screenTrack, duration: duration.isFinite ? duration : 0,
            frameRate: nominal > 0 ? Double(nominal) : 60, otherAssets: otherAssets,
            cameraTrack: cameraTrack, cameraDuration: cameraDuration,
            audioTracks: audioTracks, audioDuration: audioDuration
        )
    }
}

/// The edited video as AVFoundation sees it: clips laid end to end (speed via
/// `scaleTimeRange`), the camera aligned on the screen clock, the original audio shifted by
/// `audioOffset`, and a video composition drawn by `StudioCompositor`.
nonisolated struct StudioComposition: @unchecked Sendable {
    let asset: AVComposition
    let videoComposition: AVVideoComposition
    let hasAudio: Bool

    static let timescale: CMTimeScale = 60_000

    static func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: max(0, seconds), preferredTimescale: timescale)
    }

    enum Failure: LocalizedError {
        case empty
        var errorDescription: String? { String(localized: "Nothing is left to play: every part of the recording was cut.") }
    }

    /// Builds the composition. `plan` is shared with the compositor and can be swapped later
    /// without rebuilding (style, zoom, cursor and camera edits).
    static func build(sources: StudioSources, timeline: StudioTimeline, audioOffset: Double, cameraOffset: Double?, plan: StudioPlanBox, frameRate: Int, includeAudio: Bool = true) throws -> StudioComposition {
        guard timeline.outputDuration > 0.01 else { throw Failure.empty }
        let composition = AVMutableComposition()
        guard let screen = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw Failure.empty }
        let camera = sources.cameraTrack != nil && cameraOffset != nil
            ? composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
            : nil
        let audio = includeAudio ? sources.audioTracks.compactMap { _ in
            composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        } : []

        var screenEnd = CMTime.zero, cameraEnd = CMTime.zero
        var audioEnds = [CMTime](repeating: .zero, count: audio.count)
        for (clip, outputStart) in zip(timeline.clips, timeline.outputStarts) {
            // Screen: the clip itself.
            let end = min(clip.end, sources.duration)
            if end > clip.start {
                try append(sources.screenTrack, from: clip.start, to: end, into: screen, at: outputStart, speed: clip.speed, trackEnd: &screenEnd)
            }
            // Camera: its file starts at `cameraOffset` on the screen clock.
            if let camera, let cameraTrack = sources.cameraTrack, let offset = cameraOffset {
                let start = max(clip.start, offset), stop = min(end, offset + sources.cameraDuration)
                if stop - start > 0.001 {
                    try append(cameraTrack, from: start - offset, to: stop - offset, into: camera,
                               at: outputStart + (start - clip.start) / clip.speed, speed: clip.speed, trackEnd: &cameraEnd)
                }
            }
            // Audio: `recording.mp4` starts at `audioOffset` on the screen clock.
            for (index, track) in audio.enumerated() {
                let start = max(clip.start, audioOffset), stop = min(end, audioOffset + sources.audioDuration)
                guard stop - start > 0.001 else { continue }
                try append(sources.audioTracks[index], from: start - audioOffset, to: stop - audioOffset, into: track,
                           at: outputStart + (start - clip.start) / clip.speed, speed: clip.speed, trackEnd: &audioEnds[index])
            }
        }

        let instruction = StudioInstruction(
            timeRange: CMTimeRange(start: .zero, duration: composition.duration),
            screenTrackID: screen.trackID,
            cameraTrackID: camera?.trackID,
            plan: plan
        )
        var configuration = AVVideoComposition.Configuration()
        configuration.customVideoCompositorClass = StudioCompositor.self
        configuration.renderSize = plan.plan.layout.canvas
        configuration.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, frameRate)))
        configuration.instructions = [instruction]
        configuration.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        configuration.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        configuration.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        return StudioComposition(
            asset: composition,
            videoComposition: AVVideoComposition(configuration: configuration),
            hasAudio: !audio.isEmpty && audioEnds.contains { $0 > .zero }
        )
    }

    /// Same composition, new frame size (frame shape changed): no need to rebuild the tracks.
    func resized(to renderSize: CGSize, frameRate: Int) -> StudioComposition {
        var configuration = AVVideoComposition.Configuration()
        configuration.customVideoCompositorClass = StudioCompositor.self
        configuration.renderSize = renderSize
        configuration.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, frameRate)))
        configuration.instructions = videoComposition.instructions
        configuration.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        configuration.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        configuration.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        return StudioComposition(asset: asset, videoComposition: AVVideoComposition(configuration: configuration), hasAudio: hasAudio)
    }

    /// Inserts `from...to` of `source` (its own time) at output time `outputStart`, played
    /// at `speed`; empty time fills any hole before it.
    private static func append(_ source: AVAssetTrack, from: Double, to: Double, into track: AVMutableCompositionTrack, at outputStart: Double, speed: Double, trackEnd: inout CMTime) throws {
        let at = time(outputStart)
        if at > trackEnd {
            track.insertEmptyTimeRange(CMTimeRange(start: trackEnd, end: at))
        }
        let range = CMTimeRange(start: time(from), end: time(to))
        guard range.duration > .zero else { return }
        let insertAt = max(at, trackEnd)
        try track.insertTimeRange(range, of: source, at: insertAt)
        var duration = range.duration
        if abs(speed - 1) > 1e-6 {
            duration = time((to - from) / speed)
            track.scaleTimeRange(CMTimeRange(start: insertAt, duration: range.duration), toDuration: duration)
        }
        trackEnd = insertAt + duration
    }
}
