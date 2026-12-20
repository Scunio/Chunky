import SwiftUI
import CoreData
import UniformTypeIdentifiers

/// What happens when you act on a comic: grouping, protecting, tapping, opening, deleting.
extension LibraryView {
    /// Same effect as `applyGroup`, for a single comic instead of the current bulk selection —
    /// used by `ComicCell`'s own context menu, the only per-comic entry point to grouping.
    func assignGroup(_ name: String?, to comic: ComicEntity) {
        comic.seriesName = name ?? LibraryViewModel.deriveSeriesName(fromFallbackTitle: comic.title ?? "")
        try? context.save()
    }

    func requestProtectionToggle(for comic: ComicEntity) {
        protectionRequest = ProtectionRequest(kind: protection.isProtected(comic) ? .unprotect : .protect, comics: [comic])
    }

    /// Bulk action: only protects. Removing protections asks for the passcode, one comic at a time.
    func protectSelected() {
        let selected = filteredComics.filter { selectedIDs.contains($0.objectID) }
        guard !selected.isEmpty else { return }
        protectionRequest = ProtectionRequest(kind: .protect, comics: selected)
        #if os(iOS)
        selectedIDs.removeAll()
        isEditing = false
        #endif
    }

    func handleTap(on comic: ComicEntity) {
        #if os(macOS)
        // Mac: a click selects (see `macSelect`); opening is a double click or Return.
        macSelect(comic)
        #else
        if isEditing {
            if selectedIDs.contains(comic.objectID) {
                selectedIDs.remove(comic.objectID)
            } else {
                selectedIDs.insert(comic.objectID)
            }
        } else {
            openComic(comic, zoomFromCover: true)
        }
        #endif
    }

    /// The single place from which a comic is "opened": on iOS it sets the state that presents the
    /// `fullScreenCover`, on tvOS it pushes the detail screen (whose button opens the reader
    /// overlay), on Mac it opens an independent window (see `ComicID`,
    /// `ReaderWindowContainer`).
    /// `zoomFromCover`: the tap was on this comic's own cover in the grid (iOS: the reader grows
    /// out of it).
    func openComic(_ comic: ComicEntity, zoomFromCover: Bool = false) {
        #if os(macOS)
        guard let id = ComicID(comic) else {
            // In practice this shouldn't happen (insertion saves the entity synchronously
            // before it appears in the grid, so its objectID is already permanent), but
            // if it does happen the tap shouldn't go without any feedback: the same
            // error channel already used for failed imports is reused.
            viewModel.importError = AppLocalization.localizedString("Impossibile aprire questo fumetto.", comment: "Comic open error")
            return
        }
        openWindow(value: id)
        #elseif os(tvOS)
        detailComic = comic
        #else
        reader.libraryComics = readingOrder
        reader.zoomsFromCover = zoomFromCover
        selectedComic = comic
        #endif
    }

    #if os(iOS)
    /// What the reader's "next comic" follows: the order on screen. With "By Series" the flat
    /// title order would jump between series whose issues are just "Chapter 1", "Chapter 2".
    private var readingOrder: [ComicEntity] {
        LibraryGrouping.readingOrder(of: filteredComics, groupedBySeries: displayMode == .grouped)
    }

    /// Reopens the comic that was open when iOS ended the app in the background (see
    /// `OpenReaderMemory`). Not over the lock screen, and not in UI tests that don't ask for it:
    /// a comic left open by another test would cover the library.
    func restoreOpenReaderIfNeeded() {
        guard !Self.didRestoreOpenReader, !ParentalLock.shared.isLocked, selectedComic == nil, !comics.isEmpty else { return }
        let arguments = CommandLine.arguments
        guard !arguments.contains("--uitesting") || arguments.contains("--uitesting-restore-reader") else { return }
        Self.didRestoreOpenReader = true
        guard let comic = OpenReaderMemory.rememberedComic(in: comics, context: context) else {
            OpenReaderMemory.forget()
            return
        }
        reader.libraryComics = readingOrder
        reader.zoomsFromCover = false
        selectedComic = comic
    }
    #endif

    /// Closes everything this view presents above the lock screen (see the `onChange` on
    /// `lock.isLocked`). Without animation: the lock usually fires while the scene is going to
    /// the background, where an animated dismissal may never get to run.
    func dismissPresentationsForLock() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            #if os(iOS)
            if selectedComic != nil {
                isDismissingReaderForLock = true
                selectedComic = nil
            }
            #endif
            isToolsPresented = false
            isAccountsPresented = false
            isShowingFileImporter = false
            isNewComicsPresented = false
            #if !os(tvOS)
            librarySheet = nil
            #endif
            isNewGroupPromptPresented = false
            isConfirmingBulkDelete = false
            comicToDelete = nil
            isDeleteAnchoredToCell = false
            protectionRequest = nil
        }
    }

    func confirmDeleteComic() {
        if let comicToDelete {
            selectedIDs.remove(comicToDelete.objectID)
            viewModel.delete(comicToDelete, from: context)
            deleteFeedbackTick += 1
        }
        cancelDeleteComic()
    }

    func cancelDeleteComic() {
        comicToDelete = nil
        isDeleteAnchoredToCell = false
    }

    func deleteSelected() {
        isConfirmingBulkDelete = true
    }

    func performDeleteSelected() {
        // One animation for the whole batch: the covers leave together and the grid closes
        // up once, not once per comic.
        withAnimation(SafeComicResults.changeAnimation) {
            for comic in filteredComics where selectedIDs.contains(comic.objectID) {
                viewModel.delete(comic, from: context)
            }
            selectedIDs.removeAll()
            isEditing = false
        }
        deleteFeedbackTick += 1
    }
}
