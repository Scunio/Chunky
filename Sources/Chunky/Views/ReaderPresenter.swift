import SwiftUI

#if os(iOS)
/// Which comic the reader shows, held above the library so the reader survives a layout
/// change: unfolding an iPhone Duo (or resizing an iPad window) swaps the iPhone layout for
/// the sidebar one, and a reader presented by the library itself closed with it.
///
/// `ContentView` owns one per window and presents the reader; the root library sets it. A
/// library inside a sheet (pushed from "Server e account") has none and presents on its own.
@Observable
@MainActor
final class ReaderPresenter {
    var comic: ComicEntity?
    /// What "Continuare con:" walks through: the library as shown when the comic was opened.
    var libraryComics: [ComicEntity] = []
}

private struct RootReaderPresenterKey: EnvironmentKey {
    static let defaultValue: ReaderPresenter? = nil
}

extension EnvironmentValues {
    var rootReaderPresenter: ReaderPresenter? {
        get { self[RootReaderPresenterKey.self] }
        set { self[RootReaderPresenterKey.self] = newValue }
    }
}

/// Presents the reader of a `ReaderPresenter` full screen.
struct ReaderPresentation: ViewModifier {
    @Bindable var presenter: ReaderPresenter

    func body(content: Content) -> some View {
        content
            .environment(\.rootReaderPresenter, presenter)
            .fullScreenCover(item: $presenter.comic) { comic in
                ReaderView(comic: comic, libraryComics: presenter.libraryComics)
            }
    }
}
#endif
