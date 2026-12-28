import SwiftUI
#if canImport(Translation) && !os(tvOS)
import Translation
#endif

/// "Traduci pagina": the page's text (OCR, or the PDF's own text layer) grouped into balloons
/// and handed to the system translation panel. Everything happens on the device: Apple's
/// translation models, the same as in Safari and Photos. Not on tvOS (no Translation framework).
extension ReaderContentView {
    /// The system panel exists from iOS 17.4 / macOS 14.4.
    var isPageTranslationAvailable: Bool {
        #if os(tvOS)
        false
        #else
        if #available(iOS 17.4, macOS 14.4, *) { return true }
        return false
        #endif
    }

    func translateCurrentPage() {
        guard let provider = provider, !isPreparingTranslation else { return }
        let page = currentPage
        let rightToLeft = comic.readingDirection == .rightToLeft
        // Already read by "Cerca nel testo"? Then no second OCR pass.
        let known = textIndex?.lines[page]
        isPreparingTranslation = true
        Task.detached(priority: .userInitiated) {
            var paragraphs = await Self.eastAsianParagraphs(provider: provider, page: page)
            if paragraphs == nil {
                let lines = known ?? Self.recognizedLines(provider: provider, page: page)
                paragraphs = PageTextParagraphs.paragraphs(from: lines, rightToLeft: rightToLeft)
            }
            let text = (paragraphs ?? []).joined(separator: "\n\n")
            await MainActor.run {
                isPreparingTranslation = false
                if text.isEmpty {
                    isNoTextToTranslatePresented = true
                } else {
                    translationText = text
                    isTranslationPresented = true
                }
            }
        }
    }

    /// `nil` for a PDF with its own text layer, before iOS and macOS 26, and for other scripts.
    nonisolated private static func eastAsianParagraphs(provider: ComicPageProvider, page: Int) async -> [String]? {
        #if os(tvOS)
        return nil
        #else
        guard #available(iOS 26.0, macOS 26.0, *),
              (try? provider.textLines(atPage: page))?.isEmpty ?? true,
              let image = try? provider.image(atPage: page), let cgImage = image.cgImageRepresentation else { return nil }
        return await EastAsianPageText.recognize(in: cgImage)
        #endif
    }

    nonisolated private static func recognizedLines(provider: ComicPageProvider, page: Int) -> [RecognizedTextLine] {
        if let embedded = try? provider.textLines(atPage: page) { return embedded }
        guard let image = try? provider.image(atPage: page), let cgImage = image.cgImageRepresentation else { return [] }
        return (try? PageTextRecognizer.recognizeLines(in: cgImage)) ?? []
    }

    var translateButtonLabel: some View {
        Label("Traduci pagina", systemImage: "translate")
    }
}

/// Attaches the system translation panel (and the "no text" alert) to the reader.
struct PageTranslationPresenter: ViewModifier {
    @Binding var isPresented: Bool
    let text: String
    @Binding var isNoTextPresented: Bool

    func body(content: Content) -> some View {
        presenting(content)
            .alert("Nessun testo su questa pagina", isPresented: $isNoTextPresented) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Chunky non ha trovato testo da tradurre in questa pagina.")
            }
    }

    @ViewBuilder
    private func presenting(_ content: Content) -> some View {
        #if os(tvOS)
        content
        #else
        if #available(iOS 17.4, macOS 14.4, *) {
            content.translationPresentation(isPresented: $isPresented, text: text)
        } else {
            content
        }
        #endif
    }
}
