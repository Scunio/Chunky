import ImageIO
import SwiftUI

/// Page thumbnails in the reader (Settings › Lettura › "Miniature delle pagine", on by default):
/// a tap on the page number opens a strip of small pages above the bottom bar; "Tutte le
/// pagine" opens them as a full-screen grid. A tap on a thumbnail goes to that page (to the
/// spread containing it in double page). Manga run right to left, like the slider.
enum PageThumbnails {
    static let enabledKey = "pageThumbnailsEnabled"
    /// Long side of a thumbnail, in pixels.
    static let pixelSize = 240
}

/// Decoded thumbnails, per provider: small, so a few hundred stay in memory.
final class ThumbnailCache: @unchecked Sendable {
    private let cache = NSCache<NSNumber, PlatformImage>()
    private let provider: ComicPageProvider

    init(provider: ComicPageProvider) {
        self.provider = provider
        cache.countLimit = 400
    }

    func cached(_ page: Int) -> PlatformImage? { cache.object(forKey: NSNumber(value: page)) }

    func load(_ page: Int) async -> PlatformImage? {
        if let hit = cached(page) { return hit }
        let provider = provider
        let image: PlatformImage? = await Task.detached(priority: .utility) {
            // The archive's own bytes, downsampled by ImageIO without decoding the full page;
            // providers without raw bytes (PDF) decode the page and scale it.
            if let data = try? provider.rawData(atPage: page),
               let source = CGImageSourceCreateWithData(data as CFData, nil),
               let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                   kCGImageSourceCreateThumbnailFromImageAlways: true,
                   kCGImageSourceCreateThumbnailWithTransform: true,
                   kCGImageSourceThumbnailMaxPixelSize: PageThumbnails.pixelSize
               ] as CFDictionary) {
                return PlatformImage.make(cgImage: cgImage)
            }
            guard let full = try? provider.image(atPage: page), let cgImage = full.cgImageRepresentation else { return nil }
            let scale = Double(PageThumbnails.pixelSize) / Double(max(cgImage.width, cgImage.height))
            let width = max(Int(Double(cgImage.width) * scale), 1)
            let height = max(Int(Double(cgImage.height) * scale), 1)
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.interpolationQuality = .medium
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return context.makeImage().map { PlatformImage.make(cgImage: $0) }
        }.value
        if let image { cache.setObject(image, forKey: NSNumber(value: page)) }
        return image
    }
}

extension PlatformImage {
    static func make(cgImage: CGImage) -> PlatformImage {
        #if os(macOS)
        NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        #else
        UIImage(cgImage: cgImage)
        #endif
    }
}

/// One thumbnail: the page number only in the grid (the strip has the counter right below).
private struct ThumbnailCell: View {
    let page: Int
    let cache: ThumbnailCache
    let isCurrent: Bool
    let width: CGFloat
    var showsNumber = false
    var isBookmarked = false

    @State private var image: PlatformImage?

    var body: some View {
        VStack(spacing: 4) {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.12))
                if let image {
                    image.asSwiftUIImage
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if isBookmarked {
                    Image(systemName: "bookmark.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .padding(4)
                }
            }
            .frame(width: width, height: width * 1.5)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(isCurrent ? Color.white : .clear, lineWidth: 2)
            )
            if showsNumber {
                Text("\(page + 1)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(isCurrent ? .primary : .secondary)
            }
        }
        .task(id: page) {
            image = cache.cached(page)
            if image == nil { image = await cache.load(page) }
        }
        .accessibilityElement()
        .accessibilityLabel(Text("Pagina \(page + 1)"))
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
    }
}

/// The strip at the top of the expanded bottom panel: the current page always in the middle,
/// a bit bigger, the others dimmed (as in Books' scrubber).
struct ThumbnailStrip: View {
    let pageCount: Int
    let cache: ThumbnailCache
    /// Pages on screen (two in a spread).
    let visiblePages: ClosedRange<Int>
    let rightToLeft: Bool
    let onSelect: (Int) -> Void

    @State private var centered: Int?
    #if os(macOS)
    @State private var isHovering = false
    @State private var wheelMonitor: Any?
    @State private var wheelRemainder: CGFloat = 0
    #endif
    #if os(macOS)
    private static let width: CGFloat = 64
    private static let height: CGFloat = 120
    #else
    private static let width: CGFloat = 48
    private static let height: CGFloat = 96
    #endif

    var body: some View {
        GeometryReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 6) {
                    ForEach(0..<pageCount, id: \.self) { page in
                        let current = visiblePages.contains(page)
                        Button { onSelect(page) } label: {
                            ThumbnailCell(page: page, cache: cache, isCurrent: current, width: Self.width)
                                .scaleEffect(current ? 1.18 : 1)
                                .shadow(color: .black.opacity(current ? 0.4 : 0), radius: 4)
                                .opacity(current ? 1 : 0.6)
                        }
                        .buttonStyle(.plain)
                        #if os(macOS)
                        .help("Pagina \(page + 1)")
                        #endif
                        .id(page)
                    }
                }
                .scrollTargetLayout()
            }
            // Margins so the first and last page can sit in the middle too.
            .contentMargins(.horizontal, max((proxy.size.width - Self.width) / 2, 0), for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $centered, anchor: .center)
            // Manga: page 1 on the right, like the slider below.
            .environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight)
            .onAppear {
                centered = visiblePages.lowerBound
                #if os(macOS)
                installWheelMonitor()
                #endif
            }
            #if os(macOS)
            .onDisappear {
                if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) }
                wheelMonitor = nil
            }
            .onHover { isHovering = $0 }
            #endif
            .onChange(of: visiblePages.lowerBound) { _, page in
                withAnimation(.snappy) { centered = page }
            }
        }
        .frame(height: Self.height)
        .padding(.vertical, 10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Miniature delle pagine"))
        .accessibilityIdentifier("reader.thumbnailStrip")
    }
}

#if os(macOS)
private extension ThumbnailStrip {
    /// A mouse wheel only scrolls vertically, and the strip is horizontal: while the pointer is
    /// over it, vertical wheel/trackpad movement steps through the pages (horizontal movement is
    /// left to the scroll view).
    func installWheelMonitor() {
        guard wheelMonitor == nil else { return }
        wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            guard isHovering, abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) else { return event }
            wheelRemainder += event.scrollingDeltaY
            let step = event.hasPreciseScrollingDeltas ? 24 : 1
            let pages = Int(wheelRemainder / CGFloat(step))
            guard pages != 0 else { return nil }
            wheelRemainder -= CGFloat(pages * step)
            // Wheel down = further on, in reading order (a manga strip runs right to left).
            let current = centered ?? visiblePages.lowerBound
            withAnimation(.snappy) { centered = min(max(current - pages, 0), pageCount - 1) }
            return nil
        }
    }
}
#endif

/// Every page as a grid, full screen and dark like the reader.
struct ThumbnailGrid: View {
    let pageCount: Int
    let cache: ThumbnailCache
    let visiblePages: ClosedRange<Int>
    let rightToLeft: Bool
    let bookmarked: Set<Int>
    let onSelect: (Int) -> Void
    let onGoToPage: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 12)], spacing: 16) {
                        ForEach(0..<pageCount, id: \.self) { page in
                            Button {
                                onSelect(page)
                                dismiss()
                            } label: {
                                ThumbnailCell(page: page, cache: cache, isCurrent: visiblePages.contains(page),
                                              width: 100, showsNumber: true, isBookmarked: bookmarked.contains(page))
                            }
                            .buttonStyle(.plain)
                            .id(page)
                        }
                    }
                    .padding(16)
                }
                .environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight)
                .onAppear { proxy.scrollTo(visiblePages.lowerBound, anchor: .center) }
            }
            .background(Color.black)
            .navigationTitle("Tutte le pagine")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                // Both on the right: the left of a sheet's bar is where people look to close it.
                ToolbarItemGroup(placement: .confirmationAction) {
                    Button {
                        dismiss()
                        onGoToPage()
                    } label: {
                        Label("Vai a pagina…", systemImage: "number")
                    }
                    SheetCloseButton { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .accessibilityIdentifier("reader.thumbnailGrid")
    }
}
