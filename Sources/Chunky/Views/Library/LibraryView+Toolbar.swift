import SwiftUI
import CoreData
import UniformTypeIdentifiers

/// The library's toolbar: leading/trailing items, the sources and filter menus, "recently added".
extension LibraryView {
    // MARK: - Toolbar

    @ViewBuilder
    var leadingToolbarContent: some View {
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
    var macOSToolbarContent: some ToolbarContent {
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
    func macSelect(_ comic: ComicEntity) {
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
    func macOpenSelection(in filtered: [ComicEntity]) -> Bool {
        let targets = filtered.filter { selectedIDs.contains($0.objectID) }
        guard !targets.isEmpty else { return false }
        // One reader window per comic: cap it so Return after ⌘A can't open dozens at once.
        targets.prefix(5).forEach { openComic($0) }
        return true
    }

    /// Delete key / Edit ▸ Delete: same confirmations as the context menu (one comic) and the
    /// toolbar trash (several).
    func macDeleteSelection(in filtered: [ComicEntity]) {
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
    var accountsLink: some View {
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
    var toolsMenu: some View {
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
    var addMenu: some View {
        LibraryAddMenu(
            onImportFiles: { importsFolder = false; isShowingFileImporter = true },
            onImportFolder: { importsFolder = true; isShowingFileImporter = true },
            onWebUpload: { librarySheet = .webUpload },
            onAddServer: { librarySheet = ServerLimitPolicy.canAdd($0, in: context) ? .addServer($0) : .pro }
        )
        .equatable()
    }
    #endif

    /// Sources and view options. On iPhone it also picks the source (no sidebar there); on Mac and
    /// iPad the sidebar does that, so only the options remain. Hidden when there are no remote
    /// accounts and nothing to choose.
    @ViewBuilder
    var sourcesMenu: some View {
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
    var sourcesMenuContent: some View {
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
        if displayMode == .grouped {
            Picker("Gruppi", selection: groupStyleBinding) {
                ForEach(LibraryGroupStyle.allCases) { style in
                    Label(style.label, systemImage: style.systemImage).tag(style)
                }
            }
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
    var isFilterActive: Bool {
        isFavoritesOnly || isDownloadedOnly || statusFilter != nil || iOSSourceSelection != nil
    }

    var filterMenu: some View {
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
    var showsProtectedFilter: Bool {
        #if os(iOS)
        protection.isUnlocked && comics.contains { protection.isProtected($0) }
        #else
        false
        #endif
    }

    /// Comics both in iCloud Drive and on this device: two sources to pick from, even with no account.
    var hasDeviceAndICloudComics: Bool {
        comics.contains(where: \.isStoredOnDevice)
            && comics.contains { $0.sourceAccountID == nil && !$0.isStoredOnDevice }
    }

    #if os(iOS)
    /// Only without the sidebar (iPhone, iPad in a narrow window): otherwise the sidebar picks the
    /// source (see `ContentView`) and a second picker here would fight it.
    var usesSourceMenuPicker: Bool {
        horizontalSizeClass != .regular
    }

    var iOSSourceBinding: Binding<LibrarySelection?> {
        Binding(
            get: { iOSSourceSelection },
            set: { newValue in
                iOSSourceSelection = newValue
                if newValue != nil { isFavoritesOnly = false }
            }
        )
    }
    #endif

    /// Always visible, even without new comics.
    var newComicsButton: some View {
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
}
