import SwiftUI
import CoreData
import UniformTypeIdentifiers

/// The library's `body`: the derived values computed once per evaluation, the content and
/// every sheet, dialog and modifier that hangs off it.
extension LibraryView {
    var body: some View {
        // Derivati calcolati una sola volta per valutazione di `body` e passati giù come
        // valori: prima ogni sotto-vista (`content`, `libraryGrid`, ogni cella via
        // `existingGroupNames`) li ricalcolava da sé a ogni accesso.
        let filtered = filteredComics
        return titledContent(filtered: filtered)
            #if os(iOS)
            .modifier(LibraryIOSAnimationSupport(
                zoomNamespace: rootReaderZoom ?? localReaderZoom,
                deleteFeedbackTick: deleteFeedbackTick
            ))
            #endif
            .onAppear {
                safeComicResults.start(in: context)
                accountResults.start(in: context)
            }
            .onDisappear {
                safeComicResults.stop()
                accountResults.stop()
            }
            #if os(tvOS)
            .navigationTitle("")
            .toolbar(.hidden, for: .navigationBar)
            #else
            .navigationTitle(libraryTitle)
            #endif
            #if !os(tvOS)
            .toolbar {
                #if os(iOS)
                // Settings on the left, one tap away as before; "Annulla" there while selecting.
                ToolbarItem(placement: .navigationBarLeading) {
                    leadingToolbarContent
                }
                // Each button must appear as a separate statement inside the ViewBuilder,
                // not grouped into a single "some View": only this way does iOS recognize them as
                // distinct native items and can put them in the "•••" overflow menu when there's
                // no room. An opaque view ends up in the overflow but doesn't respond to taps.
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    if isEditing {
                        statusMenu
                            .disabled(selectedIDs.isEmpty)
                        groupMenu
                            .disabled(selectedIDs.isEmpty)
                        Button(action: protectSelected) {
                            Label("Proteggi", systemImage: "lock")
                        }
                        .disabled(selectedIDs.isEmpty)
                        Button(action: deleteSelected) {
                            Image(systemName: "trash")
                        }
                        .disabled(selectedIDs.isEmpty)
                        // Attached to the button it confirms, so the popover points at it.
                        .confirmationDialog("Eliminare i fumetti selezionati?", isPresented: $isConfirmingBulkDelete, titleVisibility: .visible) {
                            Button("Elimina", role: .destructive, action: performDeleteSelected)
                            Button("Annulla", role: .cancel) { }
                        }
                    } else {
                        // Three menus instead of seven loose buttons: "+" (every way of adding
                        // comics), the filters, and "⋯" (select, view, servers, downloads).
                        LibraryDownloadsIndicator { librarySheet = .downloads }
                        addMenu
                        filterMenu
                        LibraryMoreMenu(
                            onSelect: { isEditing = true },
                            displayMode: $displayMode,
                            coverSize: coverSizeBinding,
                            groupStyle: displayMode == .grouped ? groupStyleBinding : nil,
                            onServers: { isAccountsPresented = true },
                            onDownloads: { librarySheet = .downloads }
                        )
                    }
                }
                #else
                macOSToolbarContent
                #endif
            }
            #endif
            // No system file picker on tvOS: `isShowingFileImporter` never becomes true there
            // (the toolbar's "+" menu and the empty state's import button are both
            // iOS/macOS-only — see below), so this never needs to present.
            #if !os(tvOS)
            .fileImporter(
                isPresented: $isShowingFileImporter,
                allowedContentTypes: importsFolder ? [.folder] : UTType.comicFiles,
                allowsMultipleSelection: !importsFolder
            ) { result in
                let folder = importsFolder
                importsFolder = false
                switch result {
                case .success(let urls) where folder:
                    if let url = urls.first {
                        LibraryFolderImport.importFolder(url, viewModel: viewModel, context: context) { message in
                            viewModel.importError = message
                        }
                    }
                case .success(let urls):
                    viewModel.importFiles(urls, into: context)
                case .failure(let error):
                    if folder { viewModel.importError = AppLocalization.userFacingError(error) }
                }
            }
            #endif
            // Not on tvOS: two instances of this view live side by side there (Libreria and
            // Preferiti tabs), both bound to the same `importError` — the alert is presented
            // once, from `TVRootTabView`, instead.
            #if !os(tvOS)
            .alert("Errore", isPresented: isErrorPresented) {
            } message: {
                Text(viewModel.importError ?? "")
            }
            #endif
            // Deletions that don't start from a cover (Mac list and Delete key, tvOS): on the Mac
            // this is a sheet on the window, so where it's attached doesn't matter.
            .confirmationDialog(
                "Eliminare questo fumetto?",
                isPresented: Binding(
                    get: { comicToDelete != nil && !isDeleteAnchoredToCell },
                    set: { if !$0 { cancelDeleteComic() } }
                ),
                titleVisibility: .visible
            ) {
                Button("Elimina", role: .destructive, action: confirmDeleteComic)
                Button("Annulla", role: .cancel, action: cancelDeleteComic)
            }
            #if !os(iOS)
            // On iOS it hangs off the toolbar's trash button instead (see there).
            .confirmationDialog("Eliminare i fumetti selezionati?", isPresented: $isConfirmingBulkDelete, titleVisibility: .visible) {
                Button("Elimina", role: .destructive, action: performDeleteSelected)
                Button("Annulla", role: .cancel) { }
            }
            #endif
            // .sheet would leave a card with rounded corners that doesn't cover the whole screen.
            // On Mac the reader lives in its own window (see openComic), so there's
            // nothing to present here.
            #if os(iOS)
            .fullScreenCover(item: Binding(get: { rootReader == nil ? localReader.comic : nil },
                                           set: { localReader.comic = $0 })) { comic in
                ReaderView(comic: comic, libraryComics: localReader.libraryComics)
                    .readerZoomDestination(id: comic.objectID, in: localReader.zoomsFromCover ? (rootReaderZoom ?? localReaderZoom) : nil)
            }
            #elseif os(tvOS)
            .navigationDestination(item: $detailComic) { comic in
                TVComicDetailView(
                    comic: comic,
                    // "Continuare con:" proposes the next comic in *display* order (series
                    // sections, then title — what the grid shows), not the flat title order.
                    onRead: { openReader(comic, libraryComics: LibraryGrouping.sections(for: filtered).flatMap(\.comics)) },
                    onDelete: {
                        // Pop first, then delete: the pushed detail observes this object and
                        // must not outlive it.
                        detailComic = nil
                        DispatchQueue.main.async {
                            viewModel.delete(comic, from: context)
                        }
                    }
                )
            }
            #endif
            #if os(iOS)
            // Same fallback as the Mac sidebar: the last favorite unfavorited from under
            // this filter would otherwise leave it stuck showing an empty grid.
            .onChange(of: comics.contains(where: \.isFavorite)) { _, hasFavorites in
                if isFavoritesOnly, !hasFavorites { isFavoritesOnly = false }
            }
            // Locked again (or nothing protected any more): "Protetti" goes away, back to the library.
            .onChange(of: showsProtectedFilter) { _, shows in
                if !shows, iOSSourceSelection == .protected { iOSSourceSelection = nil }
            }
            .modifier(OpenReaderRestoration(
                selectedComic: selectedComic,
                isLibraryEmpty: comics.isEmpty,
                restore: restoreOpenReaderIfNeeded,
                onReaderClosed: {
                    if !isDismissingReaderForLock { OpenReaderMemory.forget() }
                    isDismissingReaderForLock = false
                }
            ))
            #endif
            .sheet(isPresented: $isToolsPresented) {
                SettingsSheet()
            }
            #if !os(tvOS)
            .sheet(item: $infoComic) { comic in
                ComicInfoSheet(
                    comic: comic,
                    loadedPageCount: nil,
                    onToggleFavorite: { comic.isFavorite.toggle(); try? context.save() }
                )
            }
            #endif
            // The lock screen is a SwiftUI overlay at the root (`ChunkyApp`), but sheets and
            // covers are presented by UIKit/AppKit *above* that root: without this, the reader,
            // Tools (Settings) and Accounts stayed usable on top of the lock screen.
            .onReceive(ParentalLock.shared.$isLocked.removeDuplicates().filter { $0 }) { _ in
                dismissPresentationsForLock()
            }
            .protectionFlow($protectionRequest)
            .modifier(SpotlightLibrarySync(comics: comics, open: { openComic($0) }))
            #if !os(tvOS)
            .modifier(OnboardingPresenter(isLibraryEmpty: comics.isEmpty))
            #endif
            #if !os(tvOS)
            // On tvOS "Novità" is a section inline in the grid (see `newComicsSection`) and
            // "Ora in lettura" is its own root tab (`TVRootTabView`) — neither needs a sheet
            // here. Account is a tab too, but its own sheet above stays shared: `AccountsView`
            // is still reached this way from `ReaderView`'s header.
            .sheet(isPresented: $isAccountsPresented) {
                NavigationStack { AccountsView().toolbarDoneButton { isAccountsPresented = false } }
                    .sheetSized()
            }
            .sheet(item: $librarySheet) { sheet in
                switch sheet {
                case .webUpload:
                    NavigationStack { LocalUploadView().toolbarDoneButton { librarySheet = nil } }
                        .sheetSized()
                case .addServer(let kind):
                    AddAccountView(initialKind: kind)
                case .downloads:
                    NavigationStack { DownloadsView().toolbarDoneButton { librarySheet = nil } }
                        .sheetSized()
                case .pro:
                    NavigationStack { ProView().toolbarDoneButton { librarySheet = nil } }
                        .sheetSized()
                case .trackerLink(let target):
                    TrackerLinkSheet(target: target)
                }
            }
            #endif
            #if os(macOS)
            .searchable(text: $searchText, placement: .toolbar, prompt: "Cerca per titolo o serie")
            #elseif os(tvOS)
            // tvOS's .searchable field has no cancel/collapse affordance in the remote-driven
            // focus model — it renders as a permanently pinned field the user can't dismiss.
            // That's exactly right for a dedicated search tab, though (the system pattern),
            // so it's attached there only.
            .modifier(TVSearchableModifier(isEnabled: isSearchTab, text: $searchText))
            #else
            .searchable(text: $searchText, prompt: "Cerca per titolo o serie")
            #endif
            // Holds on both platforms: on iPad you can drag from Files, on Mac from the
            // Finder. `URL` is already a system `Transferable` (it represents itself as a file URL),
            // so nothing more is needed than filtering the supported extensions.
            // No drag-and-drop source on tvOS (no Files/Finder equivalent), so `dropDestination`
            // itself is unavailable there.
            #if !os(tvOS)
            .dropDestination(for: URL.self) { urls, _ in
                let supported = urls.filter { ComicFormat(fileExtension: $0.pathExtension) != nil }
                guard !supported.isEmpty else { return false }
                viewModel.importFiles(supported, into: context)
                return true
            } isTargeted: { isDropTargeted = $0 }
            .overlay {
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Color.accentColor, lineWidth: 3)
                        .padding(6)
                        .allowsHitTesting(false)
                }
            }
            #endif
            .modifier(NewGroupPromptModifier(isPresented: $isNewGroupPromptPresented, name: $newGroupName, onCreate: applyGroup))
            #if os(macOS)
            // A selection only means something for what's on screen: switching series in the
            // sidebar or typing a search starts from nothing selected, so the toolbar trash /
            // Delete key can never act on comics filtered out of sight.
            .onChange(of: selection) { selectedIDs.removeAll() }
            // Groups start closed in one style and open in the other: begin from the default.
            .onChange(of: groupStyleRaw) { collapsedGroups = [] }
            .onChange(of: searchText) { selectedIDs.removeAll() }
            .onChange(of: usesTableLayout) { selectedIDs.removeAll() }
            // `nil` while the parental lock is active: otherwise a keyboard command
            // (⌘O, ⇧⌘N) would still act on the library from underneath the lock screen.
            .focusedSceneValue(\.libraryActions, lock.isLocked ? nil : LibraryCommandActions(
                importFiles: { isShowingFileImporter = true },
                newGroup: { isNewGroupPromptPresented = true },
                isGroupedBySeries: Binding(
                    get: { displayMode == .grouped },
                    set: { displayMode = $0 ? .grouped : .alphabetical }
                ),
                isTableLayout: $usesTableLayout
            ))
            #endif
            .overlay(importingOverlay)
            .background((theme.background ?? Color.clear).ignoresSafeArea())
            .foregroundColor(theme.text)
            .accentColor(theme.accent)
    }
}
