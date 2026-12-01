import SwiftUI

#if os(iOS)
/// "Scorrimento verticale": the pages one under the other at full width, scrolled
/// continuously like a webtoon instead of turned one at a time.
///
/// - The page at the top of the screen is the current page: it drives the progress, the
///   page counter and the statistics exactly like a page turn does.
/// - Pages are decoded through the reader's `PageImageCache` (same crop/tint options as
///   paged reading) and dropped when they scroll far off-screen, so a 200-page comic never
///   holds 200 decoded bitmaps.
/// - Once a page has been seen its proportions are remembered, so pages above don't change
///   height (and make the content jump) when they reload.
/// - A tap shows or hides the controls; the end of the comic offers the same end card as
///   paged reading.
struct ReaderVerticalScrollView: View {
    let provider: ComicPageProvider
    let pageCache: PageImageCache?
    /// Same options the paged reader (and its prefetch) uses for each page, so cache hits match.
    let options: (Int) -> PageImageCache.ProcessingOptions
    @Binding var currentPage: Int
    let onToggleControls: () -> Void
    let onReachedEnd: () -> Void

    @State private var visiblePage: Int?
    /// width / height of each page seen so far.
    @State private var aspects: [Int: CGFloat] = [:]
    /// False until the stack has scrolled to the saved page: before that the page at the top
    /// is page 1 only because nothing has been laid out yet, and reporting it would overwrite
    /// the reader's saved progress with page 1.
    @State private var isPositioned = false

    var body: some View {
        ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                ForEach(0..<provider.pageCount, id: \.self) { index in
                    VerticalPage(
                        index: index,
                        provider: provider,
                        pageCache: pageCache,
                        options: options(index),
                        aspect: aspects[index],
                        onAspect: { aspects[index] = $0 }
                    )
                    .id(index)
                }
                endOfComic
            }
            .scrollTargetLayout()
        }
        .scrollPosition(id: $visiblePage, anchor: .top)
        .scrollIndicators(.hidden)
        .contentShape(Rectangle())
        .onTapGesture(perform: onToggleControls)
        .task {
            // Let the stack lay out once, jump to the saved page, then let it settle before
            // the top page starts driving the progress.
            try? await Task.sleep(for: .milliseconds(50))
            visiblePage = currentPage
            try? await Task.sleep(for: .milliseconds(400))
            visiblePage = currentPage
            isPositioned = true
        }
        .onChange(of: visiblePage) { _, page in
            guard isPositioned, let page, page != currentPage else { return }
            currentPage = page
        }
        // The saved page arriving late, the slider and "Vai a pagina" move `currentPage`:
        // follow them.
        .onChange(of: currentPage) { _, page in
            if visiblePage != page { visiblePage = page }
        }
        .accessibilityIdentifier("reader.verticalScroll")
    }

    private var endOfComic: some View {
        Button(action: onReachedEnd) {
            Label("Fine del fumetto", systemImage: "checkmark.circle")
                .font(.headline)
                .padding(.vertical, 12)
                .padding(.horizontal, 20)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .tint(.white)
        .padding(.top, 48)
        // Room to scroll it clear of the reader's bottom bar and the home indicator.
        .padding(.bottom, 180)
        .frame(maxWidth: .infinity)
    }
}

private struct VerticalPage: View {
    let index: Int
    let provider: ComicPageProvider
    let pageCache: PageImageCache?
    let options: PageImageCache.ProcessingOptions
    let aspect: CGFloat?
    let onAspect: (CGFloat) -> Void

    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                // Until the page is decoded: its remembered shape, or a typical comic page.
                Color.clear
                    .aspectRatio(aspect ?? (2.0 / 3.0), contentMode: .fit)
                    .overlay(ProgressView().tint(.white))
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement()
        .accessibilityLabel(Text("Pagina \(index + 1) di \(provider.pageCount)"))
        .task {
            guard image == nil else { return }
            let loaded: UIImage?
            if let pageCache {
                loaded = await pageCache.image(at: index, options: options)
            } else {
                loaded = try? provider.image(atPage: index)
            }
            guard !Task.isCancelled, let loaded else { return }
            image = loaded
            if loaded.size.height > 0 { onAspect(loaded.size.width / loaded.size.height) }
        }
        // Far off-screen pages give their bitmap back; the remembered shape keeps the layout.
        .onDisappear { image = nil }
    }
}
#endif
