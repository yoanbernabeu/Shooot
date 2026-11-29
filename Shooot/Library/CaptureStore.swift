import AppKit
import ImageIO
import UniformTypeIdentifiers

enum CaptureKind: String, Codable {
    case area, window, screen, scrolling, combined
}

/// A capture's project: the original image stays untouched, everything else is editable.
///
/// Version 2 adds pixel edits (eraser, background removal): the edited image is stored as
/// `edited.png` next to `original.png`, which is never rewritten for them. Version 1 projects
/// have neither key and open as before.
struct CaptureProject: Codable {
    static let currentVersion = 2
    var version = 1
    var id: UUID
    var createdAt: Date
    var kind: CaptureKind
    var scale: CGFloat
    var annotations: [Annotation] = []
    var cropRect: CGRect?
    var background: BackgroundStyle?
    var exportPath: String?
    /// Bookmark of the exported file: the link survives a rename or a move.
    var exportBookmark: Data?
    var recognizedText: String?
    /// Background applied automatically (default style): does not count as an edit.
    var autoStyled: Bool?
    /// "Annotate before sharing" capture not yet confirmed: absent from the history.
    var pending: Bool?
    /// Saved style applied to this capture (for "Update" in the editor).
    var styleID: UUID?
    /// The editor works on `edited.png` (pixel edits), not on `original.png`.
    var editedBase: Bool?
    /// The background was removed: the edited image is a subject on transparency.
    var subjectIsolated: Bool?
    /// Screen recording: the video or GIF sits next to `original.png` (its first frame).
    /// Absent in captures and in libraries written before recordings existed.
    var recording: RecordingInfo?
    /// The recording was edited in the Video studio (its `studio/edit.json` was saved).
    /// Absent until then, and in libraries written before the studio existed.
    var studioEdited: Bool?

    /// The image itself was edited (annotations, crop, background, pixel edits).
    var hasImageEdits: Bool {
        !annotations.isEmpty || cropRect != nil || (background != nil && autoStyled != true) || editedBase == true
    }

    /// Edited in any way: work the history marks and never purges automatically.
    var isEdited: Bool {
        hasImageEdits || studioEdited == true
    }
}

/// Lightweight history entry (without the image).
struct CaptureItem: Identifiable, Hashable {
    let id: UUID
    var createdAt: Date
    var kind: CaptureKind
    var pointSize: CGSize
    var isEdited: Bool
    var exportURL: URL?
    var recognizedText: String?
    var revision: Int
    var recording: RecordingInfo? = nil
}

/// A screen recording's media, stored in the capture's bundle.
struct RecordingInfo: Codable, Hashable {
    var format: RecordingFormat
    /// Seconds.
    var duration: Double
    /// Media file name inside the bundle ("recording.mp4").
    var fileName: String
    /// The bundle has a `studio/` folder (clean copy, camera, events) for the Video studio.
    /// Absent in GIFs, in recordings made without studio data and in older libraries.
    var hasStudio: Bool?
}

/// Capture library: `~/Library/Application Support/Shooot/Library/<id>.shooot/`
/// containing `original.png`, `project.json`, `preview.png` and, after pixel edits, `edited.png`.
@Observable
final class CaptureStore {
    static let shared = CaptureStore()

    private(set) var items: [CaptureItem] = []

    @ObservationIgnored private let root: URL
    @ObservationIgnored private let thumbnails = NSCache<NSString, NSImage>()
    /// Images whose write to disk has not finished.
    @ObservationIgnored private var pendingOriginals: [UUID: CGImage] = [:]
    /// Edited images (eraser, background removal) whose write to disk has not finished.
    @ObservationIgnored private var pendingEdited: [UUID: CGImage] = [:]
    /// Removed captures, still recoverable (undo) before permanent deletion.
    @ObservationIgnored private var indexTasks: [UUID: Task<Void, Never>] = [:]
    /// Disk writes, chained per capture (write order is guaranteed).
    @ObservationIgnored private var writeTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var writeGeneration: [UUID: Int] = [:]

    /// Latest known version of each project: reads never see a stale file.
    @ObservationIgnored private var latestProjects: [UUID: CaptureProject] = [:]

    /// Writes project.json, after this capture's pending writes if there are any.
    private func writeProject(_ project: CaptureProject, data: Data, for id: UUID) {
        latestProjects[id] = project
        let url = projectURL(id)
        if writeTasks[id] != nil {
            enqueueWrite(id) { try? data.write(to: url, options: .atomic) }
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Waits until every queued disk write is done (before quitting).
    func waitForPendingWrites() async {
        // Each entry is the last write of its capture, chained after the earlier ones.
        for task in Array(writeTasks.values) { await task.value }
    }

    /// Queues a write after the previous ones for the same capture.
    private func enqueueWrite(_ id: UUID, _ operation: @escaping @Sendable () -> Void) {
        let previous = writeTasks[id]
        let generation = (writeGeneration[id] ?? 0) + 1
        writeGeneration[id] = generation
        writeTasks[id] = Task.detached(priority: .utility) {
            await previous?.value
            operation()
            await MainActor.run { CaptureStore.shared.didFinishWriting(id, generation: generation) }
        }
    }
    @ObservationIgnored private var trashed: [UUID: (item: CaptureItem, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()
    @ObservationIgnored private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var root = support.appendingPathComponent("Shooot/Library", isDirectory: true)
        #if DEBUG
        // Development builds keep their own library, so they never rewrite the installed app's history.
        root = support.appendingPathComponent("Shooot Dev/Library", isDirectory: true)
        // Development: `SHOOOT_LIBRARY_ROOT=/path` uses another library (demo content for screenshots).
        if let path = ProcessInfo.processInfo.environment["SHOOOT_LIBRARY_ROOT"] {
            root = URL(fileURLWithPath: path, isDirectory: true)
        }
        #endif
        self.root = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        load()
        purgeExpired()
    }

    // MARK: - Paths

    private func bundle(_ id: UUID) -> URL { root.appendingPathComponent("\(id.uuidString).shooot", isDirectory: true) }
    private func originalURL(_ id: UUID) -> URL { bundle(id).appendingPathComponent("original.png") }
    private func projectURL(_ id: UUID) -> URL { bundle(id).appendingPathComponent("project.json") }
    private func previewURL(_ id: UUID) -> URL { bundle(id).appendingPathComponent("preview.png") }
    private func editedURL(_ id: UUID) -> URL { bundle(id).appendingPathComponent("edited.png") }

    /// Video or GIF of a recording, inside the library.
    func mediaURL(_ id: UUID) -> URL? {
        let info = items.first(where: { $0.id == id })?.recording ?? project(id)?.recording
        return info.map { bundle(id).appendingPathComponent($0.fileName) }
    }

    /// The Video studio's folder of a recording, only when its clean copy and events exist.
    func studioFolder(_ id: UUID) -> URL? {
        let folder = bundle(id).appendingPathComponent(StudioFiles.folder, isDirectory: true)
        let manager = FileManager.default
        guard manager.fileExists(atPath: folder.appendingPathComponent(StudioFiles.screen).path),
              manager.fileExists(atPath: folder.appendingPathComponent(StudioFiles.events).path)
        else { return nil }
        return folder
    }

    // MARK: - Reading

    private func load() {
        let bundles = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        items = bundles.compactMap { url -> CaptureItem? in
            guard url.pathExtension == "shooot",
                  let data = try? Data(contentsOf: url.appendingPathComponent("project.json")),
                  let project = try? decoder.decode(CaptureProject.self, from: data)
            else { return nil }
            // Leftovers of a capture never confirmed (abrupt quit): deleted.
            if project.pending == true {
                try? FileManager.default.removeItem(at: url)
                return nil
            }
            let image = url.appendingPathComponent(project.editedBase == true ? "edited.png" : "original.png")
            return item(from: project, pointSize: imageSize(at: image, scale: project.scale))
        }
        .sorted { $0.createdAt > $1.createdAt }
    }

    private func item(from project: CaptureProject, pointSize: CGSize, revision: Int = 0) -> CaptureItem {
        CaptureItem(
            id: project.id,
            createdAt: project.createdAt,
            kind: project.kind,
            pointSize: pointSize,
            isEdited: project.isEdited,
            exportURL: Self.resolveExport(project),
            recognizedText: project.recognizedText,
            revision: revision,
            recording: project.recording
        )
    }

    /// Current location of the exported file (follows the bookmark if the file was renamed or moved).
    static func resolveExport(_ project: CaptureProject) -> URL? {
        if let bookmark = project.exportBookmark {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI], bookmarkDataIsStale: &stale),
               FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        return project.exportPath.map { URL(fileURLWithPath: $0) }
    }

    private static func bookmark(for url: URL?) -> Data? {
        guard let url else { return nil }
        return try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    private func imageSize(at url: URL, scale: CGFloat) -> CGSize {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = properties[kCGImagePropertyPixelHeight] as? CGFloat
        else { return .zero }
        return CGSize(width: width / scale, height: height / scale)
    }

    func project(_ id: UUID) -> CaptureProject? {
        if let latest = latestProjects[id] { return latest }
        guard let data = try? Data(contentsOf: projectURL(id)) else { return nil }
        return try? decoder.decode(CaptureProject.self, from: data)
    }

    func original(_ id: UUID) -> CGImage? {
        if let pending = pendingOriginals[id] { return pending }
        guard let source = CGImageSourceCreateWithURL(originalURL(id) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// The image the editor works on: the edited image after pixel edits, otherwise the original.
    func base(_ id: UUID) -> CGImage? {
        guard project(id)?.editedBase == true else { return original(id) }
        if let pending = pendingEdited[id] { return pending }
        if let source = CGImageSourceCreateWithURL(editedURL(id) as CFURL, nil),
           let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            return image
        }
        return original(id)
    }

    func thumbnail(for item: CaptureItem) -> NSImage? {
        let key = "\(item.id.uuidString)-\(item.revision)" as NSString
        if let cached = thumbnails.object(forKey: key) { return cached }
        if let pending = pendingOriginals[item.id] {
            return NSImage(cgImage: pending, size: item.pointSize)
        }
        guard let image = NSImage(contentsOf: previewURL(item.id)) else { return nil }
        thumbnails.setObject(image, forKey: key)
        return image
    }

    // MARK: - Writing

    /// Adds a capture. The project is written right away, the images in the background.
    @discardableResult
    func add(_ result: CaptureResult, kind: CaptureKind, exportURL: URL?, indexText: Bool = true, background: BackgroundStyle? = nil, pending: Bool = false) -> UUID {
        let id = UUID()
        var project = CaptureProject(id: id, createdAt: .now, kind: kind, scale: result.scale, exportPath: exportURL?.path)
        project.background = background
        project.autoStyled = background == nil ? nil : true
        if background != nil { project.styleID = Preferences.shared.defaultStyleID }
        project.pending = pending ? true : nil
        project.exportBookmark = Self.bookmark(for: exportURL)
        let bundleURL = bundle(id)
        try? FileManager.default.createDirectory(at: bundleURL, withIntermediateDirectories: true)
        if let data = try? encoder.encode(project) {
            latestProjects[id] = project
            try? data.write(to: projectURL(id), options: .atomic)
        }
        if !pending { items.insert(item(from: project, pointSize: result.pointSize), at: 0) }
        pendingOriginals[id] = result.image

        let image = result.image
        let scale = result.scale
        enqueueWrite(id) {
            try? PNGFile.write(image, scale: scale, to: bundleURL.appendingPathComponent("original.png"))
            if let preview = PNGFile.downscaled(image, maxPixels: 720) {
                try? PNGFile.write(preview, scale: 1, to: bundleURL.appendingPathComponent("preview.png"))
            }
        }

        if indexText, Preferences.shared.recognizeText { self.indexText(of: image, for: id) }
        purgeExpired()
        return id
    }

    /// Adds a screen recording: `media` is moved into the library, `firstFrame` serves as
    /// the thumbnail (and as `original.png`, so older versions of Shooot still list it).
    /// `studio`, the Video studio's temporary folder, becomes the bundle's `studio/`; if it
    /// can't be moved, the recording is still added, without studio data (folder deleted).
    @discardableResult
    func addRecording(media: URL, info: RecordingInfo, firstFrame: CGImage, scale: CGFloat, kind: CaptureKind, exportURL: URL?, studio: URL? = nil) throws -> UUID {
        let id = UUID()
        let bundleURL = bundle(id)
        do {
            try FileManager.default.createDirectory(at: bundleURL, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: media, to: bundleURL.appendingPathComponent(info.fileName))
        } catch {
            try? FileManager.default.removeItem(at: bundleURL)
            if let studio { try? FileManager.default.removeItem(at: studio) }
            throw error
        }
        var info = info
        if let studio {
            do {
                try FileManager.default.moveItem(at: studio, to: bundleURL.appendingPathComponent(StudioFiles.folder, isDirectory: true))
                info.hasStudio = true
            } catch {
                try? FileManager.default.removeItem(at: studio)
            }
        }
        var project = CaptureProject(id: id, createdAt: .now, kind: kind, scale: scale, exportPath: exportURL?.path)
        project.recording = info
        project.exportBookmark = Self.bookmark(for: exportURL)
        if let data = try? encoder.encode(project) {
            latestProjects[id] = project
            try? data.write(to: projectURL(id), options: .atomic)
        }
        let pointSize = CGSize(width: CGFloat(firstFrame.width) / scale, height: CGFloat(firstFrame.height) / scale)
        items.insert(item(from: project, pointSize: pointSize), at: 0)
        pendingOriginals[id] = firstFrame
        enqueueWrite(id) {
            try? PNGFile.write(firstFrame, scale: scale, to: bundleURL.appendingPathComponent("original.png"))
            if let preview = PNGFile.downscaled(firstFrame, maxPixels: 720) {
                try? PNGFile.write(preview, scale: 1, to: bundleURL.appendingPathComponent("preview.png"))
            }
        }
        purgeExpired()
        return id
    }

    private func didFinishWriting(_ id: UUID, generation: Int) {
        // Only the last write releases the image kept in memory.
        guard writeGeneration[id] == generation else { return }
        writeTasks[id] = nil
        writeGeneration[id] = nil
        pendingOriginals[id] = nil
        pendingEdited[id] = nil
        // Removed during the write: finish the cleanup (unless the capture is awaiting confirmation).
        if !items.contains(where: { $0.id == id }) && trashed[id] == nil && project(id)?.pending != true {
            try? FileManager.default.removeItem(at: bundle(id))
            return
        }
        bump(id)
    }

    /// Saves a project's changes and its rendered preview.
    func saveEdits(_ id: UUID, from document: AnnotationDocument, rendered: CGImage?, exportURL: URL?) {
        guard var project = project(id) else { return }
        if document.background != project.background { project.autoStyled = nil }
        // First confirmation of an "annotate first" capture: it enters the history.
        let wasPending = project.pending == true
        project.pending = nil
        project.annotations = document.annotations
        project.styleID = document.appliedStyleID

        // Redactions: applied to the stored image (the unredacted original is gone)
        // and the recognized text is re-read from the redacted image.
        let hasRedactions = document.annotations.contains { if case .redaction = $0.kind { return true } else { return false } }
        let editedURL = editedURL(id)
        if hasRedactions, Preferences.shared.bakeRedactions, let baked = document.bakedRedactionsImage() {
            project.annotations.removeAll { if case .redaction = $0.kind { return true } else { return false } }
            pendingOriginals[id] = baked
            let originalURL = originalURL(id)
            let scale = project.scale
            // Privacy wins over keeping the original: with pixel edits, the redacted edited image
            // replaces the original too, otherwise the readable original would survive.
            let dropEdited = project.editedBase == true
            project.editedBase = nil
            pendingEdited[id] = nil
            // After the initial write: the unredacted original can never come back.
            enqueueWrite(id) {
                try? PNGFile.write(baked, scale: scale, to: originalURL)
                if dropEdited { try? FileManager.default.removeItem(at: editedURL) }
            }
        } else if document.baseEdited {
            // Pixel edits: written next to the original, which stays as captured.
            if document.imageTransformed || project.editedBase != true {
                let image = document.image
                pendingEdited[id] = image
                let scale = project.scale
                enqueueWrite(id) { try? PNGFile.write(image, scale: scale, to: editedURL) }
            }
            project.editedBase = true
            project.version = max(project.version, CaptureProject.currentVersion)
        } else if document.imageTransformed {
            // Rotated or flipped image: it becomes the original (annotations are already adjusted to it).
            let image = document.image
            pendingOriginals[id] = image
            let originalURL = originalURL(id)
            let scale = project.scale
            let dropEdited = project.editedBase == true
            project.editedBase = nil
            pendingEdited[id] = nil
            enqueueWrite(id) {
                try? PNGFile.write(image, scale: scale, to: originalURL)
                if dropEdited { try? FileManager.default.removeItem(at: editedURL) }
            }
        }
        project.subjectIsolated = document.subjectIsolated ? true : nil
        // Text re-read from the final image: after a redaction, or on the first confirmation
        // of an "annotate before sharing" capture (never indexed before).
        let pixelsEdited = document.baseEdited && document.imageTransformed
        if let rendered, hasRedactions || pixelsEdited || project.recognizedText == nil {
            project.recognizedText = nil
            if Preferences.shared.recognizeText { indexText(of: rendered, for: id) }
        }
        project.cropRect = document.cropRect
        project.background = document.background
        if let exportURL {
            project.exportPath = exportURL.path
            project.exportBookmark = Self.bookmark(for: exportURL) ?? project.exportBookmark
        }
        guard let data = try? encoder.encode(project) else { return }
        // If the redacted image is queued, the project goes after it (never the other way round).
        writeProject(project, data: data, for: id)

        if let rendered {
            let previewURL = previewURL(id)
            enqueueWrite(id) {
                if let preview = PNGFile.downscaled(rendered, maxPixels: 720) {
                    try? PNGFile.write(preview, scale: 1, to: previewURL)
                }
            }
        }
        if wasPending, !items.contains(where: { $0.id == id }) {
            items.insert(item(from: project, pointSize: document.size), at: 0)
            items.sort { $0.createdAt > $1.createdAt }
        }
        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index].isEdited = project.isEdited
            items[index].pointSize = document.size
            items[index].exportURL = Self.resolveExport(project)
            if hasRedactions || pixelsEdited { items[index].recognizedText = project.recognizedText }
        }
    }

    /// First save of a recording's Video studio edits: the recording becomes work, marked
    /// in the history and kept by the retention purge.
    func markStudioEdited(_ id: UUID) {
        guard var project = project(id), project.studioEdited != true,
              FileManager.default.fileExists(atPath: bundle(id).path)
        else { return }
        project.studioEdited = true
        guard let data = try? encoder.encode(project) else { return }
        writeProject(project, data: data, for: id)
        if let index = items.firstIndex(where: { $0.id == id }) { items[index].isEdited = true }
        // Removed meanwhile (undo still possible): restored as edited.
        if var entry = trashed[id] {
            entry.item.isEdited = true
            trashed[id] = entry
        }
    }

    // MARK: - Deletion (undoable)

    /// Removes a capture from the history. It stays recoverable for a few seconds via `restore`.
    func delete(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let item = items.remove(at: index)
        let task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            self?.trashed[id] = nil
            self?.latestProjects[id] = nil
            self?.indexTasks[id]?.cancel()
            if self?.pendingOriginals[id] == nil, self?.pendingEdited[id] == nil {
                try? FileManager.default.removeItem(at: self?.bundle(id) ?? URL(fileURLWithPath: "/dev/null"))
            }
        }
        trashed[id] = (item, task)
    }

    /// Immediate, permanent deletion (after this capture's pending writes).
    func discard(_ id: UUID) {
        items.removeAll { $0.id == id }
        latestProjects[id] = nil
        indexTasks[id]?.cancel()
        let bundleURL = bundle(id)
        enqueueWrite(id) { try? FileManager.default.removeItem(at: bundleURL) }
    }

    func restore(_ id: UUID) {
        guard let entry = trashed.removeValue(forKey: id) else { return }
        entry.task.cancel()
        items.append(entry.item)
        items.sort { $0.createdAt > $1.createdAt }
    }

    /// Removes a capture and offers "Undo" for a few seconds.
    func deleteWithUndo(_ id: UUID, alsoTrashing fileURL: URL? = nil) {
        var trashedFile: URL?
        if let fileURL, FileManager.default.fileExists(atPath: fileURL.path) {
            var resulting: NSURL?
            try? FileManager.default.trashItem(at: fileURL, resultingItemURL: &resulting)
            trashedFile = resulting as URL?
        }
        delete(id)
        HUD.shared.show(
            symbol: "trash",
            title: fileURL == nil ? "Removed from history" : "Moved to Trash",
            action: HUD.Action(title: "Undo") {
                CaptureStore.shared.restore(id)
                if let trashedFile, let fileURL {
                    try? FileManager.default.moveItem(at: trashedFile, to: fileURL)
                }
            },
            duration: 6
        )
    }

    /// Removes several captures at once, with a single "Undo".
    func deleteManyWithUndo(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        if ids.count == 1 { return deleteWithUndo(ids[0]) }
        ids.forEach(delete)
        HUD.shared.show(
            symbol: "trash",
            title: "\(ids.count) captures removed",
            action: HUD.Action(title: "Undo") { ids.forEach { CaptureStore.shared.restore($0) } },
            duration: 6
        )
    }

    func deleteAll() {
        for item in items { try? FileManager.default.removeItem(at: bundle(item.id)) }
        items.removeAll()
        latestProjects.removeAll()
        indexTasks.values.forEach { $0.cancel() }
        indexTasks.removeAll()
    }

    /// Deletes unedited captures older than the chosen duration.
    /// Annotated captures are work: they are never purged automatically.
    func purgeExpired() {
        guard let days = Preferences.shared.historyRetention.days else { return }
        let limit = Date.now.addingTimeInterval(-Double(days) * 86_400)
        for item in items where item.createdAt < limit && !item.isEdited {
            try? FileManager.default.removeItem(at: bundle(item.id))
            items.removeAll { $0.id == item.id }
            latestProjects[item.id] = nil
        }
    }

    private func bump(_ id: UUID) {
        if let index = items.firstIndex(where: { $0.id == id }) { items[index].revision += 1 }
    }

    // MARK: - Text search

    /// Recognizes the capture's text in the background, for searching the history.
    /// One recognition per capture: a new request cancels the previous one
    /// (otherwise unredacted text could come back afterwards).
    private func indexText(of image: CGImage, for id: UUID) {
        indexTasks[id]?.cancel()
        indexTasks[id] = Task.detached(priority: .background) {
            let text = await TextRecognizer.recognizeText(in: image)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard !Task.isCancelled else { return }
                CaptureStore.shared.indexTasks[id] = nil
                CaptureStore.shared.setRecognizedText(text, for: id)
            }
        }
    }

    private func setRecognizedText(_ text: String, for id: UUID) {
        guard var project = project(id) else { return }
        project.recognizedText = text
        if let data = try? encoder.encode(project) { writeProject(project, data: data, for: id) }
        if let index = items.firstIndex(where: { $0.id == id }) { items[index].recognizedText = text }
    }
}

/// PNG writing usable off the main thread.
nonisolated enum PNGFile {
    static func write(_ image: CGImage, scale: CGFloat, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let dpi = 72 * scale
        let properties: [CFString: Any] = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }

    static func downscaled(_ image: CGImage, maxPixels: Int) -> CGImage? {
        let factor = min(1, CGFloat(maxPixels) / CGFloat(max(image.width, image.height)))
        return resized(image, width: max(1, Int(CGFloat(image.width) * factor)), height: max(1, Int(CGFloat(image.height) * factor)))
    }

    static func resized(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
