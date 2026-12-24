import Foundation

/// A provider that can move to another copy of the same comic while it's being read, without
/// the reader noticing (see `FolderReadingCache`).
final class SwitchablePageProvider: ComicPageProvider, @unchecked Sendable {
    private let lock = NSLock()
    private let original: ComicPageProvider
    private var current: ComicPageProvider
    let pageCount: Int
    let comicInfoXML: Data?

    init(_ provider: ComicPageProvider) {
        original = provider
        current = provider
        pageCount = provider.pageCount
        comicInfoXML = provider.comicInfoXML
    }

    private var provider: ComicPageProvider {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    /// Ignored if the new one doesn't have the same pages.
    func switchTo(_ provider: ComicPageProvider) {
        guard provider.pageCount == pageCount else { return }
        lock.lock()
        current = provider
        lock.unlock()
    }

    /// The copy lives in Caches and can be removed under the reader's feet: then the original.
    private func read<Value>(_ body: (ComicPageProvider) throws -> Value) throws -> Value {
        let active = provider
        do {
            return try body(active)
        } catch where active as AnyObject !== original as AnyObject && !isPageOutOfRange(error) {
            return try body(original)
        }
    }

    private func isPageOutOfRange(_ error: Error) -> Bool {
        if case ComicReadError.pageOutOfRange = error { return true }
        return false
    }

    func image(atPage index: Int) throws -> PlatformImage {
        try read { try $0.image(atPage: index) }
    }

    func coverImage(atPage index: Int, maxDimension: CGFloat) throws -> PlatformImage {
        try read { try $0.coverImage(atPage: index, maxDimension: maxDimension) }
    }

    func rawData(atPage index: Int) throws -> Data? {
        try read { try $0.rawData(atPage: index) }
    }

    func pagePixelSize(atPage index: Int) throws -> CGSize? {
        try read { try $0.pagePixelSize(atPage: index) }
    }

    func textLines(atPage index: Int) throws -> [RecognizedTextLine]? {
        try read { try $0.textLines(atPage: index) }
    }
}

private let copyQueue = DispatchQueue(label: "chunky.folder-reading-copy", qos: .utility)

extension ComicPageProviderFactory {
    /// The provider the reader opens a linked folder's comic with: on the temporary copy when
    /// there is one, otherwise on the original while the copy is being made.
    static func makeFolderReadingProvider(for url: URL, format: ComicFormat, cacheRoot: URL = FolderReadingCache.defaultRoot) throws -> ComicPageProvider {
        // CB7 is already unpacked on this device when opened: a copy would add nothing.
        guard format != .cb7 else { return try makeProvider(for: url, format: format) }
        if let copy = FolderReadingCache.cachedCopy(of: url, root: cacheRoot) {
            if let provider = try? makeProvider(for: copy, format: format) { return provider }
            FolderReadingCache.discard(copy)
        }
        let switchable = SwitchablePageProvider(try makeProvider(for: url, format: format))
        // One copy at a time, so the comic being read isn't competing with ones already closed;
        // a closed comic (its provider gone) is skipped, or stopped between blocks.
        copyQueue.async { [weak switchable] in
            guard switchable != nil,
                  let copy = FolderReadingCache.store(url, root: cacheRoot, isCancelled: { switchable == nil }),
                  let provider = try? makeProvider(for: copy, format: format) else { return }
            switchable?.switchTo(provider)
        }
        return switchable
    }
}
