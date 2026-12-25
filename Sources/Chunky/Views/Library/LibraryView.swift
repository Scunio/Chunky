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
    @StateObject var safeComicResults = SafeComicResults()
    #if os(macOS)
    @Environment(\.openWindow) var openWindow
    @ObservedObject var lock = ParentalLock.shared
    #endif
    /// Which cells show "Proteggi con codice" or "Rimuovi protezione" (the covers observe it on their own).
    @ObservedObject var protection = ProtectedComics.shared
    @State var protectionRequest: ProtectionRequest?
    var comics: [ComicEntity] { safeComicResults.comics }

    @EnvironmentObject var viewModel: LibraryViewModel
    @ObservedObject var theme = AppTheme.shared
    /// The header card depends on it.
    @ObservedObject var pro = ProStore.shared
    /// Unica osservazione di `ICloudDownloadTracker` per tutta la libreria: se ogni cella
    /// osservasse il singleton, ogni update di `NSMetadataQuery` invaliderebbe tutte le
    /// celle (vedi `ComicCell.isPendingDownload`, calcolato qui e passato giù come Bool).
    @ObservedObject var downloadTracker = ICloudDownloadTracker.shared
    @State var isShowingFileImporter = false
    #if os(iOS)
    // On Mac the reader lives in its own window (see `openComic`); on tvOS it is a root
    // overlay (`TVReaderOverlay`); this state is for iOS's `.fullScreenCover`.
    /// The reader is presented by `ContentView` (`rootReaderPresenter`), so it survives a
    /// layout change; a library with no root presenter (inside a sheet) presents its own.
    @Environment(\.rootReaderPresenter) var rootReader
    @State var localReader = ReaderPresenter()
    @Namespace var localReaderZoom
    @Environment(\.readerZoomNamespace) var rootReaderZoom
    var reader: ReaderPresenter { rootReader ?? localReader }
    var selectedComic: ComicEntity? {
        get { reader.comic }
        nonmutating set { reader.comic = newValue }
    }
    /// The lock closes the reader without the user leaving it: what `OpenReaderMemory` keeps
    /// must survive that, or the comic wouldn't reopen if the app is ended while locked.
    @State var isDismissingReaderForLock = false
    /// Once per process, not per view: with several iPad windows only one reopens the comic.
    static var didRestoreOpenReader = false
    #endif
    #if os(tvOS)
    // tvOS opens a detail screen (cover, metadata, "Leggi") before the reader — a cover tap
    // pushes here first; `TVComicDetailView`'s own button opens the reader overlay.
    @Environment(\.tvOpenReader) var openReader
    @State var detailComic: ComicEntity?
    #endif
    #if os(iOS)
    // Mac picks `.favorites` from the sidebar, which sets `selection` directly; tvOS has its own
    // "Preferiti" tab that passes `selection: .favorites` in the same way (see `TVRootTabView`).
    // Only iOS has neither a sidebar nor a tab for it, so it gets a toolbar toggle instead,
    // layered on top via `effectiveSelection`.
    @State var isFavoritesOnly = false
    #endif
    // Nasconde i segnaposto mai scaricati (restano sul NAS e nello scan, ma non in vista).
    // Fuori dall'#if: il toggle sta solo nella toolbar iOS, ma il filtro è condiviso.
    @AppStorage("libraryDownloadedOnly") var isDownloadedOnly = false
    @AppStorage(LibraryCoverSize.storageKey) var coverSizeRaw = LibraryCoverSize.medium.rawValue
    var coverSize: LibraryCoverSize { LibraryCoverSize(rawValue: coverSizeRaw) ?? .medium }
    var coverSizeBinding: Binding<LibraryCoverSize> {
        Binding(get: { coverSize }, set: { coverSizeRaw = $0.rawValue })
    }
    var groupStyleBinding: Binding<LibraryGroupStyle> {
        Binding(get: { LibraryGroupStyle(rawValue: groupStyleRaw) ?? .grid }, set: { groupStyleRaw = $0.rawValue })
    }
    @AppStorage(LibrarySources.includeRemoteInAllKey) var includeRemoteInAll = false
    @AppStorage(LibrarySources.groupRemoteByFolderKey) var groupsRemoteByFolder = true
    /// Remote accounts, for the source titles/menu and the folder grouping of an account page.
    @StateObject var accountResults = SafeManagedObjectResults<RemoteAccountEntity>(request: {
        let request = NSFetchRequest<NSFetchRequestResult>(entityName: "RemoteAccountEntity")
        request.sortDescriptors = [NSSortDescriptor(keyPath: \RemoteAccountEntity.dateAdded, ascending: true)]
        return request
    }())
    #if os(iOS)
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    /// iPhone (no sidebar): the source picked from the toolbar's source menu, layered on top of
    /// `selection` like `isFavoritesOnly`.
    @State var iOSSourceSelection: LibrarySelection?
    #endif
    @State var displayMode: LibraryDisplayMode = .grouped
    @State var searchText = ""
    @State var isEditing = false
    @State var selectedIDs: Set<NSManagedObjectID> = []
    @State var comicToDelete: ComicEntity?
    /// Covers on their way out: already faded, their comics about to be deleted.
    @State var vanishingIDs: Set<NSManagedObjectID> = []
    /// iOS: the confirmation for `comicToDelete` hangs off its own cover (see `ComicCell`), not
    /// off the whole library. Since iOS 26 a confirmation dialog is a popover pointing at the
    /// view it's attached to: attached here it popped up at the top of the screen, over the
    /// toolbar, pointing at nothing, whichever cover had been long-pressed.
    @State var isDeleteAnchoredToCell = false
    @State var isConfirmingBulkDelete = false
    /// Bumped on every delete: drives the haptic.
    @State var deleteFeedbackTick = 0
    /// Bumped when the empty state appears: the icon hops once.
    @State var emptyStateBounce = 0
    /// False until the first fetch is done and laid out; the content then fades in.
    @State var isContentVisible = false
    /// Groups the user toggled: collapsed in the grid style, *expanded* in the stack style
    /// (see `isGroupCollapsed`).
    @State var collapsedGroups: Set<String> = []
    @AppStorage(LibraryGroupStyle.storageKey) var groupStyleRaw = LibraryGroupStyle.grid.rawValue
    /// Read here only to know whether the header card has anything to show.
    @AppStorage(LibraryHeaderCardStyle.storageKey) var headerCardStyleRaw = LibraryHeaderCardStyle.classic.rawValue
    @State var isNewComicsPresented = false
    @AppStorage("newTrayClearedAt") var newTrayClearedAtTimestamp: Double = 0
    #if os(macOS)
    /// Per window, not global: opening a second library window (in the future) shouldn't
    /// force it into the same display mode as the other one.
    @SceneStorage("libraryUsesTableLayout") var usesTableLayout = false
    /// The grid takes keyboard focus on click so Return (open) and Delete (remove) reach it.
    @FocusState var isGridFocused: Bool
    #endif
    @State var isToolsPresented = false
    #if !os(tvOS)
    /// Info sheet opened from a comic's context menu (grid and list); it was reachable only from the reader.
    @State var infoComic: ComicEntity?
    #endif
    @State var isAccountsPresented = false
    #if !os(tvOS)
    /// Web upload, a new server, downloads: opened from the toolbar menus.
    @State var librarySheet: LibrarySheet?
    #endif
    /// The file picker is asking for a folder of images (the "+" menu), not for comics.
    @State var importsFolder = false
    /// Filter by reading status (filter menu); nil = every comic.
    @State var statusFilter: ReadStatus?
    @State var isNewGroupPromptPresented = false
    @State var newGroupName = ""
    /// Only for the drag & drop visual indication: there's no other state to track, the
    /// drop itself is handled entirely inside `.dropDestination`.
    @State var isDropTargeted = false

    var effectiveSelection: LibrarySelection {
        #if os(iOS)
        isFavoritesOnly ? .favorites : (iOSSourceSelection ?? selection)
        #else
        selection
        #endif
    }

    var accounts: [RemoteAccountEntity] { accountResults.items }

    func account(withID id: UUID) -> RemoteAccountEntity? {
        accounts.first { $0.id == id }
    }

    /// Title of a non-default selection, localized where it's ours; nil for "Tutti".
    var selectionTitle: String? {
        switch effectiveSelection {
        case .all: return nil
        case .favorites: return AppLocalization.localizedString("Preferiti", comment: "Favorites tab title")
        case .reading: return AppLocalization.localizedString("In lettura", comment: "Now reading library view")
        case .group(let title): return LibraryGrouping.displayTitle(title)
        case .source(nil): return "iCloud Drive"
        case .device: return AppLocalization.localizedString("Su questo dispositivo", comment: "Library source: comics kept on this device")
        case .protected: return AppLocalization.localizedString("Protetti", comment: "Library filter: protected comics")
        case .source(let id?): return account(withID: id)?.name ?? AppLocalization.localizedString("Account", comment: "Remote account fallback title")
        }
    }

    var libraryTitle: String {
        selectionTitle ?? "Chunky"
    }

    /// The account whose page is showing, when it's one with real folders (not OPDS feeds).
    var folderGroupableAccount: RemoteAccountEntity? {
        guard case .source(let id?) = effectiveSelection,
              let account = account(withID: id),
              // Cloud files are known by ID: their URL has no folder to group by.
              account.kind != .opds, account.kind.cloudProvider == nil
        else { return nil }
        return account
    }

    var isFolderGrouped: Bool {
        groupsRemoteByFolder && folderGroupableAccount != nil
    }

    func gridSections(for filtered: [ComicEntity]) -> [LibraryGrouping.Section] {
        if groupsRemoteByFolder, let account = folderGroupableAccount, let root = account.serverURL?.absoluteString {
            return LibrarySources.folderSections(for: filtered, rootAbsoluteString: root)
        }
        return LibraryGrouping.sections(for: filtered)
    }

    /// "Chunky" on the unfiltered library repeats what the "Libreria" tab already says —
    /// no real tvOS app (Apple TV app, Infuse, Netflix) re-announces its own name as a screen
    /// title on its home tab. Only worth a title row when it says something the tab bar
    /// doesn't: "Preferiti", or a series/group name.
    var tvOSLibraryTitle: String? {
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
    func titledContent(filtered: [ComicEntity]) -> some View {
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
}

#Preview {
    let controller = PersistenceController(inMemory: true)
    return NavigationStack {
        LibraryView()
    }
    .environment(\.managedObjectContext, controller.container.viewContext)
    .environmentObject(LibraryViewModel())
}
