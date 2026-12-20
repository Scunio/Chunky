import SwiftUI
import CoreData
import UniformTypeIdentifiers

/// What the library shows: the grid or the reading list, the comics after filtering and
/// search, and the empty, importing and error states.
extension LibraryView {
    // MARK: - Content

    /// "In lettura" (sidebar, or "Vedi tutti" on the iPhone card), unless searching.
    var isReadingList: Bool {
        #if os(tvOS)
        false
        #else
        effectiveSelection == .reading && searchText.isEmpty
        #endif
    }

    func content(filtered: [ComicEntity]) -> some View {
        Group {
            if isSearchPromptShown {
                ContentUnavailableView(
                    "Cerca nella libreria",
                    systemImage: "magnifyingglass",
                    description: Text("Scrivi un titolo o il nome di una serie.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !safeComicResults.hasLoaded && safeComicResults.error == nil {
                // First fetch still running: not "empty" yet, so no flash of the empty state.
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if comics.isEmpty && !viewModel.isImporting {
                emptyState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filtered.isEmpty && !isReadingList {
                noResultsState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if isReadingList {
                // A reading list, not a grid: next issues, by last read, left halfway.
                #if !os(tvOS)
                ReadingListView(comics: Array(comics), open: openComic)
                #endif
            } else {
                #if os(macOS)
                if usesTableLayout {
                    LibraryTableView(
                        comics: filtered,
                        pendingRelativePaths: downloadTracker.pendingRelativePaths,
                        onSelect: openComic,
                        onDelete: { comicToDelete = $0 },
                        onShowInfo: { infoComic = $0 },
                        onToggleProtection: { requestProtectionToggle(for: $0) },
                        onDeleteMany: { comics in
                            selectedIDs = Set(comics.map(\.objectID))
                            isConfirmingBulkDelete = true
                        },
                        onSelectionChange: { comics in
                            selectedIDs = Set(comics.map(\.objectID))
                        }
                    )
                } else {
                    libraryGrid(filtered: filtered)
                        .focusable()
                        .focusEffectDisabled()
                        .focused($isGridFocused)
                        .onKeyPress(.return) { macOpenSelection(in: filtered) ? .handled : .ignored }
                        // Delete / ⌘⌫ / ⌦, ⌘A and Esc through a window-scoped key monitor:
                        // verified live, neither `onKeyPress(.delete)` nor `onDeleteCommand` /
                        // `onCommand(selectAll:)` ever fired on the focused grid (Edit ▸ Delete
                        // and Select All stayed disabled) — same finding as `ReaderKeyMonitor`.
                        // Text fields (the toolbar search) keep their keys: the monitor
                        // steps aside whenever a field editor is first responder.
                        .background(LibraryGridKeyMonitor { key in
                            switch key {
                            case .delete:
                                guard !selectedIDs.isEmpty else { return false }
                                macDeleteSelection(in: filtered)
                            case .selectAll:
                                selectedIDs = Set(filtered.map(\.objectID))
                            case .escape:
                                guard !selectedIDs.isEmpty else { return false }
                                selectedIDs.removeAll()
                            }
                            return true
                        })
                }
                #else
                libraryGrid(filtered: filtered)
                    #if os(iOS)
                    .modifier(LibraryCoverPinch(size: coverSizeBinding))
                    #endif
                #endif
            }
        }
        // Empty state, no results and the grid cross-fade instead of swapping in one frame.
        // At launch the content is laid out while still invisible and only then faded in, in
        // a transaction of its own that changes nothing but this opacity: animating the layout
        // itself made the covers slide sideways and settle.
        .opacity(isContentVisible ? 1 : 0)
        .onAppear { isContentVisible = safeComicResults.hasLoaded }
        .onChange(of: safeComicResults.hasLoaded) { _, loaded in
            guard loaded else { return }
            DispatchQueue.main.async {
                withAnimation(.easeInOut(duration: SafeComicResults.isReduceMotionOn ? 0.15 : 0.45)) {
                    isContentVisible = true
                }
            }
        }
        .animation(Self.layoutAnimation, value: filtered.isEmpty)
        .environment(\.libraryShowsTitles, coverSize.showsTitles)
    }

    /// tvOS "Cerca" tab with nothing typed yet: a prompt, not the whole library again.
    var isSearchPromptShown: Bool {
        #if os(tvOS)
        isSearchTab && searchText.trimmingCharacters(in: .whitespaces).isEmpty
        #else
        false
        #endif
    }

    var filteredComics: [ComicEntity] {
        var result = LibrarySources.filter(Array(comics), selection: effectiveSelection, includeRemoteInAll: includeRemoteInAll)
        if isDownloadedOnly {
            result = result.filter { !$0.isRemotePlaceholder }
        }
        if let statusFilter {
            result = result.filter { readStatus(for: $0) == statusFilter }
        }
        guard !searchText.isEmpty else { return result }
        return result.filter { comic in
            (comic.title ?? "").localizedCaseInsensitiveContains(searchText)
                || (comic.seriesName ?? "").localizedCaseInsensitiveContains(searchText)
        }
    }

    // MARK: - Misc

    var isErrorPresented: Binding<Bool> {
        Binding(
            get: { viewModel.importError != nil },
            set: { if !$0 { viewModel.importError = nil } }
        )
    }

    /// The text is decided by the view model (`importStatus`): the same scan pass that
    /// runs automatically on every foreground used to show "Importing…" even when it wasn't
    /// importing anything, without saying what it was actually doing.
    ///
    /// Explicit, non-inherited colors: the box is fixed dark, but `.foregroundColor(theme.text)`
    /// and `.accentColor(theme.accent)` further down also apply to this overlay — with a
    /// theme with dark text, the spinner and label ended up black on black and all that was left
    /// was an empty rectangle with nothing written inside it.
    var importingOverlay: some View {
        Group {
            if viewModel.isImporting {
                HStack(spacing: 12) {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(.white)
                    Text(viewModel.importStatus ?? "Importazione…")
                        .font(.callout)
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .background(Color(white: 0.15).opacity(0.92))
                .cornerRadius(12)
                .shadow(radius: 8)
                .accessibilityElement(children: .combine)
            } else {
                EmptyView()
            }
        }
    }

    var emptyState: some View {
        ContentUnavailableView {
            Label {
                Text("La tua libreria è vuota")
            } icon: {
                // A little hop when the screen appears: it's the first thing a new user sees.
                Image(systemName: "books.vertical")
                    .symbolEffect(.bounce, options: .nonRepeating, value: emptyStateBounce)
            }
            .onAppear { emptyStateBounce += 1 }
        } description: {
            #if os(tvOS)
            Text("Se hai già una libreria su iPhone o Mac con lo stesso Apple ID, comparirà qui automaticamente. Altrimenti apri \"Account\" per caricare fumetti da un browser sulla stessa rete.")
            #else
            Text("Importa fumetti in formato CBZ, CBR, CB7, CBT o PDF per iniziare a leggere.")
            #endif
        } actions: {
            // No system file picker on tvOS: import there only happens via `accountsLink`
            // (LocalUploadServer / iCloud), already in the tvOS toolbar.
            #if os(tvOS)
            // Apple TV has no file picker, so a library that is still empty is a dead end for
            // anyone without a NAS or an iPhone library to hand: offer sample comics to try.
            Button(action: importDemoComics) {
                Label("Prova con fumetti di esempio", systemImage: "book.fill")
            }
            #else
            Button(action: { isShowingFileImporter = true }) {
                Label("Importa fumetti", systemImage: "plus.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            #endif
        }
    }

    @ViewBuilder
    var noResultsState: some View {
        // A search-phrased message is wrong when there was no search at all — e.g. the
        // "Preferiti" tab/filter with a non-empty library that just has nothing favorited yet.
        if searchText.isEmpty && effectiveSelection == .favorites {
            #if os(tvOS)
            ContentUnavailableView(
                "Nessun preferito",
                systemImage: "star",
                description: Text("Per aggiungerne uno, apri un fumetto dalla Libreria e scegli \"Preferito\", oppure tieni premuto Seleziona su una copertina.")
            )
            #else
            ContentUnavailableView("Nessun preferito", systemImage: "star")
            #endif
        } else {
            ContentUnavailableView(
                "Nessun risultato per \"\(searchText)\"",
                systemImage: "magnifyingglass"
            )
        }
    }

    #if os(tvOS)
    private func importDemoComics() {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let demo = DemoComics.makeFiles() else { return }
            DispatchQueue.main.async {
                viewModel.importFiles(demo.files, into: context, cleaningTemporaryDirectories: [demo.directory])
            }
        }
    }
    #endif
}
