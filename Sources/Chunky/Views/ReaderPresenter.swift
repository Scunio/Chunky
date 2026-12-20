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
    /// True only when the comic was opened by tapping its own cover in the grid: that is the
    /// only case where the cover is on screen to zoom out of. Reopening the last comic at
    /// launch, or opening from a card, has no such cover (or not yet in place): the zoom would
    /// start from the middle of the screen and slide to the cover.
    var zoomsFromCover = false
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

private struct ReaderZoomNamespaceKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

extension EnvironmentValues {
    /// Shared by the covers (source) and the reader (destination) so the cover grows into the
    /// reader and shrinks back into its place on close.
    var readerZoomNamespace: Namespace.ID? {
        get { self[ReaderZoomNamespaceKey.self] }
        set { self[ReaderZoomNamespaceKey.self] = newValue }
    }
}

extension View {
    /// Marks a cover as where the reader opens from. iOS 18 and later; earlier it's a plain cover.
    @ViewBuilder
    func readerZoomSource<ID: Hashable>(id: ID, in namespace: Namespace.ID?) -> some View {
        if #available(iOS 18.0, *), let namespace {
            matchedTransitionSource(id: id, in: namespace)
        } else {
            self
        }
    }

    /// The reader grows out of the cover marked with the same id (iOS 18 and later).
    @ViewBuilder
    func readerZoomDestination<ID: Hashable>(id: ID, in namespace: Namespace.ID?) -> some View {
        if #available(iOS 18.0, *), let namespace {
            navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            self
        }
    }
}

/// Presents the reader of a `ReaderPresenter` full screen.
struct ReaderPresentation: ViewModifier {
    @Bindable var presenter: ReaderPresenter
    @Namespace private var readerZoom

    func body(content: Content) -> some View {
        content
            .environment(\.rootReaderPresenter, presenter)
            .environment(\.readerZoomNamespace, readerZoom)
            .fullScreenCover(item: $presenter.comic) { comic in
                ReaderView(comic: comic, libraryComics: presenter.libraryComics)
                    .readerZoomDestination(id: comic.objectID, in: presenter.zoomsFromCover ? readerZoom : nil)
            }
    }
}
#endif
