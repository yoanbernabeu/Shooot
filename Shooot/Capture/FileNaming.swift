import Foundation

/// Pure rules (no settings, no disk) for the file name and export size,
/// isolated so they can be tested.
nonisolated enum FileNaming {
    private static func posixFormatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter
    }

    static let dayFormatter = posixFormatter("yyyy-MM-dd")
    static let timeFormatter = posixFormatter("HH.mm.ss")

    /// Replaces {date}, {time}, {kind}, {app}, {window} then {n}; `counter` is only called if {n} is present.
    static func expand(_ template: String, date: Date, kind: String, app: String?, window: String?, counter: () -> Int) -> String {
        var name = template
            .replacingOccurrences(of: "{date}", with: dayFormatter.string(from: date))
            .replacingOccurrences(of: "{time}", with: timeFormatter.string(from: date))
            .replacingOccurrences(of: "{kind}", with: kind)
            .replacingOccurrences(of: "{app}", with: app ?? "")
            .replacingOccurrences(of: "{window}", with: window ?? "")
        if name.contains("{n}") {
            name = name.replacingOccurrences(of: "{n}", with: String(format: "%02d", counter()))
        }
        return name
    }

    /// Safe file name: no control characters, no "/" or ":", no leading
    /// dot (hidden file), reasonable length; default name if everything is empty.
    static func sanitize(_ raw: String, date: Date) -> String {
        var name = String(raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".")
        name = name.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        while name.hasPrefix(".") { name.removeFirst() }
        // APFS: 255 bytes per name; truncate on a character boundary, leaving room for the extension.
        while name.utf8.count > 200 { name.removeLast() }
        name = name.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { name = "Shooot " + dayFormatter.string(from: date) + " " + timeFormatter.string(from: date) }
        return name
    }
}

nonisolated enum ExportSizing {
    /// Target width based on "Standard (1x)" and the maximum width (never upscales).
    static func targetWidth(pixelWidth: Int, scale: CGFloat, standardSize: Bool, maxWidth: Int) -> Int {
        var target = pixelWidth
        if standardSize, scale > 1 { target = min(target, Int(CGFloat(pixelWidth) / scale)) }
        if maxWidth > 0 { target = min(target, maxWidth) }
        return target
    }

    static func targetHeight(pixelWidth: Int, pixelHeight: Int, targetWidth: Int) -> Int {
        max(1, Int((CGFloat(pixelHeight) * CGFloat(targetWidth) / CGFloat(pixelWidth)).rounded()))
    }

    /// Pixels per point of the downscaled image: the displayed size never exceeds the original capture's.
    static func pointScale(pixelWidth: Int, scale: CGFloat, targetWidth: Int) -> CGFloat {
        let originalPoints = CGFloat(pixelWidth) / scale
        return max(1, CGFloat(targetWidth) / originalPoints)
    }
}
