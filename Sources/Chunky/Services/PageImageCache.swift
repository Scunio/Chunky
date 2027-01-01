import CoreGraphics
import Foundation
import ImageIO
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Cache of already-processed page images (crop, upscaling, tint), with prefetch around
/// an index.
///
/// It exists to solve a specific problem with the macOS pager: without a cache, every page
/// change recreates the view and re-decodes from disk (a spinner on every page), because
/// `provider.image(atPage:)` has no memory of its own — every call re-extracts and re-decodes.
/// With the cache, prefetch around the current page almost always finishes before
/// the user turns the page, so the next request finds the result already ready.
///
/// `PlatformImage` (`UIImage`/`NSImage`) isn't `Sendable`; crossing the actor
/// boundary is nonetheless safe because there's no shared mutation (each image is created
/// once and never modified again), but the compiler can't know that on its own.
actor PageImageCache {
    struct ProcessingOptions: Equatable {
        var autoCrop: Bool
        var autoTintContrast: Bool
        var upscaleTargetSize: CGSize?
        /// Applied after crop. Part of the cache key, not just compared: two variants of one
        /// page must not evict each other.
        var transform: PageTransform = .none

        static func == (lhs: ProcessingOptions, rhs: ProcessingOptions) -> Bool {
            lhs.autoCrop == rhs.autoCrop
                && lhs.autoTintContrast == rhs.autoTintContrast
                && lhs.upscaleTargetSize == rhs.upscaleTargetSize
                && lhs.transform == rhs.transform
        }
    }

    private struct Key: Hashable {
        let index: Int
        let transform: PageTransform
    }

    private struct Entry {
        let image: PlatformImage
        let options: ProcessingOptions
        /// Bytes occupied by the decoded bitmap, measured only once here: on macOS
        /// `cgImageRepresentation` re-renders on every access, so it shouldn't be called
        /// repeatedly.
        let cost: Int
    }

    private let provider: ComicPageProvider
    private var entries: [Key: Entry] = [:]
    private var accessOrder: [Key] = []
    /// A cap in bytes, not in page count: a decoded page occupies
    /// width × height × 4, so 8 pages are ~100 MB on iPhone and more than double that on an
    /// iPad Pro. Counting them says nothing about the memory actually committed.
    private let costLimit: Int
    /// Below this threshold nothing is evicted regardless: with huge pages the byte cap
    /// would shrink the cache to a single entry, causing constant re-reading.
    private let minimumEntries: Int
    /// Safety limit on the number of entries, so the dictionary doesn't grow unbounded
    /// when pages are tiny.
    private let maximumEntries: Int
    private var totalCost = 0
    private var memoryWarningObserver: (any NSObjectProtocol)?
    private var backgroundObserver: (any NSObjectProtocol)?

    #if os(macOS)
    /// macOS: a synchronous, main-thread-readable mirror of the pages already processed, so a
    /// freshly created `PageView` (the pager rebuilds it on every turn via `.id(currentPage)`)
    /// can show a prefetched page on its very first frame instead of a spinner while it waits
    /// for an `await` hop into this actor. `NSCache` is thread-safe; entries are only ever
    /// written by the actor and only ever read elsewhere.
    nonisolated let readyImages = ReadyImageStore()

    final class ReadyImageStore: @unchecked Sendable {
        private final class Box {
            let image: PlatformImage
            let options: ProcessingOptions
            init(image: PlatformImage, options: ProcessingOptions) {
                self.image = image
                self.options = options
            }
        }

        /// Only the untransformed variant: page transforms are iPhone and iPad only.
        private let cache: NSCache<NSNumber, Box> = {
            let cache = NSCache<NSNumber, Box>()
            // Small on purpose: the actor's own LRU is the real budget, this only needs to
            // cover the prefetch window around the current page.
            cache.countLimit = 12
            return cache
        }()

        func image(at index: Int, options: ProcessingOptions) -> PlatformImage? {
            guard let box = cache.object(forKey: NSNumber(value: index)), box.options == options else { return nil }
            return box.image
        }

        fileprivate func set(_ image: PlatformImage, at index: Int, options: ProcessingOptions) {
            cache.setObject(Box(image: image, options: options), forKey: NSNumber(value: index))
        }

        fileprivate func remove(_ index: Int) {
            cache.removeObject(forKey: NSNumber(value: index))
        }

        fileprivate func removeAll() {
            cache.removeAllObjects()
        }
    }
    #endif

    /// Registered on the first request and not in `init`: `init` isn't isolated on the actor, so
    /// it can't touch its properties (in Swift 6 this is an error). Here we're already inside the actor.
    private func startObservingMemoryWarningsIfNeeded() {
        #if canImport(UIKit)
        guard memoryWarningObserver == nil else { return }
        // The byte cap is an estimate: if the system asks for memory, everything is dropped except the
        // page in use, instead of waiting for iOS to kill the app.
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { await self?.dropAllButMostRecent() }
        }
        // In the background a suspended app gets no memory warning before iOS ends it, and it
        // ends the largest ones first: keeping up to `defaultCostLimit` of decoded pages there
        // made the open comic disappear after a while with the screen locked. Everything goes:
        // the visible page is still held by its own view, so coming back shows it at once,
        // and the others are decoded again on demand.
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { await self?.dropAllButMostRecent(0) }
        }
        #endif
    }

    init(
        provider: ComicPageProvider,
        costLimit: Int = PageImageCache.defaultCostLimit(),
        minimumEntries: Int = 3,
        maximumEntries: Int = 64
    ) {
        self.provider = provider
        self.costLimit = costLimit
        self.minimumEntries = minimumEntries
        self.maximumEntries = maximumEntries
    }

    deinit {
        if let memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
        if let backgroundObserver {
            NotificationCenter.default.removeObserver(backgroundObserver)
        }
    }

    /// A cautious fraction of the device's RAM. It's not the *available* memory: iOS
    /// kills apps well before it runs out, so the fraction is low and capped on top,
    /// so as not to end up committing hundreds of MB on an iPad just because it has plenty.
    static func defaultCostLimit() -> Int {
        let physical = ProcessInfo.processInfo.physicalMemory
        let share = Int(min(physical / 24, UInt64(Int.max)))
        return min(max(share, 64 * 1024 * 1024), 192 * 1024 * 1024)
    }

    /// The options are part of the key, not just the index: `prefetchAroundCurrentPage` and
    /// `PageView.loadImage` compute `upscaleTargetSize` from two different sizes (the whole
    /// viewport versus the single page's frame, which in double-page mode is about half).
    /// Without this comparison, a cache hit could return an image processed for a
    /// different size than the one requested — wrong, not just stale.
    func image(at index: Int, options: ProcessingOptions) -> PlatformImage? {
        startObservingMemoryWarningsIfNeeded()
        let key = Key(index: index, transform: options.transform)
        if let cached = entries[key], cached.options == options {
            touch(key)
            #if os(macOS)
            readyImages.set(cached.image, at: index, options: options)
            #endif
            return cached.image
        }
        guard let processed = process(index: index, options: options) else { return nil }
        store(index: index, image: processed, options: options)
        return processed
    }

    /// Processes ahead of time the pages within `radius` of `index`, nearest first.
    func prefetch(around index: Int, radius: Int, pageCount: Int, options: ProcessingOptions) async {
        let offsets = [0] + (radius > 0 ? (1...radius).flatMap { [$0, -$0] } : [])
        await prefetch(offsets.map { index + $0 }.filter { $0 >= 0 && $0 < pageCount }.map { ($0, options) })
    }

    /// Processes ahead of time the given pages, in the given order (the caller sorts them by
    /// distance from the current page, forward first), each with its own options — in double
    /// page a paired page and a lone one are laid out at different sizes, so their upscaling
    /// target (part of the cache key) differs too.
    ///
    /// It stops where the byte budget ends: a page never makes room for one listed after it.
    /// Going on would evict the nearest pages for farther ones, and the next page turn would
    /// decode the whole window again — seven pages per turn with large scans or PDFs.
    func prefetch(_ requests: [(index: Int, options: ProcessingOptions)]) async {
        startObservingMemoryWarningsIfNeeded()
        let listed = requests.map { Key(index: $0.index, transform: $0.options.transform) }
        var wanted: Set<Key> = []
        var wantedCost = 0
        // Pages of one comic are about the same size: the largest seen so far in this batch
        // tells whether the next one can fit, without decoding it just to throw it away.
        var largestCost = 0
        for request in requests {
            // `.task(id: currentPage)` in ReaderView cancels the previous batch on every
            // page change, but an actor doesn't interrupt an already-running call on its own:
            // without this check, flipping through pages quickly would queue up multiple
            // batches for positions already passed, which would still end up being
            // processed before the `image(at:)` request for the page actually reached.
            guard !Task.isCancelled else { return }
            let key = Key(index: request.index, transform: request.options.transform)
            if let existing = entries[key], existing.options == request.options {
                // The minimum is kept even over budget, as `evictIfNeeded` does.
                guard wanted.count < minimumEntries || wantedCost + existing.cost <= costLimit else { return }
                #if os(macOS)
                // Keep it warm in the synchronous mirror too (it may have been evicted there).
                readyImages.set(existing.image, at: request.index, options: request.options)
                #endif
                wanted.insert(key)
                wantedCost += existing.cost
                largestCost = max(largestCost, existing.cost)
                continue
            }
            guard wanted.count < minimumEntries || wantedCost + largestCost <= costLimit else { return }
            guard let processed = process(index: request.index, options: request.options) else { continue }
            let cost = Self.cost(of: processed)
            guard wanted.count < minimumEntries || wantedCost + cost <= costLimit else { return }
            wanted.insert(key)
            wantedCost += cost
            largestCost = max(largestCost, cost)
            store(index: request.index, image: processed, options: request.options, keeping: wanted, listed: listed)
            // An actor serializes calls: without yielding here, a prefetch batch would keep
            // the `image(at:)` request for the page the user just landed on queued for its
            // entire duration, instead of the few milliseconds of a single page already ready.
            await Task.yield()
        }
    }

    /// To be called when the processing settings change (crop, tint, upscaling):
    /// the entries in cache were processed with the previous options.
    func purge() {
        entries.removeAll()
        accessOrder.removeAll()
        totalCost = 0
        #if os(macOS)
        readyImages.removeAll()
        #endif
    }

    /// Response to a memory warning: only the most recently used page is kept, which is
    /// the one on screen, and the prefetch is left to rebuild the rest.
    func dropAllButMostRecent(_ keep: Int = 1) {
        guard accessOrder.count > keep else { return }
        for key in accessOrder.dropLast(keep) {
            if let removed = entries.removeValue(forKey: key) { totalCost -= removed.cost }
        }
        accessOrder = Array(accessOrder.suffix(keep))
    }

    /// To be called before retrying a page whose read has failed: it removes nothing if
    /// there's nothing in cache (a failure never reaches `store`), but a second attempt
    /// after a partial failure — e.g. the archive was temporarily unreachable from
    /// iCloud — must not find some stale entry and return it without retrying.
    func invalidate(_ index: Int) {
        for key in entries.keys.filter({ $0.index == index }) {
            if let removed = entries.removeValue(forKey: key) { totalCost -= removed.cost }
        }
        accessOrder.removeAll { $0.index == index }
        #if os(macOS)
        readyImages.remove(index)
        #endif
    }

    private func process(index: Int, options: ProcessingOptions) -> PlatformImage? {
        #if os(macOS)
        guard var loaded = Self.decodedPage(provider: provider, index: index) else { return nil }
        #else
        guard var loaded = try? provider.image(atPage: index) else { return nil }
        #endif
        if options.autoCrop {
            loaded = ImageProcessing.autoCropWhiteBorders(loaded)
        }
        loaded = options.transform.applied(to: loaded)
        if options.autoTintContrast {
            loaded = ImageProcessing.autoTintAndContrast(loaded)
        }
        if let targetSize = options.upscaleTargetSize {
            loaded = ImageProcessing.upscaleIfNeeded(loaded, targetSize: targetSize)
        }
        #if os(iOS) || os(tvOS)
        // `UIImage(data:)` decodes lazily, at first draw — on the main thread, mid page-turn.
        // Decoding here, on the actor, is the UIKit counterpart of what `decodedPage` does
        // with ImageIO on macOS. Falls back to the lazy image if the decode isn't possible.
        if let prepared = loaded.preparingForDisplay() {
            loaded = prepared
        }
        #endif
        return loaded
    }

    private func store(index: Int, image: PlatformImage, options: ProcessingOptions, keeping wanted: Set<Key> = [], listed: [Key] = []) {
        let key = Key(index: index, transform: options.transform)
        if let previous = entries[key] { totalCost -= previous.cost }
        let cost = Self.cost(of: image)
        entries[key] = Entry(image: image, options: options, cost: cost)
        totalCost += cost
        touch(key)
        #if os(macOS)
        readyImages.set(image, at: index, options: options)
        #endif
        evictIfNeeded(keeping: wanted, listed: listed)
    }

    /// A prefetch never evicts the pages in `wanted`. Among the others it drops the ones it
    /// didn't list first, least recently used first, then the listed ones from the farthest:
    /// age alone would drop the previous page, listed after pages farther ahead.
    private func evictIfNeeded(keeping wanted: Set<Key>, listed: [Key]) {
        while totalCost > costLimit || entries.count > maximumEntries {
            guard entries.count > minimumEntries,
                  let oldest = accessOrder.first(where: { !wanted.contains($0) && !listed.contains($0) })
                    ?? listed.last(where: { entries[$0] != nil && !wanted.contains($0) }) else { return }
            accessOrder.removeAll { $0 == oldest }
            if let removed = entries.removeValue(forKey: oldest) { totalCost -= removed.cost }
            #if os(macOS)
            readyImages.remove(oldest.index)
            #endif
        }
    }

    #if os(macOS)
    /// `NSImage(data:)` (what `provider.image(atPage:)` returns for CBZ/CBR) decodes lazily,
    /// at first draw — i.e. on the main thread, in the middle of the page-turn animation,
    /// however early the prefetch ran. ImageIO with `ShouldCacheImmediately` decodes here, on
    /// the actor, at full resolution (zoom goes up to 5×, so no downsampling to the viewport)
    /// and with the EXIF orientation applied, the same way `CoverThumbnailCache` does for
    /// covers. Formats without raw bytes (PDF, already rendered eagerly into a bitmap) or bytes
    /// ImageIO can't read fall back to the provider's own image.
    private static func decodedPage(provider: ComicPageProvider, index: Int) -> PlatformImage? {
        if let data = try? provider.rawData(atPage: index),
           let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let pixelWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
           let pixelHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
           pixelWidth > 0, pixelHeight > 0,
           let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
               kCGImageSourceCreateThumbnailFromImageAlways: true,
               kCGImageSourceShouldCacheImmediately: true,
               kCGImageSourceCreateThumbnailWithTransform: true,
               kCGImageSourceThumbnailMaxPixelSize: max(pixelWidth, pixelHeight)
           ] as CFDictionary) {
            // Real size, not `.zero`: `Image(nsImage:)` derives the aspect ratio from it.
            return PlatformImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        }
        return try? provider.image(atPage: index)
    }
    #endif

    /// `bytesPerRow * height` and not `width * height * 4`: it's the actual allocation, row
    /// alignment included. If the bitmap isn't reachable a large page is assumed, so
    /// a wrong estimate errs on the side of caution instead of inflating the cache.
    private static func cost(of image: PlatformImage) -> Int {
        guard let bitmap = image.cgImageRepresentation else { return 16 * 1024 * 1024 }
        return max(bitmap.bytesPerRow * bitmap.height, 1)
    }

    private func touch(_ key: Key) {
        accessOrder.removeAll { $0 == key }
        accessOrder.append(key)
    }
}
