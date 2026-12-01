import SwiftUI
import CoreData
import UniformTypeIdentifiers

enum LibraryDisplayMode: String {
    case grouped
    case alphabetical
}

struct LibraryView: View {
    /// On macOS the sidebar decides which series to show; on iOS there's no sidebar and the
    /// selection always stays `.all`, so the behavior doesn't change.
    var selection: LibrarySelection = .all
    #if os(tvOS)
    /// The tvOS "Cerca" tab (`TVRootTabView`): same grid, driven by a system `.searchable`
    /// field — the standard tvOS search pattern (keyboard on top, results below) — instead of
    /// the whole library. Only there: on the other tabs a pinned search field has no way to be
    /// dismissed with the remote (see the note on `.searchable` below).
    var isSearchTab = false
    #endif

    @Environment(\.managedObjectContext) var context
    @StateObject private var safeComicResults = SafeComicResults()
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var lock = ParentalLock.shared
    #endif
    /// Which cells show "Proteggi con codice" or "Rimuovi protezione" (the covers observe it on their own).
    @ObservedObject private var protection = ProtectedComics.shared
    @State private var protectionRequest: ProtectionRequest?
    var comics: [ComicEntity] { safeComicResults.comics }

    @EnvironmentObject private var viewModel: LibraryViewModel
    @ObservedObject private var theme = AppTheme.shared
    /// Unica osservazione di `ICloudDownloadTracker` per tutta la libreria: se ogni cella
    /// osservasse il singleton, ogni update di `NSMetadataQuery` invaliderebbe tutte le
    /// celle (vedi `ComicCell.isPendingDownload`, calcolato qui e passato giù come Bool).
    @ObservedObject private var downloadTracker = ICloudDownloadTracker.shared
    @State private var isShowingFileImporter = false
    #if os(iOS)
    // On Mac the reader lives in its own window (see `openComic`); on tvOS it is a root
    // overlay (`TVReaderOverlay`); this state is for iOS's `.fullScreenCover`.
    /// The reader is presented by `ContentView` (`rootReaderPresenter`), so it survives a
    /// layout change; a library with no root presenter (inside a sheet) presents its own.
    @Environment(\.rootReaderPresenter) private var rootReader
    @State private var localReader = ReaderPresenter()
    private var reader: ReaderPresenter { rootReader ?? localReader }
    private var selectedComic: ComicEntity? {
        get { reader.comic }
        nonmutating set { reader.comic = newValue }
    }
    /// The lock closes the reader without the user leaving it: what `OpenReaderMemory` keeps
    /// must survive that, or the comic wouldn't reopen if the app is ended while locked.
    @State private var isDismissingReaderForLock = false
    /// Once per process, not per view: with several iPad windows only one reopens the comic.
    private static var didRestoreOpenReader = false
    #endif
    #if os(tvOS)
    // tvOS opens a detail screen (cover, metadata, "Leggi") before the reader — a cover tap
    // pushes here first; `TVComicDetailView`'s own button opens the reader overlay.
    @Environment(\.tvOpenReader) private var openReader
    @State private var detailComic: ComicEntity?
    #endif
    #if os(iOS)
    // Mac picks `.favorites` from the sidebar, which sets `selection` directly; tvOS has its own
    // "Preferiti" tab that passes `selection: .favorites` in the same way (see `TVRootTabView`).
    // Only iOS has neither a sidebar nor a tab for it, so it gets a toolbar toggle instead,
    // layered on top via `effectiveSelection`.
    @State private var isFavoritesOnly = false
    #endif
    // Nasconde i segnaposto mai scaricati (restano sul NAS e nello scan, ma non in vista).
    // Fuori dall'#if: il toggle sta solo nella toolbar iOS, ma il filtro è condiviso.
    @AppStorage("libraryDownloadedOnly") private var isDownloadedOnly = false
    @AppStorage(LibraryCoverSize.storageKey) private var coverSizeRaw = LibraryCoverSize.medium.rawValue
    private var coverSize: LibraryCoverSize { LibraryCoverSize(rawValue: coverSizeRaw) ?? .medium }
    private var coverSizeBinding: Binding<LibraryCoverSize> {
        Binding(get: { coverSize }, set: { coverSizeRaw = $0.rawValue })
    }
    @AppStorage(LibrarySources.includeRemoteInAllKey) private var includeRemoteInAll = false
    @AppStorage(LibrarySources.groupRemoteByFolderKey) private var groupsRemoteByFolder = true
    /// Remote accounts, for the source titles/menu and the folder grouping of an account page.
    @StateObject private var accountResults = SafeManagedObjectResults<RemoteAccountEntity>(request: {
        let request = NSFetchRequest<NSFetchRequestResult>(entityName: "RemoteAccountEntity")
        request.sortDescriptors = [NSSortDescriptor(keyPath: \RemoteAccountEntity.dateAdded, ascending: true)]
        return request
    }())
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// iPhone (no sidebar): the source picked from the toolbar's source menu, layered on top of
    /// `selection` like `isFavoritesOnly`.
    @State private var iOSSourceSelection: LibrarySelection?
    #endif
    @State private var displayMode: LibraryDisplayMode = .grouped
    @State private var searchText = ""
    @State private var isEditing = false
    @State var selectedIDs: Set<NSManagedObjectID> = []
    @State private var comicToDelete: ComicEntity?
    /// iOS: the confirmation for `comicToDelete` hangs off its own cover (see `ComicCell`), not
    /// off the whole library. Since iOS 26 a confirmation dialog is a popover pointing at the
    /// view it's attached to: attached here it popped up at the top of the screen, over the
    /// toolbar, pointing at nothing, whichever cover had been long-pressed.
    @State private var isDeleteAnchoredToCell = false
    @State private var isConfirmingBulkDelete = false
    @State private var collapsedGroups: Set<String> = []
    @State private var isNewComicsPresented = false
    @AppStorage("newTrayClearedAt") private var newTrayClearedAtTimestamp: Double = 0
    #if os(macOS)
    /// Per window, not global: opening a second library window (in the future) shouldn't
    /// force it into the same display mode as the other one.
    @SceneStorage("libraryUsesTableLayout") private var usesTableLayout = false
    /// The grid takes keyboard focus on click so Return (open) and Delete (remove) reach it.
    @FocusState private var isGridFocused: Bool
    #endif
    @State private var isToolsPresented = false
    #if !os(tvOS)
    /// Info sheet opened from a comic's context menu (grid and list); it was reachable only from the reader.
    @State private var infoComic: ComicEntity?
    #endif
    @State private var isAccountsPresented = false
    #if !os(tvOS)
    /// Web upload, a new server, downloads: opened from the toolbar menus.
    @State private var librarySheet: LibrarySheet?
    #endif
    /// The file picker is asking for a folder of images (the "+" menu), not for comics.
    @State private var importsFolder = false
    /// Filter by reading status (filter menu); nil = every comic.
    @State private var statusFilter: ReadStatus?
    @State var isNewGroupPromptPresented = false
    @State private var newGroupName = ""
    /// Only for the drag & drop visual indication: there's no other state to track, the
    /// drop itself is handled entirely inside `.dropDestination`.
    @State private var isDropTargeted = false

    private var effectiveSelection: LibrarySelection {
        #if os(iOS)
        isFavoritesOnly ? .favorites : (iOSSourceSelection ?? selection)
        #else
        selection
        #endif
    }

    private var accounts: [RemoteAccountEntity] { accountResults.items }

    private func account(withID id: UUID) -> RemoteAccountEntity? {
        accounts.first { $0.id == id }
    }

    /// Title of a non-default selection, localized where it's ours; nil for "Tutti".
    private var selectionTitle: String? {
        switch effectiveSelection {
        case .all: return nil
        case .favorites: return AppLocalization.localizedString("Preferiti", comment: "Favorites tab title")
        case .reading: return AppLocalization.localizedString("In lettura", comment: "Now reading library view")
        case .group(let title): return title
        case .source(nil): return "iCloud Drive"
        case .device: return AppLocalization.localizedString("Su questo dispositivo", comment: "Library source: comics kept on this device")
        case .protected: return AppLocalization.localizedString("Protetti", comment: "Library filter: protected comics")
        case .source(let id?): return account(withID: id)?.name ?? AppLocalization.localizedString("Account", comment: "Remote account fallback title")
        }
    }

    private var libraryTitle: String {
        selectionTitle ?? "Chunky"
    }

    /// The account whose page is showing, when it's one with real folders (not OPDS feeds).
    private var folderGroupableAccount: RemoteAccountEntity? {
        guard case .source(let id?) = effectiveSelection,
              let account = account(withID: id),
              account.kind != .opds
        else { return nil }
        return account
    }

    private var isFolderGrouped: Bool {
        groupsRemoteByFolder && folderGroupableAccount != nil
    }

    private func gridSections(for filtered: [ComicEntity]) -> [LibraryGrouping.Section] {
        if groupsRemoteByFolder, let account = folderGroupableAccount, let root = account.serverURL?.absoluteString {
            return LibrarySources.folderSections(for: filtered, rootAbsoluteString: root)
        }
        return LibraryGrouping.sections(for: filtered)
    }

    /// "Chunky" on the unfiltered library repeats what the "Libreria" tab already says —
    /// no real tvOS app (Apple TV app, Infuse, Netflix) re-announces its own name as a screen
    /// title on its home tab. Only worth a title row when it says something the tab bar
    /// doesn't: "Preferiti", or a series/group name.
    private var tvOSLibraryTitle: String? {
        #if os(tvOS)
        // The search field itself heads the Cerca tab.
        if isSearchTab { return nil }
        #endif
        // "Preferiti" is ours and must be localized; a group title is the user's own series
        // name and stays verbatim.
        return selectionTitle
    }

    /// `.navigationTitle` on tvOS overlays a fixed screen position instead of a sticky header —
    /// confirmed on-device, the same bug already fixed in `ColorThemeView`/`ParentalLockSettingsView`,
    /// here on the library's own title: scrolling the grid ran comic cards right through "Chunky".
    /// Putting the title in the layout instead (a real row above the `ScrollView`, not `TVPanel`
    /// — this view keeps its own toolbar/fileImporter/sheet modifiers below, unlike those two)
    /// fixes it the same way. When there's nothing worth saying (see `tvOSLibraryTitle`), the
    /// row is skipped instead of showing an empty gap — `libraryGrid`'s own top padding already
    /// clears the focus-scale/safe-area margin.
    @ViewBuilder
    private func titledContent(filtered: [ComicEntity]) -> some View {
        if safeComicResults.error != nil {
            ContentUnavailableView {
                Label("Libreria non disponibile", systemImage: "exclamationmark.triangle")
            } description: {
                Text("Chunky non è riuscito a leggere la libreria. Riprova tra poco.")
            } actions: {
                Button("Riprova") { safeComicResults.retry() }
                    .buttonStyle(.borderedProminent)
            }
        } else {
            #if os(tvOS)
            // `gridColumns`' 6-column math (1760pt content + 80pt margin each side = 1920pt,
            // the full screen width) assumes that 80pt margin is the ONLY horizontal inset — but
            // SwiftUI applies the system's own safe-area inset to this content by default, on
            // top of it, starving the grid of real width and clipping the last column off the
            // right edge (confirmed live: the 6th card in a row was visibly cut off). Ignoring
            // the *horizontal* (and bottom) safe area makes the explicit 80pt margin the sole
            // authority, matching that math. Not the top edge: ignoring it too put the title
            // row ("Preferiti", a series name) up inside the tab bar's band.
            if let title = tvOSLibraryTitle {
                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                        .font(.largeTitle.bold())
                        .padding(.horizontal, gridHorizontalPadding)
                        .padding(.top, 20)
                        .padding(.bottom, 8)
                    content(filtered: filtered)
                }
                .ignoresSafeArea(edges: [.horizontal, .bottom])
            } else {
                content(filtered: filtered)
                    .ignoresSafeArea(edges: [.horizontal, .bottom])
            }
            #else
            content(filtered: filtered)
            #endif
        }
    }

    var body: some View {
        // Derivati calcolati una sola volta per valutazione di `body` e passati giù come
        // valori: prima ogni sotto-vista (`content`, `libraryGrid`, ogni cella via
        // `existingGroupNames`) li ricalcolava da sé a ogni accesso.
        let filtered = filteredComics
        return titledContent(filtered: filtered)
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
            .modifier(SpotlightLibrarySync(comics: comics, open: openComic))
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

    // MARK: - Toolbar

    @ViewBuilder
    private var leadingToolbarContent: some View {
        if isEditing {
            Button("Annulla") {
                isEditing = false
                selectedIDs.removeAll()
            }
        } else {
            #if os(iOS)
            // "In lettura" opened from "Vedi tutti": a way back, where Settings usually is.
            if iOSSourceSelection == .reading {
                Button { iOSSourceSelection = nil } label: {
                    Label("Libreria", systemImage: "chevron.left")
                }
            } else {
                toolsMenu
            }
            #else
            toolsMenu
            #endif
        }
    }

    #if os(macOS)
    // Each control is its own `ToolbarItem`, not an `HStack` inside a single `ToolbarItem`:
    // a single opaque view doesn't break down correctly into the "»" menu when the window is
    // narrow — macOS can only turn recognizable native controls into a submenu
    // (e.g. the Picker below, which becomes "View").
    //
    // Mac conventions (Finder/Photos/Books): no "Modifica" mode — a click selects, ⌘/⇧-click
    // extends, double click or Return opens, Delete removes — so the edit-mode pill is gone and
    // the bulk actions (status, group, trash) appear as plain toolbar items only while
    // something is selected. "Raggruppato/A-Z" lives in the Libreria menu ("Raggruppa per
    // serie"), Tools in ⌘, / the app menu: neither needs a toolbar pill of its own.
    @ToolbarContentBuilder
    private var macOSToolbarContent: some ToolbarContent {
        ToolbarItem {
            Picker("Vista", selection: $usesTableLayout) {
                // Label here too: if the window is narrow, the whole Picker collapses into a
                // "View" submenu — without text, the two entries would be two icons identical
                // in shape but with no indication of what they select.
                Label("Griglia", systemImage: "square.grid.2x2").tag(false)
                Label("Lista", systemImage: "list.bullet").tag(true)
            }
            .pickerStyle(.segmented)
            .labelStyle(.iconOnly)
            .help("Griglia / Lista")
            .accessibilityIdentifier("library.layoutPicker")
        }
        if !selectedIDs.isEmpty {
            ToolbarItem { statusMenu.help("Stato") }
            ToolbarItem { groupMenu.help("Gruppo") }
            ToolbarItem {
                Button(action: protectSelected) {
                    Label("Proteggi", systemImage: "lock")
                }
                .help("Proteggi")
            }
            ToolbarItem {
                Button(action: deleteSelected) {
                    Label("Rimuovi", systemImage: "trash")
                }
                .help("Rimuovi")
            }
        }
        ToolbarItem { sourcesMenu.help("Sorgenti e filtri") }
        ToolbarItem { LibraryDownloadsIndicator { librarySheet = .downloads }.help("Download in corso") }
        ToolbarItem { addMenu.help("Aggiungi fumetti o un server") }
        // The sidebar has "In lettura"; recently added comics keep their popover here.
        ToolbarItem { newComicsButton.help("Aggiunti di recente") }
        ToolbarItem { accountsLink.help("Server e account") }
    }

    /// Click on a cover: plain click selects only it, ⌘-click toggles it in the selection,
    /// ⇧-click adds it (no range extension — the grid has no single linear order across
    /// collapsed sections that a range could follow reliably). Focus moves to the grid so
    /// Return/Delete reach it even if the toolbar's search field had it.
    private func macSelect(_ comic: ComicEntity) {
        let modifiers = NSEvent.modifierFlags
        let id = comic.objectID
        if modifiers.contains(.command) {
            if selectedIDs.contains(id) { selectedIDs.remove(id) } else { selectedIDs.insert(id) }
        } else if modifiers.contains(.shift) {
            selectedIDs.insert(id)
        } else {
            selectedIDs = [id]
        }
        isGridFocused = true
    }

    /// Return: opens every selected comic (each in its own reader window, like Finder opens
    /// every selected file), in display order.
    private func macOpenSelection(in filtered: [ComicEntity]) -> Bool {
        let targets = filtered.filter { selectedIDs.contains($0.objectID) }
        guard !targets.isEmpty else { return false }
        // One reader window per comic: cap it so Return after ⌘A can't open dozens at once.
        targets.prefix(5).forEach(openComic)
        return true
    }

    /// Delete key / Edit ▸ Delete: same confirmations as the context menu (one comic) and the
    /// toolbar trash (several).
    private func macDeleteSelection(in filtered: [ComicEntity]) {
        let targets = filtered.filter { selectedIDs.contains($0.objectID) }
        if targets.count == 1 {
            comicToDelete = targets[0]
        } else if targets.count > 1 {
            isConfirmingBulkDelete = true
        }
    }
    #endif

    /// Panel, not a full-screen push. It's also the entry point for importing comics
    /// (Downloads / Web / iCloud Drive / other cloud services): there's no separate "Import"
    /// button.
    private var accountsLink: some View {
        Button(action: { isAccountsPresented = true }) {
            // Label, not a bare Image: when this button ends up in the overflow menu
            // (narrow window on Mac, or iPhone in landscape), an icon without text doesn't
            // explain what it does. Label shows only the icon in the normal toolbar and icon+text
            // when collapsed into a menu.
            Label("Server e account", systemImage: "server.rack")
        }
    }

    /// Opens Settings directly (one page with colors, protection, support): from the library
    /// there's nothing else the old "Tools" panel offered that Settings doesn't.
    private var toolsMenu: some View {
        Button(action: {
            #if os(macOS)
            // Settings is a window of its own on the Mac (see `ReaderContentView.openTools`).
            openWindow(id: "settings")
            #else
            isToolsPresented = true
            #endif
        }) {
            Label("Impostazioni", systemImage: "gearshape")
        }
    }

    #if !os(tvOS)
    /// "+": every way of bringing comics in — Files (NSOpenPanel on Mac), a browser on the same
    /// Wi-Fi, a folder of images — and connecting a server.
    private var addMenu: some View {
        LibraryAddMenu(
            onImportFiles: { importsFolder = false; isShowingFileImporter = true },
            onImportFolder: { importsFolder = true; isShowingFileImporter = true },
            onWebUpload: { librarySheet = .webUpload },
            onAddServer: { librarySheet = .addServer($0) }
        )
    }
    #endif

    // MARK: - Content

    /// "In lettura" (sidebar, or "Vedi tutti" on the iPhone card), unless searching.
    private var isReadingList: Bool {
        #if os(tvOS)
        false
        #else
        effectiveSelection == .reading && searchText.isEmpty
        #endif
    }

    private func content(filtered: [ComicEntity]) -> some View {
        Group {
            if isSearchPromptShown {
                ContentUnavailableView(
                    "Cerca nella libreria",
                    systemImage: "magnifyingglass",
                    description: Text("Scrivi un titolo o il nome di una serie.")
                )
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
        .environment(\.libraryShowsTitles, coverSize.showsTitles)
    }

    /// tvOS "Cerca" tab with nothing typed yet: a prompt, not the whole library again.
    private var isSearchPromptShown: Bool {
        #if os(tvOS)
        isSearchTab && searchText.trimmingCharacters(in: .whitespaces).isEmpty
        #else
        false
        #endif
    }

    /// Sources and view options. On iPhone it also picks the source (no sidebar there); on Mac and
    /// iPad the sidebar does that, so only the options remain. Hidden when there are no remote
    /// accounts and nothing to choose.
    @ViewBuilder
    private var sourcesMenu: some View {
        if !accounts.isEmpty || includeRemoteInAll || isDownloadedOnly || hasDeviceAndICloudComics || showsProtectedFilter {
            Menu {
                sourcesMenuContent
            } label: {
                Label("Sorgenti e filtri", systemImage: "line.3.horizontal.decrease.circle")
            }
            .accessibilityIdentifier("library.sourcesMenu")
        }
    }

    /// Source picker (iPhone) and source options: in the Mac's "Sorgenti e filtri" menu and at
    /// the top of the iPhone/iPad filter menu.
    @ViewBuilder
    private var sourcesMenuContent: some View {
        #if os(iOS)
        if usesSourceMenuPicker {
            Picker("Sorgente", selection: iOSSourceBinding) {
                Label("Tutti i fumetti", systemImage: "books.vertical").tag(LibrarySelection?.none)
                Label("In lettura", systemImage: "book").tag(LibrarySelection?.some(.reading))
                Label("iCloud Drive", systemImage: "icloud").tag(LibrarySelection?.some(.source(nil)))
                if comics.contains(where: \.isStoredOnDevice) {
                    Label("Su questo dispositivo", systemImage: "internaldrive").tag(LibrarySelection?.some(.device))
                }
                if showsProtectedFilter {
                    Label("Protetti", systemImage: "lock").tag(LibrarySelection?.some(.protected))
                }
                ForEach(accounts) { account in
                    Label(account.name ?? "Account", systemImage: account.kind.systemImage)
                        .tag(LibrarySelection?.some(.source(account.id)))
                }
            }
            .pickerStyle(.inline)
        }
        #endif
        if !accounts.isEmpty || includeRemoteInAll {
            Toggle(isOn: $includeRemoteInAll) {
                Label("Mostra gli account in «Tutti i fumetti»", systemImage: "externaldrive.connected.to.line.below")
            }
        }
        #if os(macOS)
        Toggle(isOn: $isDownloadedOnly) {
            Label("Solo scaricati", systemImage: "arrow.down.circle")
        }
        #endif
        if folderGroupableAccount != nil {
            Picker("Raggruppa per", selection: $groupsRemoteByFolder) {
                Text("Cartella").tag(true)
                Text("Serie").tag(false)
            }
        }
    }

    #if os(iOS)
    private var isFilterActive: Bool {
        isFavoritesOnly || isDownloadedOnly || statusFilter != nil || iOSSourceSelection != nil
    }

    private var filterMenu: some View {
        LibraryFilterMenu(
            favoritesOnly: $isFavoritesOnly,
            showsFavorites: isFavoritesOnly || comics.contains(where: \.isFavorite),
            downloadedOnly: $isDownloadedOnly,
            showsDownloaded: isDownloadedOnly || comics.contains(where: \.isRemotePlaceholder),
            status: $statusFilter,
            isActive: isFilterActive,
            onClear: {
                isFavoritesOnly = false
                isDownloadedOnly = false
                statusFilter = nil
                iOSSourceSelection = nil
            },
            sources: { sourcesMenuContent }
        )
    }
    #endif

    /// "Protetti" appears only after the unlock (see `LibrarySelection.protected`).
    private var showsProtectedFilter: Bool {
        #if os(iOS)
        protection.isUnlocked && comics.contains { protection.isProtected($0) }
        #else
        false
        #endif
    }

    /// Comics both in iCloud Drive and on this device: two sources to pick from, even with no account.
    private var hasDeviceAndICloudComics: Bool {
        comics.contains(where: \.isStoredOnDevice)
            && comics.contains { $0.sourceAccountID == nil && !$0.isStoredOnDevice }
    }

    #if os(iOS)
    /// Only without the sidebar (iPhone, iPad in a narrow window): otherwise the sidebar picks the
    /// source (see `ContentView`) and a second picker here would fight it.
    private var usesSourceMenuPicker: Bool {
        horizontalSizeClass != .regular
    }

    private var iOSSourceBinding: Binding<LibrarySelection?> {
        Binding(
            get: { iOSSourceSelection },
            set: { newValue in
                iOSSourceSelection = newValue
                if newValue != nil { isFavoritesOnly = false }
            }
        )
    }
    #endif

    private var filteredComics: [ComicEntity] {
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

    /// Gap between whole sections (end of one section's grid, start of the next section's
    /// header) — same reasoning as `tvOSSectionHeaderSpacing`/`tvOSGridRowSpacing`: a focused
    /// card's `.card` scale needs real margin on every side, not just within one section.
    /// Confirmed on-device: at 8pt, the next section's header text ("ALTRI FUMETTI", its count)
    /// visually collided with the previous section's last row of card titles.
    private var tvOSSectionGap: CGFloat {
        #if os(tvOS)
        56
        #else
        8
        #endif
    }

    private func libraryGrid(filtered: [ComicEntity]) -> some View {
        // Raggruppamento e nomi dei gruppi una sola volta per valutazione: prima erano
        // computed ricalcolati a ogni accesso, e ogni cella pagava l'ordinamento
        // dell'intera libreria alla propria creazione (anche quelle materializzate
        // pigramente durante lo scroll).
        let sections = gridSections(for: filtered)
        let names = existingGroupNames
        #if os(macOS)
        // Su macOS un solo container lazy: `LazyVStack` di N `LazyVGrid` costringe ogni
        // griglia a misurarsi da sé a ogni frame di scroll (lento su AppKit, invisibile
        // su iOS). iOS/tvOS tengono il percorso sotto, già fluido / tarato sul focus engine.
        return macOSFlatGrid(filtered: filtered, sections: sections, names: names)
        #else
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: tvOSSectionGap) {
                #if os(tvOS)
                // No separate "Novità" tab/popover on tvOS (see `TVRootTabView`): recently
                // added comics get their own section at the top of the grid instead, same
                // `sectionView` used for every other group. Only on the unfiltered "Libreria"
                // tab (`effectiveSelection == .all`) — on "Preferiti" or a series view this
                // section listed comics outside that selection, defeating the point of being
                // there (confirmed live: the Preferiti tab showed non-favorite comics under
                // "Novità" even though `filteredComics` itself was correctly favorites-only).
                //
                // A horizontal row capped at `tvOSRecentLimit`, not a full grid section: as a
                // grid it repeated a whole screen of comics that the series sections below show
                // again. "Segna come visti" empties it (same `newTrayClearedAt` as the iOS/macOS
                // "Novità" popover's "Cancella").
                if showsTVRecentRow {
                    recentComicsRow(names: names)
                }
                #endif
                #if os(iOS)
                // Only on the plain library: not while searching, selecting, or inside a
                // filter/series/source view, where a comic from elsewhere would be out of place.
                if effectiveSelection == .all, searchText.isEmpty, !isEditing,
                   let current = ContinueReadingCard.featured(in: filtered) {
                    ContinueReadingCard(comic: current, otherCount: LibrarySources.filter(Array(comics), selection: .reading, includeRemoteInAll: true).count - 1,
                                        onShowAll: { iOSSourceSelection = .reading }) { openComic(current) }
                        .padding(.horizontal, gridHorizontalPadding)
                }
                // What came in during the last week, in its own row (it used to be a "Novità"
                // popover behind an envelope icon). Not when it would just repeat the whole
                // library below it.
                if effectiveSelection == .all, searchText.isEmpty, !isEditing,
                   !recentComics.isEmpty, recentComics.count < filtered.count {
                    recentRow(names: names)
                }
                #endif
                switch displayMode {
                case .grouped:
                    ForEach(sections) { section in
                        #if os(tvOS)
                        sectionView(title: section.title, comics: section.comics, names: names, showsHeader: !(sections.count == 1 && !showsTVRecentRow))
                        #else
                        sectionView(title: section.title, comics: section.comics, names: names)
                        #endif
                    }
                case .alphabetical:
                    Text("Tutti i fumetti (\(filtered.count))")
                        .font(.title3.weight(.semibold))
                        .padding(.horizontal, gridHorizontalPadding)
                    LazyVGrid(columns: gridColumns, spacing: tvOSGridRowSpacing) {
                        ForEach(filtered) { comic in
                            cell(for: comic, names: names)
                        }
                    }
                    .padding(.horizontal, gridHorizontalPadding)
                }
            }
            .padding(.vertical)
            #if os(tvOS)
            // Extra top/bottom padding on the scroll container so `.card`'s focus-scale
            // doesn't get clipped at the very top/bottom of the grid — same idiom Apple's own
            // "Destination Video" sample uses ("In tvOS, add vertical padding to accommodate
            // card resizing").
            .padding(.vertical, 60)
            #endif
        }
        #if os(tvOS)
        // Marks the grid as its own focus region, distinct from the top tab bar: without it,
        // the focus engine's directional heuristics between the tab bar and this ScrollView
        // were unreliable — reported live (and reproduced): Up from the grid reaches the tab
        // bar fine, but Down from the tab bar back into the grid got stuck there instead of
        // returning to the last-focused cell, so the bar never scrolled back out of the way.
        // `.focusSection()` is Apple's own documented fix for exactly this "top bar above a
        // scrollable region" shape.
        .focusSection()
        #endif
        #endif
    }

    #if os(macOS)
    /// Griglia macOS come unico `LazyVGrid` con `Section` (gli header occupano tutta la
    /// larghezza da sé): niente `LazyVStack` di N griglie annidate. Stessi header
    /// comprimibili e stesse celle del percorso condiviso, solo un layout piatto che
    /// AppKit riesce a scrollare senza rimisurare tutto a ogni frame.
    private func macOSFlatGrid(filtered: [ComicEntity], sections: [LibraryGrouping.Section], names: [String]) -> some View {
        ScrollView {
            LazyVGrid(columns: gridColumns, spacing: 20) {
                switch displayMode {
                case .grouped:
                    ForEach(sections) { section in
                        Section {
                            if !collapsedGroups.contains(section.title) {
                                ForEach(section.comics) { comic in
                                    cell(for: comic, names: names)
                                }
                            }
                        } header: {
                            Button {
                                withAnimation {
                                    if collapsedGroups.contains(section.title) {
                                        collapsedGroups.remove(section.title)
                                    } else {
                                        collapsedGroups.insert(section.title)
                                    }
                                }
                            } label: {
                                // Senza inset proprio: l'header occupa già la larghezza del
                                // contenuto (dentro il padding della griglia) e il padding di
                                // default lo disallineerebbe dalle celle di 16pt.
                                sectionHeaderContent(title: section.title, comics: section.comics, horizontalPadding: 0)
                            }
                            .buttonStyle(PlainButtonStyle())
                        }
                    }
                case .alphabetical:
                    Section {
                        ForEach(filtered) { comic in
                            cell(for: comic, names: names)
                        }
                    } header: {
                        Text("Tutti i fumetti (\(filtered.count))")
                            .font(.subheadline.bold())
                            .foregroundColor(theme.secondaryText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(.horizontal, gridHorizontalPadding)
            .padding(.vertical)
        }
        // Click on empty space (between or below the covers): deselect, like the Finder.
        // A background, so the covers' own gestures win wherever there is one.
        .background(
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    selectedIDs.removeAll()
                    isGridFocused = true
                }
        )
    }
    #endif

    #if os(tvOS)
    private static let tvOSRecentLimit = 10

    private var showsTVRecentRow: Bool {
        effectiveSelection == .all && !isSearchTab && searchText.isEmpty && !recentComics.isEmpty
    }

    private func recentComicsRow(names: [String]) -> some View {
        let shown = Array(recentComics.prefix(Self.tvOSRecentLimit))
        return VStack(alignment: .leading, spacing: tvOSSectionHeaderSpacing) {
            sectionHeaderContent(title: LibraryGrouping.recentTitle, comics: shown)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 40) {
                    ForEach(shown) { comic in
                        cell(for: comic, names: names)
                            .frame(width: 260)
                    }
                    // At the end of the row, not in the header: Down from the tab bar should
                    // land on the first cover, not on a button that empties the row.
                    markRecentAsSeenButton
                }
                .padding(.horizontal, gridHorizontalPadding)
                // Room for `.card`'s focus scale, which isn't part of layout.
                .padding(.vertical, 30)
            }
            .scrollClipDisabled()
            .focusSection()
        }
    }

    private var markRecentAsSeenButton: some View {
        Button(action: { newTrayClearedAtTimestamp = Date().timeIntervalSince1970 }) {
            VStack(spacing: 16) {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 56))
                    .accessibilityHidden(true)
                Text("Segna come visti")
                    .font(.callout.bold())
                    .multilineTextAlignment(.center)
            }
            .frame(width: 260, height: 390)
        }
        .buttonStyle(.card)
    }
    #endif

    #if os(iOS)
    private func recentRow(names: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Aggiunti di recente")
                    .font(.title3.weight(.semibold))
                Spacer()
                // Same "seen" mark the Mac popover's "Cancella" and the Apple TV row use.
                Button("Nascondi") { newTrayClearedAtTimestamp = Date().timeIntervalSince1970 }
                    .font(.subheadline)
            }
            .padding(.horizontal, gridHorizontalPadding)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(Array(recentComics.prefix(12))) { comic in
                        cell(for: comic, names: names)
                            .frame(width: 110)
                    }
                }
                .padding(.horizontal, gridHorizontalPadding)
            }
        }
        .accessibilityIdentifier("library.recentRow")
    }
    #endif

    /// Comics imported in the last 7 days and not yet "unmarked" with Clear: feed
    /// the "New" popover, not a fixed section in the library.
    private var recentComics: [ComicEntity] {
        let cutoff = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? .distantPast
        let clearedAt = Date(timeIntervalSince1970: newTrayClearedAtTimestamp)
        let effectiveCutoff = max(cutoff, clearedAt)
        return comics
            .filter { ($0.dateAdded ?? .distantPast) > effectiveCutoff }
            .sorted { ($0.dateAdded ?? .distantPast) > ($1.dateAdded ?? .distantPast) }
    }

    /// Always visible, even without new comics.
    private var newComicsButton: some View {
        Button(action: { isNewComicsPresented = true }) {
            Label("Aggiunti di recente", systemImage: "sparkles")
        }
        .platformPopover(isPresented: $isNewComicsPresented) {
            NewComicsView(comics: recentComics) {
                openComic($0)
                isNewComicsPresented = false
            } onClear: {
                newTrayClearedAtTimestamp = Date().timeIntervalSince1970
                isNewComicsPresented = false
            }
        }
    }

    private var gridColumns: [GridItem] {
        #if os(tvOS)
        // Fixed-size columns, not `.adaptive` (phone/tablet/Mac's sizing): tvOS's focus engine
        // and `.card` button style behave more predictably with fixed geometry, per Apple's own
        // "Destination Video" sample. 6 columns of 260×390pt (2:3 covers) fill the HIG-recommended
        // 1760pt safe-area width (1920 − 80pt each side) with 40pt gaps between them.
        Array(repeating: GridItem(.fixed(260), spacing: 40), count: 6)
        #else
        #if os(iOS)
        return coverSize.columns(isCompactWidth: horizontalSizeClass == .compact)
        #else
        return coverSize.columns(isCompactWidth: false)
        #endif
        #endif
    }

    /// HIG side margin on tvOS (80pt); the default small inset everywhere else.
    private var gridHorizontalPadding: CGFloat {
        #if os(tvOS)
        80
        #else
        16
        #endif
    }

    private func sectionHeaderContent(title: String, comics: [ComicEntity], horizontalPadding: CGFloat? = nil) -> some View {
        HStack {
            #if !os(tvOS)
            Image(systemName: collapsedGroups.contains(title) ? "chevron.right" : "chevron.down")
                .font(.footnote.weight(.semibold))
                .foregroundColor(theme.secondaryText)
            #endif
            // A server folder is a place, not a series: no issue range ("MARVEL 1" for a lone
            // "Spider-Man 001" would read as an issue number).
            #if os(tvOS)
            Text(isFolderGrouped ? title.uppercased() : LibraryGrouping.headerText(title: title, comics: comics))
                .font(.subheadline.bold())
            #else
            // Sentence case and larger, like the section headers of Books and the App Store.
            Text(isFolderGrouped ? title : LibraryGrouping.headerText(title: title, comics: comics).capitalized)
                .font(.title3.weight(.semibold))
            #endif
            // On tvOS's wide grid, pushing this metadata to the far edge with a full-width
            // Spacer leaves it looking like an unrelated stray number — keep it next to the
            // title instead, like the row content below it. No "started" badge here (unlike
            // non-tvOS): each card already shows its own progress badge, so a section-level
            // one is redundant, and a bare "· INIZIATA" reads as a cryptic status label
            // instead of a count.
            #if os(tvOS)
            Text(AppLocalization.plural(
                comics.count,
                singularKey: "%d fumetto",
                pluralKey: "%d fumetti",
                comment: "Comic count in a library section"
            ))
                .font(.caption)
                .foregroundColor(theme.secondaryText)
            Spacer()
            #else
            Spacer()
            // Each cover already shows its own progress: the count alone, in words.
            Text(AppLocalization.plural(
                comics.count,
                singularKey: "%d fumetto",
                pluralKey: "%d fumetti",
                comment: "Comic count in a library section"
            ))
                .font(.footnote)
                .foregroundColor(theme.secondaryText)
            #endif
        }
        .padding(.horizontal, horizontalPadding ?? gridHorizontalPadding)
    }

    /// `.card`'s tvOS focus-scale is a transform, not a layout change: a focused card in the
    /// first grid row visibly grows up into the section header above it. Confirmed on a real
    /// device — a screenshot taken via `XCUIApplication.screenshot()` did NOT show this overlap
    /// (the system compositor's focus-scale effect isn't captured by that API), so don't trust
    /// automated screenshots to validate spacing fixes in this area — only a real on-device look.
    private var tvOSSectionHeaderSpacing: CGFloat {
        #if os(tvOS)
        40
        #else
        8
        #endif
    }

    private func sectionView(title: String, comics: [ComicEntity], names: [String], showsHeader: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: tvOSSectionHeaderSpacing) {
            #if os(tvOS)
            // No collapsible-section pattern on tvOS (a full-width focusable header bar
            // is jarring on a TV) — the header is just a static label, always expanded.
            if showsHeader {
                sectionHeaderContent(title: title, comics: comics)
            }
            #else
            Button {
                withAnimation {
                    if collapsedGroups.contains(title) {
                        collapsedGroups.remove(title)
                    } else {
                        collapsedGroups.insert(title)
                    }
                }
            } label: {
                sectionHeaderContent(title: title, comics: comics)
            }
            .buttonStyle(PlainButtonStyle())
            #endif

            if !collapsedGroups.contains(title) {
                LazyVGrid(columns: gridColumns, spacing: tvOSGridRowSpacing) {
                    ForEach(comics) { comic in
                        cell(for: comic, names: names)
                    }
                }
                .padding(.horizontal, gridHorizontalPadding)
            }
        }
    }

    /// Same reasoning as `tvOSSectionHeaderSpacing`: a focused card's `.card` scale grows up
    /// into the row above it, not just down toward its own title. `LazyVGrid`'s default row
    /// spacing (20pt, fine on iOS/macOS where nothing scales on focus) isn't enough margin.
    private var tvOSGridRowSpacing: CGFloat {
        #if os(tvOS)
        40
        #else
        coverSize.rowSpacing
        #endif
    }

    // `names` arriva già calcolato da `libraryGrid` (una volta per valutazione di `body`),
    // non ricalcolato qui dentro a ogni cella.
    private func cell(for comic: ComicEntity, names: [String]) -> some View {
        ComicCell(
            comic: comic,
            isEditing: isEditing,
            isSelected: selectedIDs.contains(comic.objectID),
            existingGroupNames: names,
            isPendingDownload: downloadTracker.pendingRelativePaths.contains(comic.relativePath ?? ""),
            isProtected: protection.isProtected(comic),
            onToggleProtection: { requestProtectionToggle(for: comic) },
            onSelect: { handleTap(on: comic) },
            onOpen: { openComic(comic) },
            onDelete: {
                comicToDelete = comic
                #if os(iOS)
                isDeleteAnchoredToCell = true
                #endif
            },
            isConfirmingDelete: Binding(
                get: { isDeleteAnchoredToCell && comicToDelete?.objectID == comic.objectID },
                set: { if !$0 { cancelDeleteComic() } }
            ),
            onConfirmDelete: confirmDeleteComic,
            onAssignGroup: { assignGroup($0, to: comic) },
            onShowInfo: {
                #if !os(tvOS)
                infoComic = comic
                #endif
            }
        )
    }

    /// Same effect as `applyGroup`, for a single comic instead of the current bulk selection —
    /// used by `ComicCell`'s own context menu, the only per-comic entry point to grouping.
    private func assignGroup(_ name: String?, to comic: ComicEntity) {
        comic.seriesName = name ?? LibraryViewModel.deriveSeriesName(fromFallbackTitle: comic.title ?? "")
        try? context.save()
    }

    private func requestProtectionToggle(for comic: ComicEntity) {
        protectionRequest = ProtectionRequest(kind: protection.isProtected(comic) ? .unprotect : .protect, comics: [comic])
    }

    /// Bulk action: only protects. Removing protections asks for the passcode, one comic at a time.
    private func protectSelected() {
        let selected = filteredComics.filter { selectedIDs.contains($0.objectID) }
        guard !selected.isEmpty else { return }
        protectionRequest = ProtectionRequest(kind: .protect, comics: selected)
        #if os(iOS)
        selectedIDs.removeAll()
        isEditing = false
        #endif
    }

    private func handleTap(on comic: ComicEntity) {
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
            openComic(comic)
        }
        #endif
    }

    /// The single place from which a comic is "opened": on iOS it sets the state that presents the
    /// `fullScreenCover`, on tvOS it pushes the detail screen (whose button opens the reader
    /// overlay), on Mac it opens an independent window (see `ComicID`,
    /// `ReaderWindowContainer`).
    private func openComic(_ comic: ComicEntity) {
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
        reader.libraryComics = filteredComics
        selectedComic = comic
        #endif
    }

    #if os(iOS)
    /// Reopens the comic that was open when iOS ended the app in the background (see
    /// `OpenReaderMemory`). Not over the lock screen, and not in UI tests that don't ask for it:
    /// a comic left open by another test would cover the library.
    private func restoreOpenReaderIfNeeded() {
        guard !Self.didRestoreOpenReader, !ParentalLock.shared.isLocked, selectedComic == nil, !comics.isEmpty else { return }
        let arguments = CommandLine.arguments
        guard !arguments.contains("--uitesting") || arguments.contains("--uitesting-restore-reader") else { return }
        Self.didRestoreOpenReader = true
        guard let comic = OpenReaderMemory.rememberedComic(in: comics, context: context) else {
            OpenReaderMemory.forget()
            return
        }
        reader.libraryComics = filteredComics
        selectedComic = comic
    }
    #endif

    /// Closes everything this view presents above the lock screen (see the `onChange` on
    /// `lock.isLocked`). Without animation: the lock usually fires while the scene is going to
    /// the background, where an animated dismissal may never get to run.
    private func dismissPresentationsForLock() {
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

    private func confirmDeleteComic() {
        if let comicToDelete {
            selectedIDs.remove(comicToDelete.objectID)
            viewModel.delete(comicToDelete, from: context)
        }
        cancelDeleteComic()
    }

    private func cancelDeleteComic() {
        comicToDelete = nil
        isDeleteAnchoredToCell = false
    }

    private func deleteSelected() {
        isConfirmingBulkDelete = true
    }

    private func performDeleteSelected() {
        for comic in filteredComics where selectedIDs.contains(comic.objectID) {
            viewModel.delete(comic, from: context)
        }
        selectedIDs.removeAll()
        isEditing = false
    }

    // MARK: - Misc

    private var isErrorPresented: Binding<Bool> {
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
    private var importingOverlay: some View {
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

    private var emptyState: some View {
        ContentUnavailableView {
            Label("La tua libreria è vuota", systemImage: "books.vertical")
        } description: {
            #if os(tvOS)
            Text("Se hai già una libreria su iPhone o Mac con lo stesso Apple ID, comparirà qui automaticamente. Altrimenti apri \"Account\" per caricare fumetti da un browser sulla stessa rete.")
            #else
            Text("Importa fumetti in formato CBZ, CBR, CBT, PDF o EPUB per iniziare a leggere.")
            #endif
        } actions: {
            // No system file picker on tvOS: import there only happens via `accountsLink`
            // (LocalUploadServer / iCloud), already in the tvOS toolbar.
            #if !os(tvOS)
            Button(action: { isShowingFileImporter = true }) {
                Label("Importa fumetti", systemImage: "plus.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            #endif
        }
    }

    @ViewBuilder
    private var noResultsState: some View {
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
}

#if !os(tvOS)
private extension View {
    /// Only on protected cells: an explicit value, even empty, would replace what an unprotected
    /// cell exposes on its own (the Mac grid item combines its children's values).
    @ViewBuilder
    func protectedAccessibilityValue(_ isProtected: Bool) -> some View {
        if isProtected {
            accessibilityValue(Text(AppLocalization.localizedString("Protetto", comment: "Comic accessibility status")))
        } else {
            self
        }
    }
}
#endif

private struct ComicCell: View {
    let comic: ComicEntity
    let isEditing: Bool
    let isSelected: Bool
    let existingGroupNames: [String]
    /// Calcolato da `LibraryView` (unica osservatrice di `ICloudDownloadTracker`):
    /// osservare il singleton in ogni cella faceva ridisegnare l'intera griglia a ogni
    /// update di `NSMetadataQuery`, anche durante lo scroll.
    let isPendingDownload: Bool
    /// Passed in rather than observed per cell, like `isPendingDownload`.
    let isProtected: Bool
    let onToggleProtection: () -> Void
    let onSelect: () -> Void
    /// Mac only: double click opens (a single click selects, via `onSelect`). Elsewhere a tap
    /// already opens through `onSelect`, so this is the same action.
    let onOpen: () -> Void
    let onDelete: () -> Void
    /// iOS: true while this cover's own delete confirmation is up (see
    /// `LibraryView.isDeleteAnchoredToCell`), so the popover points at this cover.
    let isConfirmingDelete: Binding<Bool>
    let onConfirmDelete: () -> Void
    let onAssignGroup: (String?) -> Void
    /// Mac only: opens the comic's info sheet from the context menu.
    var onShowInfo: (() -> Void)?

    @ViewBuilder
    private var cellButton: some View {
        #if os(tvOS)
        // The title sits outside the Button, not inside `ComicGridItemView`'s combined
        // cover+title stack: nested inside the container that gets `.card`'s focus-scale
        // transform, it scaled and clipped awkwardly when focused (same fix Swiftfin's
        // `PosterButton` documents as "layout required for tvOS focused offset label behavior").
        // The gap below the button also needs to be real margin, not just rest-state spacing:
        // `.card`'s focus-scale grows the cover past its own frame without pushing the title
        // down, confirmed by an on-device photo showing the focused cover overlapping the title.
        VStack(alignment: .leading, spacing: 30) {
            Button(action: onSelect) {
                ComicCoverView(comic: comic, isPendingDownload: isPendingDownload)
                    .overlay(selectionBadge, alignment: .topLeading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.card)
            .accessibilityLabel(comic.title ?? AppLocalization.localizedString("Fumetto", comment: "Fallback comic accessibility label"))
            // State in the value, not the label: the label stays the bare title (UI tests and
            // VoiceOver users find the cell by it), the badges' meaning is read after it.
            .accessibilityValue(accessibilityStatus)

            // A ghost two-line block behind the real title, so every cell in a row reserves
            // the same title height regardless of whether this particular title wraps to one
            // line or two. Without it, a longer title (e.g. "Temple of the Lost King") made
            // its own row taller, and `.card`'s cover above it — bound to the same VStack —
            // shrank to compensate, ending up visibly shorter than its neighbors' covers in
            // the same row (confirmed live: covers misaligned/uneven heights across a row).
            ZStack(alignment: .topLeading) {
                Text("Two\nLines")
                    .opacity(0)
                    .accessibilityHidden(true)
                Text(comic.title ?? AppLocalization.localizedString("Senza titolo", comment: "Untitled comic fallback"))
                    .lineLimit(2)
            }
            .font(.caption.bold())
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        #elseif os(macOS)
        // Not a `Button`: a Mac grid item selects on click and opens on double click (Finder,
        // Photos, Books). The double-click recognizer is exclusive, the single click runs
        // simultaneously, so selection is immediate instead of waiting out the double-click
        // interval the way stacked `onTapGesture(count: 2)` + `onTapGesture` would.
        ComicGridItemView(comic: comic, showsPendingDownloadBadge: false, isPendingDownload: isPendingDownload)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(isSelected ? Color.accentColor.opacity(0.22) : Color.clear)
                    .padding(-5)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 2)
                    .padding(-5)
            )
            .contentShape(Rectangle())
            .gesture(TapGesture(count: 2).onEnded { onOpen() })
            .simultaneousGesture(TapGesture().onEnded { onSelect() })
            .contextMenu { cellMenu }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityLabel(comic.title ?? AppLocalization.localizedString("Fumetto", comment: "Fallback comic accessibility label"))
            .protectedAccessibilityValue(isProtected)
            .accessibilityAction { onOpen() }
        #else
        Button(action: onSelect) {
            ComicGridItemView(comic: comic, showsPendingDownloadBadge: false, isPendingDownload: isPendingDownload)
                .overlay(selectionBadge, alignment: .topLeading)
                .contentShape(Rectangle())
                .contextMenu { cellMenu }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(comic.title ?? AppLocalization.localizedString("Fumetto", comment: "Fallback comic accessibility label"))
        // The title stays the label (UI tests and VoiceOver find the cell by it).
        .protectedAccessibilityValue(isProtected)
        #endif
    }

    var body: some View {
        #if os(tvOS)
        cellButton
            .contextMenu { cellMenu }
        #else
        // Il controllo download sta SOPRA il bottone cella (sibling in overlay),
        // non dentro: dentro, il gesture del bottone mangerebbe il tap.
        cellButton
            .overlay(remoteDownloadControl, alignment: .bottomTrailing)
            #if os(iOS)
            .confirmationDialog("Eliminare questo fumetto?", isPresented: isConfirmingDelete, titleVisibility: .visible) {
                Button("Elimina", role: .destructive, action: onConfirmDelete)
                Button("Annulla", role: .cancel) { isConfirmingDelete.wrappedValue = false }
            }
            #endif
        #endif
    }

    /// Bottone download sul segnaposto remoto: scarica senza aprire il lettore e
    /// mostra l'avanzamento live. Su tvOS escluso (focus engine).
    #if !os(tvOS)
    @ViewBuilder
    private var remoteDownloadControl: some View {
        RemoteDownloadControl(comic: comic)
    }
    #endif

    /// Voci del menu contestuale della copertina. Su iOS il modificatore sta sul
    /// contenuto dentro il `Button`, non sul `Button` stesso: attaccato al bottone,
    /// il gesture del bottone mangiava il primo tap sulla voce (servivano due tap
    /// per "Rimuovi"). Su tvOS resta fuori, sul contenitore (focus engine).
    @ViewBuilder
    private var cellMenu: some View {
            if !isEditing {
                Button(action: onOpen) {
                    // A comic in progress says where it picks up.
                    if readStatus(for: comic) == .reading {
                        Label("Continua da pagina \(Int(comic.lastReadPage) + 1)", systemImage: "book")
                    } else {
                        Label("Apri", systemImage: "book")
                    }
                }
                if comic.lastReadPage > 0 {
                    Button {
                        restartComicFromBeginning(comic)
                        Task { @MainActor in RemoteProgressSync.requestPush(comic) }
                        onOpen()
                    } label: { Label("Ricomincia dall'inizio", systemImage: "arrow.counterclockwise") }
                }
                Button(action: toggleFavorite) {
                    Label(comic.isFavorite ? "Rimuovi dai preferiti" : "Aggiungi ai preferiti",
                          systemImage: comic.isFavorite ? "star.slash" : "star")
                }
                // Same two states the bulk-selection status menu offers, but only the
                // ones that make sense to jump to directly from a single comic: not
                // already finished → mark read, not already untouched → mark unread.
                // "Reading" (a specific mid-book page) isn't a one-tap action.
                if readStatus(for: comic) != .finished {
                    Button(action: { markStatus(.finished) }) {
                        Label("Segna come letto", systemImage: "checkmark.circle")
                    }
                }
                if readStatus(for: comic) != .unread {
                    Button(action: { markStatus(.unread) }) {
                        Label("Segna come non letto", systemImage: "circle")
                    }
                }
                if isPendingDownload {
                    Button(action: downloadFromICloud) {
                        Label("Scarica da iCloud", systemImage: "icloud.and.arrow.down")
                    }
                }
                // Per-comic equivalent of the bulk-selection group menu (`LibraryView.groupMenu`,
                // iOS/macOS only, needs a multi-select mode tvOS doesn't have): no "new group"
                // text entry here, just auto-derive or an existing name, reachable from any
                // single comic's own context menu regardless of platform.
                Menu {
                    Button("Automatico") { onAssignGroup(nil) }
                    ForEach(existingGroupNames, id: \.self) { name in
                        Button(name) { onAssignGroup(name) }
                    }
                } label: {
                    Label("Assegna a gruppo", systemImage: "rectangle.stack")
                }
                Button(action: onToggleProtection) {
                    Label(isProtected ? "Rimuovi protezione" : "Proteggi con codice",
                          systemImage: isProtected ? "lock.open" : "lock")
                }
                #if !os(tvOS)
                if let onShowInfo {
                    Button(action: onShowInfo) {
                        Label("Info fumetto", systemImage: "info.circle")
                    }
                }
                // The file itself, to AirDrop or save elsewhere: only once it's on this device.
                if !comic.isRemotePlaceholder, !isPendingDownload, !isProtected {
                    ShareLink(item: comic.fileURL) {
                        Label("Condividi file", systemImage: "square.and.arrow.up")
                    }
                }
                #endif
                #if os(macOS)
                Button(action: revealInFinder) {
                    Label("Mostra nel Finder", systemImage: "folder")
                }
                #endif
                Divider()
            }
            if !isEditing {
                Button(role: .destructive, action: onDelete) {
                    Label("Rimuovi", systemImage: "trash")
                }
            }
    }

    private func toggleFavorite() {
        comic.isFavorite.toggle()
        try? comic.managedObjectContext?.save()
        Haptics.tap()
    }

    private func markStatus(_ status: ReadStatus) {
        status.apply(to: comic)
        Haptics.tap()
        try? comic.managedObjectContext?.save()
        Task { @MainActor in RemoteProgressSync.requestPush(comic) }
    }

    /// Downloads without opening the reader: progress can be followed from the Downloads screen. The
    /// cover and page count arrive right after, when `ICloudDownloadTracker` notices
    /// that the file is now local and kicks off the placeholder completion.
    private func downloadFromICloud() {
        ComicDownloadService.downloadIfNeeded(comic: comic)
    }

    #if os(macOS)
    private func revealInFinder() {
        let url = comic.fileURL
        RevealInFinder.reveal(url)
    }
    #endif

    #if os(tvOS)
    /// What the cover's badges say visually (favorite star, checkmark, progress bar), for
    /// VoiceOver — e.g. "Preferito, In lettura 40%".
    private var accessibilityStatus: String {
        var parts: [String] = []
        if isProtected {
            parts.append(AppLocalization.localizedString("Protetto", comment: "Comic accessibility status"))
        }
        if comic.isFavorite {
            parts.append(AppLocalization.localizedString("Preferito", comment: "Comic accessibility status"))
        }
        switch readStatus(for: comic) {
        case .unread:
            parts.append(ReadStatus.unread.label)
        case .finished:
            parts.append(ReadStatus.finished.label)
        case .reading:
            parts.append("\(ReadStatus.reading.label) \(Int(comic.progress * 100))%")
        }
        if isPendingDownload || comic.isRemotePlaceholder {
            parts.append(AppLocalization.localizedString("Da scaricare", comment: "Comic accessibility status"))
        }
        return parts.joined(separator: ", ")
    }
    #endif

    @ViewBuilder
    private var selectionBadge: some View {
        if isEditing {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .foregroundColor(isSelected ? .accentColor : .white)
                .background(Circle().fill(isSelected ? Color.white : Color.black.opacity(0.4)))
                .padding(6)
        }
    }
}

#if os(macOS)
/// Window-scoped keyDown monitor for the library grid (see the call site for why it isn't
/// `onKeyPress`/`onDeleteCommand`). Only the library window's own events, only while it's key,
/// never while a text view (search field, alert text field) is first responder.
private struct LibraryGridKeyMonitor: NSViewRepresentable {
    enum Key { case delete, selectAll, escape }
    /// Returns true when the key was consumed.
    let onKey: (Key) -> Bool

    func makeNSView(context: Context) -> MonitoringView {
        let view = MonitoringView()
        view.onKey = onKey
        return view
    }

    func updateNSView(_ nsView: MonitoringView, context: Context) {
        nsView.onKey = onKey
    }

    final class MonitoringView: NSView {
        var onKey: ((Key) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
                return
            }
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.handle(event) else { return event }
                return nil
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }

        private func handle(_ event: NSEvent) -> Bool {
            guard let window, event.window === window, window.isKeyWindow,
                  window.attachedSheet == nil else { return false }
            if window.firstResponder is NSText { return false }
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let key: Key
            switch event.keyCode {
            case 51 where modifiers.isEmpty || modifiers == .command: key = .delete  // ⌫, ⌘⌫
            case 117 where modifiers.isEmpty: key = .delete                          // ⌦
            case 0 where modifiers == .command: key = .selectAll                     // ⌘A
            case 53 where modifiers.isEmpty: key = .escape
            default: return false
            }
            return onKey?(key) ?? false
        }
    }
}
#endif

private struct NewGroupPromptModifier: ViewModifier {
    @Binding var isPresented: Bool
    @Binding var name: String
    let onCreate: (String) -> Void

    func body(content: Content) -> some View {
        content.alert("Nuovo gruppo", isPresented: $isPresented) {
            TextField("Nome gruppo", text: $name)
            Button("Annulla", role: .cancel) { name = "" }
            Button("Crea") {
                let trimmed = name.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty { onCreate(trimmed) }
                name = ""
            }
        }
    }
}

#if os(tvOS)
/// `.searchable` only when enabled — a modifier can't be applied conditionally inline
/// without changing the view's type on each branch.
private struct TVSearchableModifier: ViewModifier {
    let isEnabled: Bool
    @Binding var text: String

    func body(content: Content) -> some View {
        if isEnabled {
            content.searchable(text: $text, prompt: "Cerca per titolo o serie")
        } else {
            content
        }
    }
}
#endif

extension UTType {
    static let cbz = UTType(exportedAs: "com.scunio.chunky.cbz")
    static let cbr = UTType(exportedAs: "com.scunio.chunky.cbr")
    static let cbt = UTType(exportedAs: "com.scunio.chunky.cbt")
    static let cb7 = UTType(exportedAs: "com.scunio.chunky.cb7")
    /// Every file type the library can import, for the file pickers.
    static let comicFiles: [UTType] = [.cbz, .cbr, .cbt, .cb7, .pdf, .epub, UTType("public.tar-archive"), .zip,
                                       UTType("com.rarlab.rar-archive"), UTType("org.7-zip.7-zip-archive"),
                                       UTType(filenameExtension: "gz"), UTType(filenameExtension: "tgz")].compactMap { $0 }
}

#Preview {
    let controller = PersistenceController(inMemory: true)
    return NavigationStack {
        LibraryView()
    }
    .environment(\.managedObjectContext, controller.container.viewContext)
    .environmentObject(LibraryViewModel())
}

#if os(iOS)
/// `LibraryView`'s part of `OpenReaderMemory`, in its own modifier so the library's long
/// modifier chain stays within what the compiler can type-check.
private struct OpenReaderRestoration: ViewModifier {
    let selectedComic: ComicEntity?
    let isLibraryEmpty: Bool
    let restore: () -> Void
    let onReaderClosed: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: selectedComic) { _, comic in
                if comic == nil { onReaderClosed() }
            }
            // The library loads after the first frame, and a launch with "Blocca Chunky
            // all'apertura" waits for the unlock: try again on both.
            .onAppear(perform: restore)
            .onChange(of: isLibraryEmpty) { restore() }
            .onReceive(ParentalLock.shared.$isLocked.removeDuplicates().filter { !$0 }) { _ in restore() }
    }
}
#endif
