import Foundation
import ImageIO
import UniformTypeIdentifiers
#if canImport(WidgetKit) && !os(tvOS)
import WidgetKit
#endif
#if os(tvOS)
import TVServices
#endif

/// Keeps `ReadingSnapshot` (widgets, Top Shelf) in line with the library: the comics in
/// progress, most recently opened first, with a small copy of each cover.
///
/// Same privacy rules as Spotlight: protected comics never appear, and with the app lock on
/// the snapshot is empty — a widget on the Home Screen must not show what the lock hides.
@MainActor
enum ReadingSnapshotWriter {
    private static let signatureKey = "readingSnapshotSignature"
    nonisolated static let coverPixelSize = 360

    /// The comics to show: opened at least once and not finished, most recent first.
    static func items(for comics: [ComicEntity], appLockEnabled: Bool, isProtected: (ComicEntity) -> Bool) -> [ReadingSnapshot.Item] {
        guard !appLockEnabled else { return [] }
        return comics
            .filter { $0.dateLastOpened != nil && !$0.isFinished && !isProtected($0) }
            .sorted { ($0.dateLastOpened ?? .distantPast) > ($1.dateLastOpened ?? .distantPast) }
            .prefix(ReadingSnapshot.maxItems)
            .compactMap { comic in
                guard let id = comic.id?.uuidString, let opened = comic.dateLastOpened else { return nil }
                return ReadingSnapshot.Item(
                    id: id,
                    title: comic.title ?? "",
                    series: comic.seriesName,
                    page: Int(comic.lastReadPage),
                    pageCount: Int(comic.pageCount),
                    lastOpened: opened,
                    coverFile: comic.safeCoverImageData == nil ? nil : "\(id).jpg"
                )
            }
    }

    static func sync(_ comics: [ComicEntity], defaults: UserDefaults = .standard) {
        // UI tests must not leave anything in the shared container.
        guard !CommandLine.arguments.contains("--uitesting"), let folder = ReadingSnapshot.folder else { return }
        let protection = ProtectedComics.shared
        let items = items(for: comics, appLockEnabled: ParentalLock.shared.isEnabled) { protection.isProtected($0) }
        let snapshot = ReadingSnapshot(items: items)
        guard let encoded = try? JSONEncoder().encode(snapshot) else { return }
        let signature = encoded.base64EncodedString()
        guard defaults.string(forKey: signatureKey) != signature else { return }

        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let covers = Dictionary(uniqueKeysWithValues: comics.compactMap { comic -> (String, ComicEntity)? in
            guard let id = comic.id?.uuidString else { return nil }
            return (id, comic)
        })
        for item in items {
            guard let file = item.coverFile else { continue }
            let target = folder.appendingPathComponent(file)
            guard !fileManager.fileExists(atPath: target.path),
                  let data = covers[item.id]?.safeCoverImageData,
                  let small = thumbnail(of: data) else { continue }
            try? small.write(to: target, options: .atomic)
        }
        // Covers of comics no longer shown: gone (nothing protected or locked stays behind).
        let keep = Set(items.compactMap(\.coverFile) + [ReadingSnapshot.fileName])
        for file in (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? [] where !keep.contains(file) {
            try? fileManager.removeItem(at: folder.appendingPathComponent(file))
        }
        do {
            try encoded.write(to: folder.appendingPathComponent(ReadingSnapshot.fileName), options: .atomic)
            defaults.set(signature, forKey: signatureKey)
        } catch {
            return
        }
        #if canImport(WidgetKit) && !os(tvOS)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
        #if os(tvOS)
        TVTopShelfContentProvider.topShelfContentDidChange()
        #endif
    }

    /// A JPEG at most `coverPixelSize` on its longer side: widgets have a tight memory limit.
    nonisolated static func thumbnail(of data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: coverPixelSize
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
