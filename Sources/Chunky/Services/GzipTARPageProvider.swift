import Foundation
import SWCompression

/// Gzipped TAR comics (`.tar.gz`, `.tgz`, a gzipped `.cbt`): the gzip stream is decompressed
/// once into a plain `.tar` in the caches (Caches/CBT-GZ/<file fingerprint>.tar), which
/// `TARPageProvider` then reads page by page — reopening the comic costs nothing.
///
/// Same staging rule as CB7: decompressed into a private file and moved into place only when
/// complete, so two providers opening the comic at once never read a half-written TAR.
enum GzipTARPageProvider {
    /// Decompression happens in memory (SWCompression): bigger files are refused.
    static let maximumCompressedSize = 1_000_000_000

    static var defaultCacheRoot: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("CBT-GZ", isDirectory: true)
    }

    /// Gzip's magic number: the first two bytes are 1f 8b.
    static func isGzip(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 2), head.count == 2 else { return false }
        return head[head.startIndex] == 0x1f && head[head.startIndex + 1] == 0x8b
    }

    /// The plain TAR inside `url`, decompressed into the cache the first time.
    static func decompressedTAR(for url: URL, cacheRoot: URL? = GzipTARPageProvider.defaultCacheRoot) throws -> URL {
        guard let cacheRoot else { throw ComicReadError.corruptArchive }
        let fileManager = FileManager.default
        let target = cacheRoot.appendingPathComponent(SevenZipPageProvider.fingerprint(of: url) + ".tar")
        if fileManager.fileExists(atPath: target.path) { return target }

        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= maximumCompressedSize else { throw ComicReadError.corruptArchive }
        try fileManager.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        let staging = cacheRoot.appendingPathComponent(".staging-\(UUID().uuidString).tar")
        defer { try? fileManager.removeItem(at: staging) }
        do {
            let compressed = try Data(contentsOf: url, options: .mappedIfSafe)
            let tar = try GzipArchive.unarchive(archive: compressed)
            try tar.write(to: staging)
        } catch {
            throw ComicReadError.corruptArchive
        }
        // Another provider may have finished first: its copy is as good.
        if !fileManager.fileExists(atPath: target.path) {
            try? fileManager.moveItem(at: staging, to: target)
        }
        guard fileManager.fileExists(atPath: target.path) else { throw ComicReadError.corruptArchive }
        return target
    }
}
