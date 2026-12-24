import SwiftUI
#if os(iOS)
import UIKit
#endif

private struct PageProcessingSettings: Equatable {
    let autoCrop: Bool
    let autoTintContrast: Bool
    let upscale: Bool
    var transform: PageTransform = .none
}

// Content of a page or spread: which image to show, how to load it and how to size it.
// Extracted from `ReaderSupportViews.swift`; the zoom layer lives in
// `ReaderZoomViews.swift`, the pager in `ReaderPagerViews.swift`.

/// Shows a single page, or two side by side in double-page mode. In an environment with
/// layoutDirection .rightToLeft, the HStack is automatically mirrored by SwiftUI: the page
/// with the lower index therefore ends up on the right, as per manga convention.
struct PageSpreadView: View {
    let provider: ComicPageProvider
    let leadingIndex: Int
    /// With "cover alone" enabled, not every spread has the same width (the cover is 1
    /// page, the rest are 2), so the full pagination is needed to know whether *this*
    /// particular spread shows one page or two.
    let pagination: ReaderPagination
    let isZoomed: Binding<Bool>
    /// macOS only: when present, `PageView`s consult it instead of re-decoding from disk on
    /// every reappearance. `nil` on iOS, where the problem doesn't exist (the
    /// `UIHostingController` cache in `PageTurnPager` already avoids the reappearance).
    var imageCache: PageImageCache?
    /// A wide page shown turned on a tall screen: only ever set for a lone page.
    var transform: PageTransform = .none
    #if os(iOS)
    /// True only for the spread that's actually shown: the pager also keeps 1-2 nearby
    /// spreads alive for swiping, and each one mounts its own
    /// `ZoomableImageView`/`SpreadZoomableImageView` with gesture recognizers attached to the
    /// `window` (see the comment there). Without this flag, pinch/double-tap on ANY spread
    /// also reaches the ones off-screen — verified live with debug logs: a pinch on one page
    /// triggered `.began` on three different `Coordinator`s at the same time, and a
    /// preloaded spread could end up with a "ghost" zoom that then appeared cropped as soon
    /// as it became the visible one.
    var isActive: Bool = true
    /// Same zone map `PageTapZones` uses for tap-to-turn-page, handed down so the zoom
    /// coordinators can exclude the page-turn zones from double-tap-to-zoom — see the
    /// comment on `ZoomableImageView.Coordinator.handleDoubleTap`.
    var tapZoneOptions = PageTapZoneGeometry.Options(
        oneHanded: false, oneHandedReversed: false, rightToLeft: false,
        hotCorners: false, zonesEnabled: false, topInset: 0, bottomInset: 0
    )
    @Environment(\.layoutDirection) private var layoutDirection
    #elseif os(macOS)
    /// False for the neighbouring spreads `ReaderContentView.macPersistentPager` keeps mounted
    /// off-screen: their pages drop any zoom when they leave the screen and ignore ⌘+/⌘−/⌘0.
    var isActive: Bool = true
    @AppStorage("singlePageZoomMode") private var singlePageZoomMode = PageZoomMode.fitPage
    @AppStorage("doublePageZoomMode") private var doublePageZoomMode = PageZoomMode.fitPage
    /// Same choice `PageView.effectiveZoomMode` makes: "Fit width" is a plain scroll view.
    private var macZoomMode: PageZoomMode {
        pagination.pageStep > 1 ? doublePageZoomMode : singlePageZoomMode
    }
    #endif
    #if os(macOS) || os(iOS)
    /// The upscaling target for each page, computed once by `ReaderContentView` and shared
    /// with its prefetch, so the two always build the same `ProcessingOptions` (part of the
    /// cache key) — previously the prefetch guessed half the viewport while a paired page
    /// asked for `height * 2/3`, and every double-page request missed the cache.
    var upscaleTargetSize: (Int) -> CGSize? = { _ in nil }
    #endif

    /// True only if this specific spread contains two pages: with `coverIsAlone`, the
    /// spread that starts at the cover (index 0) stays 1 wide even at step 2.
    private var showsSecondPage: Bool { pagination.showsSecondPage(from: leadingIndex) }

    var body: some View {
        // The GeometryReader here (no longer inside each PageView) is what lets the two
        // pages of a spread touch each other: by passing a fixed height and letting the
        // width follow the image's proportions, the HStack sizes them based on their own
        // content instead of always splitting the space in half — which is what caused the
        // black band between pages (each centered within its own half, with independent
        // margins instead of joined ones).
        GeometryReader { proxy in
            #if os(iOS)
            // On iOS, with two pages, a single zoom container for the whole pair (as Aidoku
            // does with `ReaderDoublePageViewController`) instead of two independent
            // `PageView`s: this allows zooming into a detail that straddles the two pages,
            // which is impossible with two separate scroll views — and it's also why, with
            // two independent ones, you'd need to guess which of the two the pinch should
            // "win".
            if showsSecondPage {
                SpreadPairView(
                    provider: provider,
                    leadingIndex: leadingIndex,
                    rightToLeft: layoutDirection == .rightToLeft,
                    height: proxy.size.height,
                    width: proxy.size.width,
                    isZoomed: isZoomed,
                    imageCache: imageCache,
                    isActive: isActive,
                    tapZoneOptions: tapZoneOptions,
                    upscaleTargetSize: upscaleTargetSize
                )
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
            } else {
                PageView(
                    provider: provider, index: leadingIndex, isDoublePage: pagination.pageStep > 1,
                    isZoomed: isZoomed, imageCache: imageCache, pairedHeight: nil, isActive: isActive,
                    tapZoneOptions: tapZoneOptions, upscaleTargetSizeOverride: upscaleTargetSize(leadingIndex),
                    transform: transform
                )
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
            }
            #elseif os(macOS)
            // One zoom for the whole spread: both pages grow and pan together.
            MacSpreadZoomView(isEnabled: macZoomMode != .fitWidth, isActive: isActive, isZoomed: isZoomed) {
                spreadPages(height: proxy.size.height)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
            #else
            spreadPages(height: proxy.size.height)
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
            #endif
        }
    }

    #if !os(iOS)
    private func spreadPages(height: CGFloat) -> some View {
        HStack(spacing: 0) {
            pageView(index: leadingIndex, pairedHeight: showsSecondPage ? height : nil)
            if showsSecondPage {
                pageView(index: leadingIndex + 1, pairedHeight: height)
            }
        }
    }

    private func pageView(index: Int, pairedHeight: CGFloat?) -> PageView {
        var view = PageView(
            provider: provider, index: index, isDoublePage: pagination.pageStep > 1,
            isZoomed: isZoomed, imageCache: imageCache, pairedHeight: pairedHeight
        )
        #if os(macOS)
        view.upscaleTargetSizeOverride = upscaleTargetSize(index)
        view.isActive = isActive
        #endif
        return view
    }
    #endif
}

#if os(iOS)
/// The two pages of a spread, loaded together and shown in a single zoomable `UIScrollView`
/// (see `SpreadZoomableImageView`) instead of two independent ones: this allows pinching a
/// detail that straddles the boundary between the pages, and there's no need to decide
/// which of the two "wins" the gesture.
private struct SpreadPairView: View {
    let provider: ComicPageProvider
    let leadingIndex: Int
    let rightToLeft: Bool
    let height: CGFloat
    let width: CGFloat
    let isZoomed: Binding<Bool>
    var imageCache: PageImageCache?
    var isActive: Bool = true
    var tapZoneOptions = PageTapZoneGeometry.Options(
        oneHanded: false, oneHandedReversed: false, rightToLeft: false,
        hotCorners: false, zonesEnabled: false, topInset: 0, bottomInset: 0
    )
    /// See `PageSpreadView.upscaleTargetSize`: the same per-page target the prefetch uses.
    var upscaleTargetSize: (Int) -> CGSize? = { _ in nil }

    @ObservedObject private var theme = AppTheme.shared
    @AppStorage("autoCropEnabled") private var isAutoCropEnabled = false
    @AppStorage("upscalingEnabled") private var storedUpscaling = false
    @AppStorage("autoTintContrastEnabled") private var storedTintContrast = false
    @ObservedObject private var pro = ProStore.shared
    private var imageOptions: EffectiveImageOptions {
        EffectiveImageOptions(isPro: pro.isPro, storedUpscaling: storedUpscaling, storedTintContrast: storedTintContrast)
    }
    private var isUpscalingEnabled: Bool { imageOptions.upscaling }
    private var isAutoTintContrastEnabled: Bool { imageOptions.autoTintContrast }
    @State private var leadingImage: PlatformImage?
    @State private var trailingImage: PlatformImage?
    @State private var leadingFailed = false
    @State private var trailingFailed = false
    @State private var loadGeneration = 0

    private var processingSettings: PageProcessingSettings {
        PageProcessingSettings(
            autoCrop: isAutoCropEnabled,
            autoTintContrast: isAutoTintContrastEnabled,
            upscale: isUpscalingEnabled
        )
    }

    var body: some View {
        Group {
            if let leadingImage, let trailingImage {
                // The visual order (which page is on the left) follows the reading direction:
                // in manga (RTL) the lower index is on the right.
                let ordered = rightToLeft ? [trailingImage, leadingImage] : [leadingImage, trailingImage]
                SpreadZoomableImageView(images: ordered, isZoomed: isZoomed, isActive: isActive, tapZoneOptions: tapZoneOptions)
                    .frame(height: height)
                    .overlay(tintOverlay)
            } else {
                // 2:3 estimate for each until the real proportions are known, kept within
                // the available width (two 2:3 pages need height * 4/3 of width).
                let slotH = min(height, width * 3 / 4)
                HStack(spacing: 0) {
                    pageSlot(index: leadingIndex, failed: leadingFailed) {
                        loadPage(index: leadingIndex) { leadingImage = $0 } onFailure: { leadingFailed = true }
                    }
                    .frame(width: slotH * 2 / 3, height: slotH)
                    pageSlot(index: leadingIndex + 1, failed: trailingFailed) {
                        loadPage(index: leadingIndex + 1) { trailingImage = $0 } onFailure: { trailingFailed = true }
                    }
                    .frame(width: slotH * 2 / 3, height: slotH)
                }
            }
        }
        .onAppear {
            loadPages()
        }
        .onChange(of: processingSettings) { _, _ in reloadPages() }
    }

    private func reloadPages() {
        loadGeneration += 1
        leadingImage = nil
        trailingImage = nil
        leadingFailed = false
        trailingFailed = false
        loadPages()
    }

    private func loadPages() {
        loadPage(index: leadingIndex) { leadingImage = $0 } onFailure: { leadingFailed = true }
        loadPage(index: leadingIndex + 1) { trailingImage = $0 } onFailure: { trailingFailed = true }
    }

    /// Spinner while loading, "Retry" button if the read failed — instead of a spinner
    /// stuck forever with no visible trace of the problem (original behavior, verified
    /// live: a single read failure, even a transient one, was enough to block the page
    /// indefinitely). See Aidoku's `ReaderDoublePageViewController`, which has the same
    /// button for the same reason.
    @ViewBuilder
    private func pageSlot(index: Int, failed: Bool, retry: @escaping () -> Void) -> some View {
        if failed {
            Button("Riprova", action: retry)
                .buttonStyle(.bordered)
        } else {
            ProgressView().accentColor(.white)
        }
    }

    @ViewBuilder
    private var tintOverlay: some View {
        if let tint = theme.pageTint, theme.pageTintOpacity > 0 {
            tint.opacity(theme.pageTintOpacity).blendMode(.multiply)
        }
    }

    private func loadPage(index: Int, onSuccess: @escaping (PlatformImage) -> Void, onFailure: @escaping () -> Void) {
        let generation = loadGeneration
        let autoCrop = isAutoCropEnabled
        let upscale = isUpscalingEnabled
        let autoTintContrast = isAutoTintContrastEnabled
        // Target width estimated 2:3, only for any upscaling — it doesn't affect the
        // layout, which derives from the real proportions anyway once the image is loaded.
        // The reader's shared function first, so the prefetch's cache key matches exactly.
        let targetSize = upscaleTargetSize(index) ?? CGSize(width: height * 2 / 3, height: height)

        if let imageCache {
            let options = PageImageCache.ProcessingOptions(
                autoCrop: autoCrop,
                autoTintContrast: autoTintContrast,
                upscaleTargetSize: upscale ? targetSize : nil
            )
            Task {
                if let loaded = await imageCache.image(at: index, options: options) {
                    await MainActor.run {
                        guard generation == loadGeneration else { return }
                        onSuccess(loaded)
                    }
                } else {
                    await MainActor.run {
                        guard generation == loadGeneration else { return }
                        onFailure()
                    }
                }
            }
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            var loaded: PlatformImage
            do {
                loaded = try provider.image(atPage: index)
            } catch {
                DiagnosticLog.log("Lettura pagina \(index) fallita: \((error as NSError).localizedDescription)")
                DispatchQueue.main.async {
                    guard generation == self.loadGeneration else { return }
                    onFailure()
                }
                return
            }
            if autoCrop {
                loaded = ImageProcessing.autoCropWhiteBorders(loaded)
            }
            if autoTintContrast {
                loaded = ImageProcessing.autoTintAndContrast(loaded)
            }
            if upscale {
                loaded = ImageProcessing.upscaleIfNeeded(loaded, targetSize: targetSize)
            }
            let final = loaded
            DispatchQueue.main.async {
                guard generation == self.loadGeneration else { return }
                onSuccess(final)
            }
        }
    }
}
#endif

private struct PageView: View {
    let provider: ComicPageProvider
    let index: Int
    let isDoublePage: Bool
    let isZoomed: Binding<Bool>
    var imageCache: PageImageCache?
    /// Non-nil only for a page that's really part of a two-page spread, side by side with
    /// another "touching" page (see `PageSpreadView`): in that case the width follows the
    /// image's proportions instead of filling a fixed half of the frame.
    var pairedHeight: CGFloat?
    /// iOS only: true only for the page that's actually shown, not for the nearby ones kept
    /// alive by the pager for swiping — see the comment on `PageSpreadView.isActive`.
    /// On macOS zoom belongs to the whole spread (`MacSpreadZoomView`), which reads its own flag.
    var isActive: Bool = true
    #if os(iOS)
    var tapZoneOptions = PageTapZoneGeometry.Options(
        oneHanded: false, oneHandedReversed: false, rightToLeft: false,
        hotCorners: false, zonesEnabled: false, topInset: 0, bottomInset: 0
    )
    #endif
    #if os(macOS) || os(iOS)
    /// See `PageSpreadView.upscaleTargetSize`. `nil` falls back to the laid-out size.
    var upscaleTargetSizeOverride: CGSize?
    #endif
    var transform: PageTransform = .none
    @ObservedObject private var theme = AppTheme.shared
    @AppStorage("autoCropEnabled") private var isAutoCropEnabled = false
    @AppStorage("upscalingEnabled") private var storedUpscaling = false
    @AppStorage("autoTintContrastEnabled") private var storedTintContrast = false
    @ObservedObject private var pro = ProStore.shared
    private var imageOptions: EffectiveImageOptions {
        EffectiveImageOptions(isPro: pro.isPro, storedUpscaling: storedUpscaling, storedTintContrast: storedTintContrast)
    }
    private var isUpscalingEnabled: Bool { imageOptions.upscaling }
    private var isAutoTintContrastEnabled: Bool { imageOptions.autoTintContrast }
    @AppStorage("singlePageZoomMode") private var singlePageZoomMode = PageZoomMode.fitPage
    @AppStorage("doublePageZoomMode") private var doublePageZoomMode = PageZoomMode.fitPage
    @State private var image: PlatformImage?
    @State private var loadFailed = false
    @State private var imageLoadGeneration = 0

    /// "Automatic"/"Fit page" show the whole page (historical behavior, unchanged).
    /// "Fit width" is the only case that changes the layout: it scales to the available
    /// width and, if the result exceeds the screen's height, makes the page scrollable
    /// vertically.
    private var effectiveZoomMode: PageZoomMode {
        #if os(iOS)
        // A double spread is always fitted on iPhone/iPad (`SpreadPairView`), and Settings
        // offers no double-page choice there: a lone page in double mode (the cover) follows suit.
        let mode = isDoublePage ? .fitPage : singlePageZoomMode
        #else
        let mode = isDoublePage ? doublePageZoomMode : singlePageZoomMode
        #endif
        #if os(tvOS)
        // "Fit width"'s vertical `ScrollView` can never receive remote focus on tvOS, so a page
        // taller than the screen was cut off with no way to scroll it. tvOS gets the remote
        // zoom/pan instead (Play/Pause in `ReaderContentView.tvOSPager`); the setting is not
        // offered in the tvOS reader settings, and a value synced from another device falls
        // back to the whole page here.
        return mode == .fitWidth ? .fitPage : mode
        #else
        return mode
        #endif
    }

    private var processingSettings: PageProcessingSettings {
        PageProcessingSettings(
            autoCrop: isAutoCropEnabled,
            autoTintContrast: isAutoTintContrastEnabled,
            upscale: isUpscalingEnabled,
            transform: transform
        )
    }

    var body: some View {
        pageBody
    }

    @ViewBuilder
    private var pageBody: some View {
        if let pairedHeight, effectiveZoomMode != .fitWidth {
            pairedContent(height: pairedHeight)
        } else {
            GeometryReader { proxy in
                Group {
                    if let image = displayedImage(targetSize: proxy.size) {
                        if effectiveZoomMode == .fitWidth {
                            ScrollView(.vertical, showsIndicators: false) {
                                image.asSwiftUIImage
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: proxy.size.width)
                                    .overlay(tintOverlay)
                            }
                            .frame(width: proxy.size.width, height: proxy.size.height)
                        } else {
                            #if os(iOS)
                            // SwiftUI's `MagnificationGesture`/`DragGesture`, layered on top of the
                            // scrolling pager (`TabView(.page)`, backed by `UIPageViewController`),
                            // lose the two-finger touch arbitration against its internal scroll
                            // view — pinch and pan stay dead (verified live on device). A real
                            // `UIScrollView` with native zoom (as the Photos app does: pinch/pan are
                            // the system behavior of a zoomable scroll view, not gestures bolted on
                            // top) takes part in UIKit's own gesture coordination protocol instead of
                            // having to reinvent it by hand.
                            ZoomableImageView(image: image, isZoomed: isZoomed, isActive: isActive, tapZoneOptions: tapZoneOptions)
                                .frame(width: proxy.size.width, height: proxy.size.height)
                                .overlay(tintOverlay)
                            #elseif os(tvOS)
                            // No pinch/drag zoom on tvOS (no `MagnificationGesture`/`DragGesture`,
                            // no touch anyway): just the page, scaled to fit.
                            image.asSwiftUIImage
                                .resizable()
                                .scaledToFit()
                                .frame(width: proxy.size.width, height: proxy.size.height)
                                .overlay(tintOverlay)
                            #else
                            // Zoom and pan belong to the whole spread: `MacSpreadZoomView`.
                            image.asSwiftUIImage
                                .resizable()
                                .scaledToFit()
                                .frame(width: proxy.size.width, height: proxy.size.height)
                                .overlay(tintOverlay)
                            #endif
                        }
                    } else {
                        pageSlot(targetSize: proxy.size) { loadImage(targetSize: proxy.size) }
                            .frame(width: proxy.size.width, height: proxy.size.height)
                    }
                }
                .onAppear { loadImage(targetSize: proxy.size) }
                .onChange(of: processingSettings) { _, _ in reloadImage(targetSize: proxy.size) }
            }
            .clipped()
        }
    }

    /// Path for a page that touches the other half of the spread: fixed height, width
    /// derived from the image's proportions (no `GeometryReader` imposing a fixed half,
    /// which is the cause of the black gap between pages). Doesn't cover "Fit width", which
    /// stays on the per-page vertical scroll: the two notions don't combine well (one
    /// derives height from width, the other the opposite).
    @ViewBuilder
    private func pairedContent(height: CGFloat) -> some View {
        // 2:3 estimate until the real proportions are known: avoids the placeholder jumping
        // in size when the image arrives.
        let estimatedWidth = height * 2 / 3
        Group {
            if let image = displayedImage(targetSize: CGSize(width: estimatedWidth, height: height)) {
                #if os(iOS)
                // `sizeThatFits` on ZoomableImageView computes the width from the proposed
                // height, the way `Image().scaledToFit()` would — see the comment there.
                //
                // NOTE: on iOS this branch is never actually reached today — `PageSpreadView`
                // always passes `pairedHeight: nil` and hands the spread off to
                // `SpreadPairView`. It stays here only because `PageView` is shared between
                // the two platforms. The old problem of the spinner stuck on one of the two
                // pages was specifically about this path, and therefore remains open only on
                // macOS, where `pairedContent` is still in use (see the `#else` branch).
                ZoomableImageView(image: image, isZoomed: isZoomed, isActive: isActive, widthFollowsHeight: true)
                    .frame(height: height)
                    .overlay(tintOverlay)
                #elseif os(tvOS)
                image.asSwiftUIImage
                    .resizable()
                    .scaledToFit()
                    .frame(height: height)
                    .overlay(tintOverlay)
                #else
                // Zoom and pan belong to the whole spread: `MacSpreadZoomView`.
                image.asSwiftUIImage
                    .resizable()
                    .scaledToFit()
                    .frame(height: height)
                    .overlay(tintOverlay)
                #endif
            } else {
                pageSlot(targetSize: CGSize(width: estimatedWidth, height: height)) {
                    loadImage(targetSize: CGSize(width: estimatedWidth, height: height))
                }
                .frame(width: estimatedWidth, height: height)
            }
        }
        .onAppear { loadImage(targetSize: CGSize(width: estimatedWidth, height: height)) }
        .onChange(of: processingSettings) {
            _, _ in reloadImage(targetSize: CGSize(width: estimatedWidth, height: height))
        }
    }

    private func reloadImage(targetSize: CGSize) {
        imageLoadGeneration += 1
        image = nil
        loadFailed = false
        loadImage(targetSize: targetSize)
    }

    /// Spinner while loading, "Retry" button if the read failed — instead of a spinner
    /// stuck forever with no trace of the problem (original behavior, verified live). Same
    /// idea as `SpreadPairView.pageSlot`, here for the single-page path.
    @ViewBuilder
    private func pageSlot(targetSize: CGSize, retry: @escaping () -> Void) -> some View {
        if loadFailed {
            Button("Riprova") {
                loadFailed = false
                if let imageCache {
                    Task {
                        await imageCache.invalidate(index)
                        retry()
                    }
                } else {
                    retry()
                }
            }
            .buttonStyle(.bordered)
        } else {
            ProgressView().accentColor(.white)
        }
    }

    @ViewBuilder
    private var tintOverlay: some View {
        if let tint = theme.pageTint, theme.pageTintOpacity > 0 {
            tint.opacity(theme.pageTintOpacity).blendMode(.multiply)
        }
    }

    /// The image to draw: the loaded one or, on macOS, one the prefetch already finished,
    /// read synchronously so a prefetched page appears on the view's very first frame
    /// (before `onAppear`/`loadImage` even run) instead of flashing a spinner.
    private func displayedImage(targetSize: CGSize) -> PlatformImage? {
        if let image { return image }
        #if os(macOS)
        return imageCache?.readyImages.image(at: index, options: processingOptions(targetSize: targetSize))
        #else
        return nil
        #endif
    }

    private func processingOptions(targetSize: CGSize) -> PageImageCache.ProcessingOptions {
        #if os(macOS) || os(iOS)
        let upscaleTarget = upscaleTargetSizeOverride ?? targetSize
        #else
        let upscaleTarget = targetSize
        #endif
        return PageImageCache.ProcessingOptions(
            autoCrop: isAutoCropEnabled,
            autoTintContrast: isAutoTintContrastEnabled,
            upscaleTargetSize: isUpscalingEnabled ? upscaleTarget : nil,
            transform: transform
        )
    }

    private func loadImage(targetSize: CGSize) {
        guard image == nil else { return }
        let generation = imageLoadGeneration
        let autoCrop = isAutoCropEnabled
        let upscale = isUpscalingEnabled
        let autoTintContrast = isAutoTintContrastEnabled
        let transform = transform

        if let imageCache {
            // macOS path: the cache is almost always already warm thanks to the prefetch
            // started by `ReaderContentView` when `currentPage` changes — this call returns
            // almost immediately instead of re-decoding from disk.
            let options = processingOptions(targetSize: targetSize)
            #if os(macOS)
            if let ready = imageCache.readyImages.image(at: index, options: options) {
                image = ready
                return
            }
            #endif
            Task {
                let loaded = await imageCache.image(at: index, options: options)
                await MainActor.run {
                    guard generation == imageLoadGeneration else { return }
                    if let loaded {
                        self.image = loaded
                    } else {
                        self.loadFailed = true
                    }
                }
            }
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            var loaded: PlatformImage
            do {
                loaded = try provider.image(atPage: index)
            } catch {
                // Not a plain `try?`: a failure here used to leave the page stuck on the
                // spinner forever, with no trace — verified live with double-page mode (two
                // concurrent reads on the same CBZ/CBR archive, not thread-safe, produced
                // corrupted data; fixed upstream in CBZ/CBRPageProvider, but a log is still
                // useful for any other read failure). With a "Retry" button instead of
                // staying stuck forever — see `pageSlot`.
                DiagnosticLog.log("Lettura pagina \(index) fallita: \((error as NSError).localizedDescription)")
                DispatchQueue.main.async {
                    guard generation == self.imageLoadGeneration else { return }
                    self.loadFailed = true
                }
                return
            }
            if autoCrop {
                loaded = ImageProcessing.autoCropWhiteBorders(loaded)
            }
            loaded = transform.applied(to: loaded)
            if autoTintContrast {
                loaded = ImageProcessing.autoTintAndContrast(loaded)
            }
            if upscale {
                loaded = ImageProcessing.upscaleIfNeeded(loaded, targetSize: targetSize)
            }
            DispatchQueue.main.async {
                guard generation == self.imageLoadGeneration else { return }
                self.image = loaded
            }
        }
    }
}
