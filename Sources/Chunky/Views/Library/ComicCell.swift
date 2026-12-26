import SwiftUI
import CoreData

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

#if os(iOS)
/// The 2:3 cover at the top of a grid cell, without the title under it.
private struct CoverOnlyShape: Shape {
    func path(in rect: CGRect) -> Path {
        let cover = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: min(rect.height, rect.width * 1.5))
        return RoundedRectangle(cornerRadius: 8).path(in: cover)
    }
}
#endif

struct ComicCell: View {
    /// Restarting a comic rewrites its saved page: not offered in incognito.
    @ObservedObject private var incognito = IncognitoReading.shared
    /// Observed so the context menu follows the comic: "Segna come letto" stayed there
    /// after it had been marked read.
    @ObservedObject var comic: ComicEntity
    #if os(iOS)
    @Environment(\.readerZoomNamespace) private var zoomNamespace
    #endif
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
                #if os(iOS)
                .readerZoomSource(id: comic.objectID, in: zoomNamespace)
                #endif
                .overlay(selectionBadge, alignment: .topLeading)
                .contentShape(Rectangle())
                #if os(iOS)
                // Only the cover lifts: the title has no background of its own, and
                // lifted with it was printed across the cover underneath.
                .contentShape(.contextMenuPreview, CoverOnlyShape())
                #endif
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
        RemoteDownloadControl(comic: comic, isPendingDownload: isPendingDownload)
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
                if comic.lastReadPage > 0 && !incognito.isOn {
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
        Task { @MainActor in
            RemoteProgressSync.requestPush(comic)
            if status == .finished { TrackerSync.shared.comicsFinished([comic]) }
        }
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
                .transition(.scale(scale: 0.5).combined(with: .opacity))
                .animation(.snappy(duration: 0.2), value: isSelected)
        }
    }
}
