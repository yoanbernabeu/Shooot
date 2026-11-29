import Foundation
import Testing

@Suite struct StudioEditWriterTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("StudioEditWriterTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func writesLandInOrderAndWriteNowWaitsForThem() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("edit.json")
        let writer = StudioEditWriter(url: url, folder: root)
        for index in 0..<50 {
            writer.write(Data("\(index)".utf8)) { _ in }
        }
        // Goes after every queued write: the last edit wins, never an older one.
        #expect(try writer.writeNow(Data("final".utf8)) == .written)
        #expect(try String(contentsOf: url, encoding: .utf8) == "final")
    }

    @Test func removedProjectIsSkipped() throws {
        let root = try folder()
        try FileManager.default.removeItem(at: root)
        let writer = StudioEditWriter(url: root.appendingPathComponent("edit.json"), folder: root)
        #expect(try writer.writeNow(Data("x".utf8)) == .skipped)
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }
}
