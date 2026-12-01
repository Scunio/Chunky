import SwiftUI

#if os(iOS)
/// "Lettura per vignette": one panel at a time, enlarged to fill the screen, with a smooth
/// move from panel to panel and the rest of the page dimmed around it — the comic read the way
/// it's laid out, comfortable on a phone held upright.
///
/// - Tap on the right/left edge (left/right for a manga): next/previous panel; past the last
///   panel the next page starts from its first one, going back starts from the last one.
/// - Tap in the middle: shows or hides the controls.
/// - A page where no panels are found (a splash page, borderless art) is shown whole.
struct ReaderPanelView: View {
    let provider: ComicPageProvider
    let pageCache: PageImageCache?
    let options: (Int) -> PageImageCache.ProcessingOptions
    let rightToLeft: Bool
    @Binding var currentPage: Int
    let onToggleControls: () -> Void
    let onReachedEnd: () -> Void

    @State private var image: UIImage?
    @State private var panels: [CGRect] = []
    @State private var panelIndex = 0
    /// Going back from a page's first panel opens the previous page on its last one.
    @State private var startFromLastPanel = false

    private static let wholePage = CGRect(x: 0, y: 0, width: 1, height: 1)

    private var currentRect: CGRect {
        panels.indices.contains(panelIndex) ? panels[panelIndex] : Self.wholePage
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if let image {
                    panelLayer(image: image, in: proxy.size)
                } else {
                    ProgressView().tint(.white)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .contentShape(Rectangle())
            .onTapGesture { location in
                handleTap(at: location.x, width: proxy.size.width)
            }
        }
        .clipped()
        .task(id: currentPage) { await loadPage(currentPage) }
        .accessibilityElement()
        .accessibilityLabel(Text("Pagina \(currentPage + 1) di \(provider.pageCount)"))
        .accessibilityValue(Text(panels.isEmpty ? "" : "Vignetta \(panelIndex + 1) di \(panels.count)"))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: step(1)
            case .decrement: step(-1)
            @unknown default: break
            }
        }
        .accessibilityIdentifier("reader.panels")
    }

    /// The whole page, scaled so the current panel fills the screen and moved so it's centered;
    /// everything outside the panel dimmed.
    private func panelLayer(image: UIImage, in size: CGSize) -> some View {
        let margin: CGFloat = 8
        let rect = currentRect
        let panelWidth = max(rect.width * image.size.width, 1)
        let panelHeight = max(rect.height * image.size.height, 1)
        let scale = min((size.width - margin * 2) / panelWidth, (size.height - margin * 2) / panelHeight)
        let imageWidth = image.size.width * scale
        let imageHeight = image.size.height * scale
        let centerX = size.width / 2 + (0.5 - rect.midX) * imageWidth
        let centerY = size.height / 2 + (0.5 - rect.midY) * imageHeight
        let window = CGSize(width: panelWidth * scale, height: panelHeight * scale)
        return ZStack {
            Image(uiImage: image)
                .resizable()
                .frame(width: imageWidth, height: imageHeight)
                .position(x: centerX, y: centerY)
            // Dim around the panel: a full-screen shade with the panel cut out of it.
            Rectangle()
                .fill(Color.black.opacity(panels.isEmpty ? 0 : 0.88))
                .mask {
                    ZStack {
                        Rectangle()
                        Rectangle()
                            .frame(width: window.width, height: window.height)
                            .position(x: size.width / 2, y: size.height / 2)
                            .blendMode(.destinationOut)
                    }
                    .compositingGroup()
                }
                .allowsHitTesting(false)
        }
        .animation(.easeInOut(duration: 0.35), value: panelIndex)
        .animation(.easeInOut(duration: 0.35), value: panels)
    }

    private func handleTap(at x: CGFloat, width: CGFloat) {
        let third = width / 3
        if x < third {
            step(rightToLeft ? 1 : -1)
        } else if x > width - third {
            step(rightToLeft ? -1 : 1)
        } else {
            onToggleControls()
        }
    }

    private func step(_ delta: Int) {
        let target = panelIndex + delta
        if panels.indices.contains(target) {
            panelIndex = target
        } else if delta > 0 {
            if currentPage + 1 < provider.pageCount {
                startFromLastPanel = false
                currentPage += 1
            } else {
                onReachedEnd()
            }
        } else if currentPage > 0 {
            startFromLastPanel = true
            currentPage -= 1
        }
    }

    private func loadPage(_ page: Int) async {
        let loaded: UIImage?
        if let pageCache {
            loaded = await pageCache.image(at: page, options: options(page))
        } else {
            loaded = try? provider.image(atPage: page)
        }
        guard !Task.isCancelled, let loaded else { return }
        let reversed = rightToLeft
        let found: [CGRect] = await Task.detached(priority: .userInitiated) {
            guard let cgImage = loaded.cgImageRepresentation else { return [] }
            return PanelDetector.panels(in: cgImage, rightToLeft: reversed)
        }.value
        guard !Task.isCancelled, page == currentPage else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            image = loaded
            panels = found
            panelIndex = startFromLastPanel ? max(found.count - 1, 0) : 0
        }
        startFromLastPanel = false
    }
}
#endif
