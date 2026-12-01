import AppKit
import ImageIO
import UniformTypeIdentifiers

enum CaptureOutput {
    /// Save folder chosen in settings (defaults to ~/Pictures/Shooot).
    static var folder: URL {
        let url = Preferences.shared.saveFolder
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static let dayFormatter = FileNaming.dayFormatter

    /// Name from the settings template: {date}, {time}, {n} (daily number), {kind}, {app}, {window}.
    /// `consumesCounter: false` reads the next {n} without taking it (nothing gets saved).
    private static func baseName(for date: Date, kind: CaptureKind = .area, app: String? = nil, window: String? = nil,
                                 consumesCounter: Bool = true) -> String {
        var template = Preferences.shared.fileNameTemplate.trimmingCharacters(in: .whitespaces)
        if template.isEmpty { template = Preferences.defaultFileNameTemplate }
        let name = FileNaming.expand(template, date: date, kind: kind.rawValue, app: app, window: window) {
            let defaults = UserDefaults.standard
            let today = dayFormatter.string(from: date)
            let counter = defaults.string(forKey: "fileCounterDay") == today ? defaults.integer(forKey: "fileCounter") + 1 : 1
            if consumesCounter {
                defaults.set(today, forKey: "fileCounterDay")
                defaults.set(counter, forKey: "fileCounter")
            }
            return counter
        }
        return FileNaming.sanitize(name, date: date)
    }

    /// Readable path, with the Finder's localized names: "Pictures › Shooot".
    static func friendlyPath(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.pathComponents
        let parts = url.standardizedFileURL.pathComponents
        var names: [String] = []
        var current = URL(fileURLWithPath: "/")
        for (index, part) in parts.enumerated() {
            current.appendPathComponent(part)
            guard index > 0, index >= home.count || parts.prefix(home.count) != home.prefix(home.count) else { continue }
            names.append(FileManager.default.displayName(atPath: current.path))
        }
        return names.joined(separator: " › ")
    }

    static func newFileName() -> String {
        baseName(for: .now) + "." + Preferences.shared.exportFormat.fileExtension
    }

    /// Available URL in the captures folder (appends "2", "3"… if needed).
    static func reserveURL(kind: CaptureKind = .area, app: String? = nil, window: String? = nil) -> URL {
        let name = baseName(for: .now, kind: kind, app: app, window: window)
        let ext = Preferences.shared.exportFormat.fileExtension
        var url = folder.appendingPathComponent("\(name).\(ext)")
        var index = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(name) \(index).\(ext)")
            index += 1
        }
        // Reserve the name right away: the actual write happens in the background.
        FileManager.default.createFile(atPath: url.path, contents: nil)
        return url
    }

    /// Free URL for a recording in the captures folder, named like captures.
    static func recordingURL(format: RecordingFormat, kind: CaptureKind, app: String?, window: String?) -> URL {
        let base = baseName(for: .now, kind: kind, app: app, window: window)
        let folder = folder
        let name = RecordingMath.availableFileName(base: base, format: format) {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
        return folder.appendingPathComponent(name)
    }

    // MARK: Drag and drop

    /// Drag item for a file that keeps the file's name: without `suggestedName`, the Finder
    /// names a SwiftUI drop after its type ("Image PNG.png", "Image GIF.gif").
    static func dragProvider(for url: URL) -> NSItemProvider? {
        guard let provider = NSItemProvider(contentsOf: url) else { return nil }
        provider.suggestedName = url.deletingPathExtension().lastPathComponent
        return provider
    }

    /// Where dragged captures without a saved file are written, one folder per capture.
    private static var dragFolder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Dragged captures", isDirectory: true)
    }

    /// Clears the files left by earlier drags (called at launch).
    static func clearDraggedFiles() {
        try? FileManager.default.removeItem(at: dragFolder)
    }

    /// Empty folder for one capture's dragged file: a dropped copy never keeps an older name.
    private static func dragFolder(for id: UUID) -> URL? {
        let folder = dragFolder.appendingPathComponent(id.uuidString, isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        } catch {
            return nil
        }
    }

    /// File to drag for an image that has no saved copy, named like a saved capture
    /// (settings template at the capture's date) instead of a generic "Image.tiff".
    /// Written synchronously: a drag needs the file when it starts.
    static func draggedFile(_ result: CaptureResult, id: UUID, date: Date) -> URL? {
        guard let folder = dragFolder(for: id) else { return nil }
        let format = Preferences.shared.exportFormat
        let name = baseName(for: date, kind: result.kind, app: result.appName, window: result.windowTitle, consumesCounter: false)
        let url = folder.appendingPathComponent(name + "." + format.fileExtension)
        do {
            try ExportWriter.write(result.image, scale: result.scale, format: format,
                                   standardSize: !result.exactSize && Preferences.shared.exportScale == .standard,
                                   fixedWidth: result.exactSize ? 0 : Preferences.shared.exportWidth, to: url)
            return url
        } catch {
            return nil
        }
    }

    /// Copy of a recording kept in the library (named "recording.mp4"), under a capture's name.
    /// An APFS clone: instant, and no extra space used.
    static func draggedCopy(of media: URL, id: UUID, date: Date, kind: CaptureKind) -> URL? {
        guard let folder = dragFolder(for: id) else { return nil }
        let url = folder.appendingPathComponent(baseName(for: date, kind: kind, consumesCounter: false) + "." + media.pathExtension)
        return (try? FileManager.default.copyItem(at: media, to: url)) != nil ? url : nil
    }

    /// Saves to the captures folder. Encoding happens in the background:
    /// the URL is returned right away, the file appears a fraction of a second later.
    @discardableResult
    static func save(_ result: CaptureResult) -> URL {
        let url = reserveURL(kind: result.kind, app: result.appName, window: result.windowTitle)
        write(result, to: url) { error in
            HUD.shared.show(symbol: "exclamationmark.triangle", title: "Couldn't save the capture", detail: error.localizedDescription)
        }
        return url
    }

    /// Writes in the chosen format (based on the extension) and scale, in the background.
    static func write(_ result: CaptureResult, to url: URL, onError: (@MainActor @Sendable (Error) -> Void)? = nil) {
        let image = result.image
        let scale = result.scale
        let ext = url.pathExtension.lowercased()
        let format: ExportFormat = ext == "jpg" || ext == "jpeg" ? .jpeg : .png
        let standard = !result.exactSize && Preferences.shared.exportScale == .standard
        let width = result.exactSize ? 0 : Preferences.shared.exportWidth
        Task.detached(priority: .userInitiated) {
            do {
                try ExportWriter.write(image, scale: scale, format: format, standardSize: standard, fixedWidth: width, to: url)
            } catch {
                // Don't leave an empty file behind on failure.
                if (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) == 0 {
                    try? FileManager.default.removeItem(at: url)
                }
                if let onError { await onError(error) }
            }
        }
    }

    /// Copies to the clipboard. The PNG is only encoded when an app pastes.
    static func copyToPasteboard(_ result: CaptureResult) {
        let item = NSPasteboardItem()
        let provider = ImagePasteboardProvider(
            image: result.image,
            scale: result.scale,
            standardSize: !result.exactSize && Preferences.shared.exportScale == .standard,
            maxWidth: result.exactSize ? 0 : Preferences.shared.exportWidth
        )
        item.setDataProvider(provider, forTypes: [.png, .tiff])
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        ImagePasteboardProvider.current = provider
    }
}

/// Provides the image to the clipboard on demand (avoids encoding a 5K image on every capture).
nonisolated final class ImagePasteboardProvider: NSObject, NSPasteboardItemDataProvider, @unchecked Sendable {
    /// Keeps the provider alive while the item is on the clipboard.
    @MainActor static var current: ImagePasteboardProvider?

    private let image: CGImage
    private let scale: CGFloat
    private let standardSize: Bool
    private let maxWidth: Int

    init(image: CGImage, scale: CGFloat, standardSize: Bool, maxWidth: Int) {
        self.image = image
        self.scale = scale
        self.standardSize = standardSize
        self.maxWidth = maxWidth
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        // Same rules as files: 1x and maximum width (the smallest wins).
        let (output, pointScale) = ExportWriter.resize(image, scale: scale, standardSize: standardSize, maxWidth: maxWidth)
        let rep = NSBitmapImageRep(cgImage: output)
        rep.size = CGSize(width: CGFloat(output.width) / pointScale, height: CGFloat(output.height) / pointScale)
        let data = type == .png ? rep.representation(using: .png, properties: [:]) : rep.tiffRepresentation
        if let data { item.setData(data, forType: type) }
    }
}

/// File encoding, usable off the main thread.
nonisolated enum ExportWriter {
    /// Downscales based on "Standard (1x)" and the maximum width (never upscales).
    /// Returns the image and its pixels per point.
    static func resize(_ image: CGImage, scale: CGFloat, standardSize: Bool, maxWidth: Int) -> (CGImage, CGFloat) {
        let target = ExportSizing.targetWidth(pixelWidth: image.width, scale: scale, standardSize: standardSize, maxWidth: maxWidth)
        guard target < image.width else { return (image, scale) }
        let height = ExportSizing.targetHeight(pixelWidth: image.width, pixelHeight: image.height, targetWidth: target)
        guard let resized = PNGFile.resized(image, width: target, height: height) else { return (image, scale) }
        return (resized, ExportSizing.pointScale(pixelWidth: image.width, scale: scale, targetWidth: target))
    }

    static func write(_ image: CGImage, scale: CGFloat, format: ExportFormat, standardSize: Bool, fixedWidth: Int = 0, to url: URL) throws {
        var (output, dpiScale) = resize(image, scale: scale, standardSize: standardSize, maxWidth: fixedWidth)
        // JPEG has no transparency: flatten onto white rather than letting it turn black.
        if format == .jpeg, hasTransparency(output), let flat = flattened(output) { output = flat }
        let type = format == .png ? UTType.png : UTType.jpeg
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        var properties: [CFString: Any] = [kCGImagePropertyDPIWidth: 72 * dpiScale, kCGImagePropertyDPIHeight: 72 * dpiScale]
        if format == .jpeg { properties[kCGImageDestinationLossyCompressionQuality] = 0.9 }
        CGImageDestinationAddImage(destination, output, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }

    /// Does any pixel have alpha below 255? Reads the pixel bytes directly (no redraw);
    /// an unusual pixel format counts as transparent so it still gets flattened.
    static func hasTransparency(_ image: CGImage) -> Bool {
        let alpha = image.alphaInfo
        switch alpha {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: break
        }
        guard image.bitsPerComponent == 8, image.bitsPerPixel == 32, alpha != .alphaOnly,
              let data = image.dataProvider?.data, let base = CFDataGetBytePtr(data) else { return true }
        var offset = alpha == .premultipliedFirst || alpha == .first ? 0 : 3
        if image.bitmapInfo.contains(.byteOrder32Little) { offset = 3 - offset }
        let bytesPerRow = image.bytesPerRow, width = image.width
        guard CFDataGetLength(data) >= bytesPerRow * image.height else { return true }
        for y in 0..<image.height {
            let row = base + y * bytesPerRow + offset
            for x in 0..<width where row[x * 4] != 255 { return true }
        }
        return false
    }

    /// The image composited onto white, or nil if it has no alpha channel.
    static func flattened(_ image: CGImage) -> CGImage? {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return nil
        default: break
        }
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let space = image.colorSpace?.model == .rgb ? image.colorSpace! : sRGB
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage()
    }
}

enum CaptureFeedback {
    private static let shutter: NSSound? = {
        let path = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif"
        let sound = NSSound(contentsOfFile: path, byReference: true)
        sound?.volume = 0.6
        return sound
    }()

    static func playShutter() {
        shutter?.stop()
        shutter?.play()
    }
}
