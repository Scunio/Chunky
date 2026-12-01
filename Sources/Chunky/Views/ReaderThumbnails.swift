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

/// One thumbnail, with its page number; highlighted when it's on screen.
private struct ThumbnailCell: View {
    let page: Int
    let cache: ThumbnailCache
    let isCurrent: Bool
    let height: CGFloat

    @State private var image: PlatformImage?

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                RoundedRectangle(cornerRadius: 4).fill(Color.gray.opacity(0.25))
                if let image {
                    image.asSwiftUIImage
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                }
            }
            .frame(width: height * 2 / 3, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(isCurrent ? Color.accentColor : .clear, lineWidth: 3)
            )
            Text("\(page + 1)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(isCurrent ? Color.accentColor : .secondary)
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

/// The strip above the reader's bottom bar.
struct ThumbnailStrip: View {
    let pageCount: Int
    let cache: ThumbnailCache
    /// Pages on screen (two in a spread).
    let visiblePages: ClosedRange<Int>
    let rightToLeft: Bool
    let onSelect: (Int) -> Void
    let onShowAll: () -> Void
    let onGoToPage: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        ForEach(0..<pageCount, id: \.self) { page in
                            Button { onSelect(page) } label: {
                                ThumbnailCell(page: page, cache: cache, isCurrent: visiblePages.contains(page), height: 96)
                            }
                            .buttonStyle(.plain)
                            .id(page)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
                // A horizontal ScrollView takes all the height it's offered.
                .frame(height: 132)
                // Manga: page 1 on the right, like the slider below.
                .environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight)
                .onAppear { proxy.scrollTo(visiblePages.lowerBound, anchor: .center) }
                .onChange(of: visiblePages.lowerBound) { _, page in
                    withAnimation { proxy.scrollTo(page, anchor: .center) }
                }
            }
            HStack {
                Button("Vai a pagina…", action: onGoToPage)
                Spacer()
                Button("Tutte le pagine", action: onShowAll)
            }
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
        .accessibilityIdentifier("reader.thumbnailStrip")
    }
}

/// Every page as a grid, full screen.
struct ThumbnailGrid: View {
    let pageCount: Int
    let cache: ThumbnailCache
    let visiblePages: ClosedRange<Int>
    let rightToLeft: Bool
    let onSelect: (Int) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 14)], spacing: 16) {
                        ForEach(0..<pageCount, id: \.self) { page in
                            Button {
                                onSelect(page)
                                dismiss()
                            } label: {
                                ThumbnailCell(page: page, cache: cache, isCurrent: visiblePages.contains(page), height: 150)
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
            .navigationTitle("Tutte le pagine")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fatto") { dismiss() }
                }
            }
        }
        .accessibilityIdentifier("reader.thumbnailGrid")
    }
}
