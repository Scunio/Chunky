import SwiftUI
import CoreData
import UniformTypeIdentifiers

/// One section of the grid: its columns and spacing, its header and its cells.
extension LibraryView {
    var gridColumns: [GridItem] {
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
    var gridHorizontalPadding: CGFloat {
        #if os(tvOS)
        80
        #else
        16
        #endif
    }

    func sectionHeaderContent(title: String, comics: [ComicEntity], horizontalPadding: CGFloat? = nil) -> some View {
        HStack {
            #if !os(tvOS)
            Image(systemName: isGroupCollapsed(title) ? "chevron.right" : "chevron.down")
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
            #if !os(tvOS)
            if LibraryGrouping.isFullyRead(comics) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(theme.accent ?? .accentColor)
                    .accessibilityLabel(Text("Tutti letti"))
            }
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
    var tvOSSectionHeaderSpacing: CGFloat {
        #if os(tvOS)
        40
        #else
        8
        #endif
    }

    #if !os(tvOS)
    /// A series header's menu: linking the series to the online list.
    @ViewBuilder
    func trackerMenu(title: String, comics: [ComicEntity]) -> some View {
        if TrackerConfiguration.isAvailable, title != LibraryGrouping.ungroupedTitle,
           TrackerSync.shared.canLink(comics.map(TrackedComic.init)),
           let first = comics.first {
            Button {
                librarySheet = .trackerLink(TrackerLinkTarget(comic: TrackedComic(first)))
            } label: {
                Label("Collega ad AniList…", systemImage: "checklist")
            }
        }
    }
    #endif

    func sectionView(title: String, comics: [ComicEntity], names: [String], showsHeader: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: tvOSSectionHeaderSpacing) {
            #if os(tvOS)
            // No collapsible-section pattern on tvOS (a full-width focusable header bar
            // is jarring on a TV) — the header is just a static label, always expanded.
            if showsHeader {
                sectionHeaderContent(title: title, comics: comics)
            }
            #else
            Button {
                toggleGroup(title)
            } label: {
                groupHeaderLabel(title: title, comics: comics)
            }
            .buttonStyle(PlainButtonStyle())
            .contextMenu { trackerMenu(title: title, comics: comics) }
            #endif

            if !isGroupCollapsed(title) {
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
    var tvOSGridRowSpacing: CGFloat {
        #if os(tvOS)
        40
        #else
        coverSize.rowSpacing
        #endif
    }

    // `names` arriva già calcolato da `libraryGrid` (una volta per valutazione di `body`),
    // non ricalcolato qui dentro a ogni cella.
    func cell(for comic: ComicEntity, names: [String]) -> some View {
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
        .scaleEffect(vanishingIDs.contains(comic.objectID) ? 0.8 : 1)
        .opacity(vanishingIDs.contains(comic.objectID) ? 0 : 1)
        .transition(Self.cellTransition)
    }

    /// A cover leaving or arriving: shrinks and fades. tvOS only fades — a scale there fights
    /// the focus engine's own scaling of the focused card.
    static var cellTransition: AnyTransition {
        #if os(tvOS)
        .opacity
        #else
        .scale(scale: 0.8).combined(with: .opacity)
        #endif
    }

    // MARK: - Group style

    /// The style in use: always the grid on tvOS and in A–Z view, where there are no groups.
    var groupStyle: LibraryGroupStyle {
        #if os(tvOS)
        .grid
        #else
        displayMode == .grouped ? (LibraryGroupStyle(rawValue: groupStyleRaw) ?? .grid) : .grid
        #endif
    }

    /// In the grid style a group opens by default and `collapsedGroups` holds the closed ones;
    /// in the stack style it's the other way around.
    func isGroupCollapsed(_ title: String) -> Bool {
        groupStyle == .stack ? !collapsedGroups.contains(title) : collapsedGroups.contains(title)
    }

    func toggleGroup(_ title: String) {
        withAnimation {
            if collapsedGroups.contains(title) {
                collapsedGroups.remove(title)
            } else {
                collapsedGroups.insert(title)
            }
        }
    }

    #if !os(tvOS)
    /// What the header button shows: the stack when a stack group is closed, the usual
    /// header (with its chevron, to close it again) otherwise.
    @ViewBuilder
    func groupHeaderLabel(title: String, comics: [ComicEntity], horizontalPadding: CGFloat? = nil) -> some View {
        if groupStyle == .stack && isGroupCollapsed(title) {
            LibraryGroupStackView(title: title, comics: comics)
                .padding(.horizontal, horizontalPadding ?? gridHorizontalPadding)
        } else {
            sectionHeaderContent(title: title, comics: comics, horizontalPadding: horizontalPadding)
        }
    }
    #endif
}
