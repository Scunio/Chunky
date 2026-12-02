import Foundation
import SWCompression

/// CB7 comics: a 7-Zip archive of page images.
///
/// 7-Zip archives are usually "solid" (all files compressed as one stream), so a single page
/// can't be read without decompressing everything before it. The archive is unpacked once into
/// a cache folder (Caches/CB7/<file fingerprint>) and the pages are then read from there, so
/// turning pages costs no decompression and reopening the comic is instant.
final class SevenZipPageProvider: ComicPageProvider {
    private let pageURLs: [URL]
    let comicInfoXML: Data?

    private static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "bmp"]

    /// Serializes "is the unpacked copy there? otherwise put mine in place" across providers.
    private static let publishLock = NSLock()

    var pageCount: Int { pageURLs.count }

    init(fileURL: URL, cacheRoot: URL? = SevenZipPageProvider.defaultCacheRoot) throws {
        guard let cacheRoot else { throw ComicReadError.corruptArchive }
        let folder = cacheRoot.appendingPathComponent(Self.fingerprint(of: fileURL), isDirectory: true)
        let fileManager = FileManager.default
        let marker = folder.appendingPathComponent(".complete")
        if !fileManager.fileExists(atPath: marker.path) {
            // Unpacked into a private folder and moved into place only when complete: two
            // providers opening the same comic at once (thumbnail at import + the reader) never
            // write into, or delete, each other's half-unpacked folder.
            try fileManager.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
            let staging = cacheRoot.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
            defer { try? fileManager.removeItem(at: staging) }
            try Self.unpack(fileURL, into: staging)
            fileManager.createFile(atPath: staging.appendingPathComponent(".complete").path, contents: Data())
            // Check-then-replace under a lock: without it a provider that finished a moment later
            // could see no marker, then delete the folder another one had just completed (and
            // was already reading) before moving its own copy in.
            Self.publishLock.lock()
            if !fileManager.fileExists(atPath: marker.path) {
                try? fileManager.removeItem(at: folder)   // only ever a leftover without the marker
                // Lost the race to another provider that just finished: its copy is as good.
                try? fileManager.moveItem(at: staging, to: folder)
            }
            Self.publishLock.unlock()
            guard fileManager.fileExists(atPath: marker.path) else { throw ComicReadError.corruptArchive }
        }
        let files = Self.files(in: folder)
        pageURLs = files
            .filter { Self.imageExtensions.contains($0.pathExtension.lowercased()) }
            .filter { !$0.lastPathComponent.hasPrefix("._") }
            .sorted { Self.relativePath($0, in: folder).localizedStandardCompare(Self.relativePath($1, in: folder)) == .orderedAscending }
        comicInfoXML = files
            .first { $0.lastPathComponent.lowercased() == "comicinfo.xml" }
            .flatMap { try? Data(contentsOf: $0) }
        guard !pageURLs.isEmpty else { throw ComicReadError.corruptArchive }
    }

    func image(atPage index: Int) throws -> PlatformImage {
        guard let data = try rawData(atPage: index), let image = PlatformImage.from(data: data) else {
            throw ComicReadError.corruptArchive
        }
        return image
    }

    func rawData(atPage index: Int) throws -> Data? {
        guard pageURLs.indices.contains(index) else { throw ComicReadError.pageOutOfRange }
        return try Data(contentsOf: pageURLs[index])
    }

    // MARK: - Cache

    /// Caches/CB7: the system may purge it when space runs out, the archive is unpacked again
    /// on the next open.
    static var defaultCacheRoot: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("CB7", isDirectory: true)
    }

    /// Name + size + modification date: a replaced file with the same name gets a new folder.
    static func fingerprint(of fileURL: URL) -> String {
        let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = values?.fileSize ?? 0
        let date = Int(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)
        let raw = "\(fileURL.lastPathComponent)|\(size)|\(date)"
        // FNV-1a: short, stable across launches (unlike `hashValue`).
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in raw.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }

    private static func unpack(_ fileURL: URL, into folder: URL) throws {
        let data: Data
        let entries: [SevenZipEntry]
        do {
            data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
            entries = try SevenZipContainer.open(container: data)
        } catch {
            throw ComicReadError.corruptArchive
        }
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        for entry in entries where entry.info.type == .regular {
            guard let content = entry.data, let target = safeURL(for: entry.info.name, in: folder) else { continue }
            try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: target)
        }
    }

    /// The entry's path inside `folder`, or nil if it would escape it ("../" in a crafted archive).
    static func safeURL(for entryName: String, in folder: URL) -> URL? {
        let components = entryName
            .replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/")
            .map(String.init)
            .filter { !$0.isEmpty && $0 != "." }
        guard !components.isEmpty, !components.contains("..") else { return nil }
        return components.reduce(folder) { $0.appendingPathComponent($1) }
    }

    private static func files(in folder: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey]
        ) else { return [] }
        return enumerator.compactMap { $0 as? URL }.filter {
            (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
    }

    private static func relativePath(_ url: URL, in folder: URL) -> String {
        String(url.standardizedFileURL.path.dropFirst(folder.standardizedFileURL.path.count))
    }
}
