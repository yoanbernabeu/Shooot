import Foundation

extension CaptureStore {
    /// Studio files of a recording, when complete.
    func studioBundle(_ id: UUID) -> StudioBundle? {
        guard let media = mediaURL(id), media.pathExtension.lowercased() == RecordingFormat.mp4.fileExtension else { return nil }
        let root = media.deletingLastPathComponent()
        let bundle = StudioBundle(folder: root.appendingPathComponent(StudioFiles.folder, isDirectory: true), recording: media)
        return bundle.isComplete ? bundle : nil
    }
}
