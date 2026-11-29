import Foundation

extension CaptureStore {
    /// The recording's `studio/` folder, only when it can be opened in the Video studio
    /// (screen track and events present).
    func studioFolder(_ id: UUID) -> URL? {
        guard let bundle = studioBundle(id) else { return nil }
        return bundle.folder
    }

    /// Studio files of a recording, when complete.
    func studioBundle(_ id: UUID) -> StudioBundle? {
        guard let media = mediaURL(id), media.pathExtension.lowercased() == RecordingFormat.mp4.fileExtension else { return nil }
        let root = media.deletingLastPathComponent()
        let bundle = StudioBundle(folder: root.appendingPathComponent(StudioFiles.folder, isDirectory: true), recording: media)
        return bundle.isComplete ? bundle : nil
    }
}
