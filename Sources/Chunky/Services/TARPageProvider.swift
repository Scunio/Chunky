import Foundation

/// CBT comics: a plain TAR archive of page images (sometimes just named `.tar`).
///
/// TAR needs no library: 512-byte headers, each followed by the file's bytes padded to 512.
/// The archive is scanned once for the offsets of the images and `ComicInfo.xml`; pages are
/// then read straight from those offsets, without unpacking anything to disk.
///
/// Handled: classic and ustar headers (name + `prefix`), GNU long names (`L` entries) and PAX
/// `path=` records (`x`/`g` entries), the two ways long paths are written by real-world tools.
final class TARPageProvider: ComicPageProvider {
    private struct Member {
        let path: String
        let offset: UInt64
        let size: Int
    }

    private let fileURL: URL
    private let pages: [Member]
    let comicInfoXML: Data?
    /// One file handle, reads serialized: same reason as `CBZPageProvider.extractionLock`
    /// (the two pages of a spread are loaded on different threads).
    private let handle: FileHandle
    private let readLock = NSLock()

    private static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "bmp"]
    private static let blockSize = 512

    var pageCount: Int { pages.count }

    init(fileURL: URL) throws {
        self.fileURL = fileURL
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { throw ComicReadError.corruptArchive }
        self.handle = handle
        let members = try Self.scan(handle)
        self.pages = members
            .filter { Self.imageExtensions.contains(($0.path as NSString).pathExtension.lowercased()) }
            .filter { !($0.path as NSString).lastPathComponent.hasPrefix("._") }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        if let info = members.first(where: { ($0.path as NSString).lastPathComponent.lowercased() == "comicinfo.xml" }) {
            self.comicInfoXML = try? Self.read(info, from: handle)
        } else {
            self.comicInfoXML = nil
        }
    }

    deinit { try? handle.close() }

    func image(atPage index: Int) throws -> PlatformImage {
        guard let data = try rawData(atPage: index), let image = PlatformImage.from(data: data) else {
            throw ComicReadError.corruptArchive
        }
        return image
    }

    func rawData(atPage index: Int) throws -> Data? {
        guard pages.indices.contains(index) else { throw ComicReadError.pageOutOfRange }
        readLock.lock()
        defer { readLock.unlock() }
        return try Self.read(pages[index], from: handle)
    }

    // MARK: - TAR parsing

    private static func read(_ member: Member, from handle: FileHandle) throws -> Data {
        try handle.seek(toOffset: member.offset)
        guard let data = try handle.read(upToCount: member.size), data.count == member.size else {
            throw ComicReadError.corruptArchive
        }
        return data
    }

    /// Every regular file in the archive with where its bytes start.
    private static func scan(_ handle: FileHandle) throws -> [Member] {
        var members: [Member] = []
        var offset: UInt64 = 0
        var pendingLongName: String?
        var paxPath: String?
        var sawHeader = false

        while true {
            try handle.seek(toOffset: offset)
            guard let header = try handle.read(upToCount: blockSize), header.count == blockSize else { break }
            // Two zero blocks end the archive; one is enough to stop.
            if header.allSatisfy({ $0 == 0 }) { break }
            guard Self.checksumMatches(header) else {
                // Not a TAR at all (or garbage after the end): fail only if nothing was read.
                if !sawHeader { throw ComicReadError.corruptArchive }
                break
            }
            sawHeader = true

            let size = Int(octal(header, 124, 12))
            let type = header[156]
            let dataOffset = offset + UInt64(blockSize)
            let padded = (size + blockSize - 1) / blockSize * blockSize
            defer { offset = dataOffset + UInt64(padded) }

            switch type {
            case UInt8(ascii: "L"):
                // GNU long name: the next entry's real path is this entry's content.
                try handle.seek(toOffset: dataOffset)
                if let data = try handle.read(upToCount: size) {
                    pendingLongName = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
                }
            case UInt8(ascii: "x"), UInt8(ascii: "g"):
                try handle.seek(toOffset: dataOffset)
                if let data = try handle.read(upToCount: size), let path = paxValue("path", in: data), type == UInt8(ascii: "x") {
                    paxPath = path
                }
            case 0, UInt8(ascii: "0"), UInt8(ascii: "7"):
                let path = pendingLongName ?? paxPath ?? headerPath(header)
                pendingLongName = nil
                paxPath = nil
                members.append(Member(path: path, offset: dataOffset, size: size))
            default:
                // Directories, links, devices: nothing to read, and a stale long name or PAX
                // path belongs to them, not to the next file.
                pendingLongName = nil
                paxPath = nil
            }
        }
        guard sawHeader else { throw ComicReadError.corruptArchive }
        return members
    }

    private static func string(_ header: Data, _ start: Int, _ length: Int) -> String {
        let bytes = header[header.startIndex + start ..< header.startIndex + start + length].prefix { $0 != 0 }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// ustar splits long paths into `prefix` + `name`.
    private static func headerPath(_ header: Data) -> String {
        let name = string(header, 0, 100)
        let isUstar = string(header, 257, 5) == "ustar"
        let prefix = isUstar ? string(header, 345, 155) : ""
        return prefix.isEmpty ? name : prefix + "/" + name
    }

    private static func octal(_ header: Data, _ start: Int, _ length: Int) -> UInt64 {
        let field = header[header.startIndex + start ..< header.startIndex + start + length]
        // Base-256 for sizes over 8 GB (high bit set): far beyond a comic, treat as invalid.
        if let first = field.first, first & 0x80 != 0 { return 0 }
        let text = String(decoding: field.prefix { $0 != 0 && $0 != 0x20 }, as: UTF8.self)
        return UInt64(text.trimmingCharacters(in: .whitespaces), radix: 8) ?? 0
    }

    /// Header checksum: the bytes summed with the checksum field itself counted as spaces.
    private static func checksumMatches(_ header: Data) -> Bool {
        let stored = octal(header, 148, 8)
        var sum: UInt64 = 0
        for (index, byte) in header.enumerated() {
            sum += (148..<156).contains(index) ? 0x20 : UInt64(byte)
        }
        return stored == sum
    }

    /// A PAX extended header is a list of `"<length> <key>=<value>\n"` records.
    private static func paxValue(_ key: String, in data: Data) -> String? {
        let text = String(decoding: data, as: UTF8.self)
        for record in text.split(separator: "\n") {
            guard let space = record.firstIndex(of: " ") else { continue }
            let pair = record[record.index(after: space)...]
            if pair.hasPrefix(key + "=") { return String(pair.dropFirst(key.count + 1)) }
        }
        return nil
    }
}
