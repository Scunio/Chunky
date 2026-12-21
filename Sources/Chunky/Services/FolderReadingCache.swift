import CryptoKit
import Foundation

/// Temporary on-device copies of the comics being read from a linked folder.
///
/// A linked folder can be a network share or a cloud provider mounted in Files, where every
/// page read goes over the network — and a CBR walks the whole archive up to the page each
/// time. The comic opens from the original, is copied here meanwhile, and the reader moves to
/// the copy when it's ready. Only the last few are kept, in Caches, which the system may empty.
enum FolderReadingCache {
    static let keptComics = 3
    /// Larger files (a PDF of a thousand pages) are read from where they are.
    static let maximumCopySize: Int64 = 600_000_000

    /// Folders being filled right now: the cleanup must leave them alone.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var inProgress = Set<String>()

    static var defaultRoot: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FolderReading", isDirectory: true)
    }

    /// The copy of `source` made earlier, if the original hasn't changed since.
    static func cachedCopy(of source: URL, root: URL = defaultRoot) -> URL? {
        guard let destination = destination(for: source, root: root),
              FileManager.default.fileExists(atPath: destination.url.path) else { return nil }
        touch(destination.url.deletingLastPathComponent())
        return destination.url
    }

    /// Throws away a copy that turned out unreadable, so the next opening makes it again.
    static func discard(_ copy: URL) {
        try? FileManager.default.removeItem(at: copy.deletingLastPathComponent())
    }

    /// Copies `source` here and returns the copy; `nil` if it can't (unreadable, or too little
    /// free space). Blocking: call off the main thread.
    /// `isCancelled` is asked between blocks: a comic closed in the meantime stops its copy.
    static func store(_ source: URL, root: URL = defaultRoot, isCancelled: () -> Bool = { false }) -> URL? {
        if let existing = cachedCopy(of: source, root: root) { return existing }
        guard let destination = destination(for: source, root: root),
              destination.size <= maximumCopySize else { return nil }
        let manager = FileManager.default
        let folder = destination.url.deletingLastPathComponent()
        lock.lock()
        inProgress.insert(folder.lastPathComponent)
        lock.unlock()
        defer {
            lock.lock()
            inProgress.remove(folder.lastPathComponent)
            lock.unlock()
        }
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            guard hasRoom(for: destination.size, at: folder) else {
                try? manager.removeItem(at: folder)
                return nil
            }
            // Under a temporary name until complete: a half-written copy must never be read.
            let partial = folder.appendingPathComponent(UUID().uuidString)
            defer { try? manager.removeItem(at: partial) }
            var coordinationError: NSError?
            var copyError: Error?
            NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges, error: &coordinationError) { readable in
                do { try copyInBlocks(from: readable, to: partial, isCancelled: isCancelled) } catch { copyError = error }
            }
            if let error = coordinationError ?? copyError { throw error }
            do {
                try manager.moveItem(at: partial, to: destination.url)
            } catch where manager.fileExists(atPath: destination.url.path) {
                // Another copy of the same comic (a second window, a quick reopen) got there
                // first: that one is as good.
            }
        } catch {
            DiagnosticLog.log("Copia temporanea del fumetto non riuscita: \(error.localizedDescription)")
            return nil
        }
        touch(folder)
        prune(root: root, keeping: folder)
        return destination.url
    }

    /// In blocks, not `copyItem`: it can stop half way, and a share is read in big sequential
    /// pieces instead of whatever the system chooses.
    private static func copyInBlocks(from source: URL, to destination: URL, isCancelled: () -> Bool) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        while true {
            if isCancelled() { throw CancellationError() }
            let block = try input.read(upToCount: 4 * 1024 * 1024) ?? Data()
            if block.isEmpty { break }
            try output.write(contentsOf: block)
        }
    }

    /// One folder per version of a file: a comic replaced in the linked folder gets a new one.
    private static func destination(for source: URL, root: URL) -> (url: URL, size: Int64)? {
        // A new `URL`: resource values are cached on the instance.
        let fresh = URL(fileURLWithPath: source.path)
        guard let values = try? fresh.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize else { return nil }
        let fingerprint = "\(source.path)|\(size)|\(values.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        let name = SHA256.hash(data: Data(fingerprint.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        let url = root.appendingPathComponent(name, isDirectory: true).appendingPathComponent(source.lastPathComponent)
        return (url, Int64(size))
    }

    private static func hasRoom(for size: Int64, at folder: URL) -> Bool {
        guard let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity else { return true }
        return Int64(free) > size * 2 + 500_000_000
    }

    private static func touch(_ folder: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: folder.path)
    }

    private static func prune(root: URL, keeping current: URL) {
        let manager = FileManager.default
        let folders = (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        lock.lock()
        let busy = inProgress
        lock.unlock()
        let older = folders
            .filter { $0.lastPathComponent != current.lastPathComponent && !busy.contains($0.lastPathComponent) }
            .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
        for (folder, _) in older.dropFirst(keptComics - 1) {
            try? manager.removeItem(at: folder)
        }
    }
}
