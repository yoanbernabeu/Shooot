import Foundation
import Testing

@Suite struct FileNamingTests {
    static let date = Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 9, minute: 5, second: 3))!

    static func name(_ template: String, kind: String = "area", app: String? = nil, window: String? = nil, counter: Int = 1) -> String {
        FileNaming.sanitize(FileNaming.expand(template, date: date, kind: kind, app: app, window: window) { counter }, date: date)
    }

    @Test func expandsAllTokens() {
        #expect(Self.name("{date} {time} {kind} {app} {window} {n}", kind: "window", app: "Safari", window: "Docs", counter: 7)
            == "2026-03-07 09.05.03 window Safari Docs 07")
        #expect(Self.name("Shooot {date} at {time}") == "Shooot 2026-03-07 at 09.05.03")
    }

    @Test func counterOnlyEvaluatedWhenUsed() {
        var calls = 0
        _ = FileNaming.expand("{date}", date: Self.date, kind: "area", app: nil, window: nil) { calls += 1; return 1 }
        #expect(calls == 0)
        _ = FileNaming.expand("{n}-{n}", date: Self.date, kind: "area", app: nil, window: nil) { calls += 1; return 3 }
        #expect(calls == 1)
    }

    @Test func missingAppAndWindowCollapseSpaces() {
        #expect(Self.name("{app}  {window} {kind}") == "area")
    }

    @Test func replacesPathSeparatorsAndColons() {
        #expect(Self.name("{window}", window: "a/b: c") == "a-b. c")
    }

    @Test func stripsControlCharactersAndLeadingDots() {
        #expect(Self.name("{window}", window: "Re\u{07}port\nQ1\t") == "ReportQ1")
        #expect(Self.name("..hidden {kind}") == "hidden area")
    }

    @Test func emptyResultFallsBackToDefault() {
        #expect(Self.name("{app}{window}") == "Shooot 2026-03-07 09.05.03")
        #expect(Self.name(" ... ") == "Shooot 2026-03-07 09.05.03")
    }

    @Test func truncatesOnCharacterBoundary() {
        let result = Self.name(String(repeating: "é", count: 150))
        #expect(result.utf8.count <= 200)
        #expect(result == String(repeating: "é", count: 100))
    }
}

@Suite struct ExportSizingTests {
    @Test(arguments: [
        // (width px, scale, standard 1x, max width) → target width
        (2000, 2.0, true, 0, 1000),
        (2000, 2.0, false, 0, 2000),
        (2000, 1.0, true, 0, 2000),
        (2000, 2.0, false, 1500, 1500),
        (2000, 2.0, false, 3000, 2000), // never upscales
        (2000, 2.0, true, 800, 800),    // the smallest constraint wins
        (2000, 2.0, true, 1200, 1000),
    ] as [(Int, CGFloat, Bool, Int, Int)])
    func targetWidth(width: Int, scale: CGFloat, standard: Bool, maxWidth: Int, expected: Int) {
        #expect(ExportSizing.targetWidth(pixelWidth: width, scale: scale, standardSize: standard, maxWidth: maxWidth) == expected)
    }

    @Test func pointScaleNeverExceedsOriginalSize() {
        // 2000 px at 2x = 1000 pt: downscaled to 1500 px, the image stays at 1000 pt (1.5 px/pt).
        #expect(ExportSizing.pointScale(pixelWidth: 2000, scale: 2, targetWidth: 1500) == 1.5)
        // Downscaled below the point size: 1 px/pt, never less.
        #expect(ExportSizing.pointScale(pixelWidth: 2000, scale: 2, targetWidth: 800) == 1)
    }

    @Test func heightKeepsAspectRatio() {
        #expect(ExportSizing.targetHeight(pixelWidth: 2000, pixelHeight: 1001, targetWidth: 1000) == 501)
        #expect(ExportSizing.targetHeight(pixelWidth: 4000, pixelHeight: 1, targetWidth: 100) == 1)
    }
}
