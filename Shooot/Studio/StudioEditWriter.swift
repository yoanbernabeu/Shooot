import Foundation

/// Writes a studio project's `edit.json` on one serial queue, so saves land in the order
/// they were made: an older edit can never overwrite a newer one. Closing the window
/// writes through the same queue and waits, after the saves still queued.
nonisolated final class StudioEditWriter: Sendable {
    enum Outcome: Sendable, Equatable {
        case written
        /// The project's folder is gone (recording removed from the history): nothing to save into.
        case skipped
    }

    private let url: URL
    private let folder: URL
    private let queue = DispatchQueue(label: "app.shooot.studio.edit", qos: .utility)

    init(url: URL, folder: URL) {
        self.url = url
        self.folder = folder
    }

    /// Queues a write after the earlier ones; `completion` runs on the writer's queue.
    func write(_ data: Data, completion: @escaping @Sendable (Result<Outcome, Error>) -> Void) {
        let url = url, folder = folder
        queue.async {
            completion(Result { try Self.perform(data, url: url, folder: folder) })
        }
    }

    /// Writes after the queued saves, and waits for it.
    func writeNow(_ data: Data) throws -> Outcome {
        let url = url, folder = folder
        return try queue.sync { try Self.perform(data, url: url, folder: folder) }
    }

    private static func perform(_ data: Data, url: URL, folder: URL) throws -> Outcome {
        guard FileManager.default.fileExists(atPath: folder.path) else { return .skipped }
        try data.write(to: url, options: .atomic)
        return .written
    }
}
