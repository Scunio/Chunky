import SwiftUI
import CoreData
import UniformTypeIdentifiers

/// The grid itself: sections, the Mac flat grid, and the "recently added" rows.
extension LibraryView {
    /// Gap between whole sections (end of one section's grid, start of the next section's
    /// header) — same reasoning as `tvOSSectionHeaderSpacing`/`tvOSGridRowSpacing`: a focused
    /// card's `.card` scale needs real margin on every side, not just within one section.
    /// Confirmed on-device: at 8pt, the next section's header text ("ALTRI FUMETTI", its count)
    /// visually collided with the previous section's last row of card titles.
    var tvOSSectionGap: CGFloat {
        #if os(tvOS)
        56
        #else
        8
        #endif
    }

    /// Everything that swaps the whole set of covers at once (source, filter, view mode):
    /// the grid is replaced with a cross-fade instead of a hard cut. A new identity also
    /// brings the new grid back to the top.
    var gridIdentityKey: String {
        "\(effectiveSelection)|\(String(describing: statusFilter))|\(isDownloadedOnly)|\(displayMode)|\(groupStyleRaw)"
    }

    func libraryGrid(filtered: [ComicEntity]) -> some View {
        ZStack {
            libraryGridContent(filtered: filtered)
                .id(gridIdentityKey)
                .transition(.opacity)
        }
        .animation(Self.layoutAnimation, value: gridIdentityKey)
    }

    @ViewBuilder
    private func libraryGridContent(filtered: [ComicEntity]) -> some View {
        libraryGridBody(filtered: filtered)
    }

    private func libraryGridBody(filtered: [ComicEntity]) -> some View {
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
                   LibraryHeaderCard.isVisible(for: filtered, styleRaw: headerCardStyleRaw, isPro: pro.isPro) {
                    LibraryHeaderCard(
                        comics: filtered,
                        otherCount: LibrarySources.filter(Array(comics), selection: .reading, includeRemoteInAll: true).count - 1,
                        onOpen: { openComic($0) },
                        onShowAll: { iOSSourceSelection = .reading }
                    )
                    .padding(.horizontal, gridHorizontalPadding)
                    .transition(Self.bannerTransition)
                }
                // What came in during the last week, in its own row (it used to be a "Novità"
                // popover behind an envelope icon). Not when it would just repeat the whole
                // library below it.
                if effectiveSelection == .all, searchText.isEmpty, !isEditing,
                   !recentComics.isEmpty, recentComics.count < filtered.count {
                    recentRow(names: names)
                        .transition(Self.bannerTransition)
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
            // Edit mode, the top card going away (or changing) and "Nascondi" on the recent row
            // all add or remove a block above the grid: animated, the covers slide to their
            // new place instead of jumping.
            .animation(Self.layoutAnimation, value: isEditing)
            .animation(Self.layoutAnimation, value: headerCardStyleRaw)
            .animation(Self.layoutAnimation, value: newTrayClearedAtTimestamp)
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

    /// A block (top card, recent row) appearing above the grid.
    static var bannerTransition: AnyTransition {
        .opacity.combined(with: .scale(scale: 0.96, anchor: .top))
    }

    /// For layout changes that are not a comic coming or going.
    static var layoutAnimation: Animation? { SafeComicResults.changeAnimation }

    #if os(macOS)
    /// Griglia macOS come unico `LazyVGrid` con `Section` (gli header occupano tutta la
    /// larghezza da sé): niente `LazyVStack` di N griglie annidate. Stessi header
    /// comprimibili e stesse celle del percorso condiviso, solo un layout piatto che
    /// AppKit riesce a scrollare senza rimisurare tutto a ogni frame.
    func macOSFlatGrid(filtered: [ComicEntity], sections: [LibraryGrouping.Section], names: [String]) -> some View {
        ScrollView {
            LazyVGrid(columns: gridColumns, spacing: 20) {
                switch displayMode {
                case .grouped:
                    ForEach(sections) { section in
                        Section {
                            if !isGroupCollapsed(section.title) {
                                ForEach(section.comics) { comic in
                                    cell(for: comic, names: names)
                                }
                            }
                        } header: {
                            Button {
                                toggleGroup(section.title)
                            } label: {
                                // Senza inset proprio: l'header occupa già la larghezza del
                                // contenuto (dentro il padding della griglia) e il padding di
                                // default lo disallineerebbe dalle celle di 16pt.
                                groupHeaderLabel(title: section.title, comics: section.comics, horizontalPadding: 0)
                            }
                            .buttonStyle(PlainButtonStyle())
                            .contextMenu { trackerMenu(title: section.title, comics: section.comics) }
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
            .animation(Self.layoutAnimation, value: isEditing)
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
    static let tvOSRecentLimit = 10

    var showsTVRecentRow: Bool {
        effectiveSelection == .all && !isSearchTab && searchText.isEmpty && !recentComics.isEmpty
    }

    func recentComicsRow(names: [String]) -> some View {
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

    var markRecentAsSeenButton: some View {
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
    func recentRow(names: [String]) -> some View {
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
    var recentComics: [ComicEntity] {
        let cutoff = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? .distantPast
        let clearedAt = Date(timeIntervalSince1970: newTrayClearedAtTimestamp)
        let effectiveCutoff = max(cutoff, clearedAt)
        return comics
            .filter { ($0.dateAdded ?? .distantPast) > effectiveCutoff }
            .sorted { ($0.dateAdded ?? .distantPast) > ($1.dateAdded ?? .distantPast) }
    }
}
