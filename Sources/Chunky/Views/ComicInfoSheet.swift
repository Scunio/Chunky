import SwiftUI

/// Info sheet for the comic, reachable from the reader's "info" icon. Also hosts
/// actions (jump to page, favorites, reading direction): on this target, Menus with
/// interactive content have proven unreliable (see ToolsPanelView), so here we use a
/// real List instead.
struct ComicInfoSheet: View {
    @ObservedObject var comic: ComicEntity
    let loadedPageCount: Int?
    var onJumpToPage: (() -> Void)?
    var onToggleFavorite: (() -> Void)?
    var onToggleReadingDirection: (() -> Void)?
    /// tvOS overlay: closes the panel instead of `dismiss` (which would dismiss the whole reader).
    var onClose: (() -> Void)?
    /// "Proteggi con codice" / "Rimuovi protezione". Protecting the comic open in the reader
    /// doesn't send the reader back to its gate (see `ReaderView.isAdmitted`).
    var showsProtectionAction = true
    @ObservedObject private var protection = ProtectedComics.shared
    @State private var protectionRequest: ProtectionRequest?
    #if !os(tvOS)
    @ObservedObject private var trackers = TrackerSync.shared
    @State private var trackerTarget: TrackerLinkTarget?
    #endif
    @Environment(\.dismiss) private var dismiss
    @FocusState private var isCloseFocused: Bool
    @Environment(\.locale) private var locale

    private var dateFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.locale = locale
        return formatter
    }

    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    var body: some View {
        Group {
            platformBody
        }
        .protectionFlow($protectionRequest)
        #if !os(tvOS)
        .sheet(item: $trackerTarget) { TrackerLinkSheet(target: $0) }
        #endif
    }

    @ViewBuilder
    private var platformBody: some View {
        #if os(tvOS)
        TVPanel(title: "Info fumetto", horizontalInset: 48) {
            Button("Chiudi") { close() }
                .focused($isCloseFocused)
        } content: {
            listContent
        }
        // Without an explicit start the overlay opened with nothing focused (Menu then left the whole reader).
        .onAppear { isCloseFocused = true }
        .sheetSized()
        #else
        NavigationStack {
            listContent
                .navigationTitle("Info fumetto")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        SheetCloseButton { close() }
                    }
                }
        }
        .sheetSized()
        #endif
    }

    private var listContent: some View {
        List {
            Section {
                row("Titolo", comic.title ?? "")
                if let series = comic.seriesName, !series.isEmpty {
                    row("Serie", series)
                }
                row("Formato", comic.format.rawValue.uppercased())
                #if !os(tvOS)
                // Where the file is: tvOS has only one place, nothing to tell apart there.
                if comic.sourceAccountID == nil {
                    row("Posizione", comic.isStoredOnDevice
                        ? AppLocalization.localizedString("Su questo dispositivo", comment: "Comic location")
                        : AppLocalization.localizedString("iCloud Drive", comment: "Comic location"))
                }
                #endif
            }
            if onJumpToPage != nil || onToggleFavorite != nil || onToggleReadingDirection != nil || showsProtectionAction {
                Section {
                    if let onJumpToPage {
                        Button(action: {
                            close()
                            onJumpToPage()
                        }) {
                            actionLabel("Vai a pagina…", systemImage: "number")
                        }
                    }
                    if let onToggleFavorite {
                        Button(action: onToggleFavorite) {
                            actionLabel(
                                comic.isFavorite ? "Rimuovi dai preferiti" : "Aggiungi ai preferiti",
                                systemImage: comic.isFavorite ? "star.fill" : "star"
                            )
                        }
                    }
                    if let onToggleReadingDirection {
                        #if os(tvOS)
                        Button(action: onToggleReadingDirection) {
                            actionLabel(
                                comic.readingDirection == .rightToLeft ? "Lettura occidentale" : "Lettura manga",
                                systemImage: comic.readingDirection == .rightToLeft ? "arrow.right" : "arrow.left"
                            )
                        }
                        #else
                        // A switch that shows the state, like "Lettura manga" in the reader's
                        // ⋯ menu: the old button's label named the opposite of the current state.
                        Toggle(isOn: Binding(
                            get: { comic.readingDirection == .rightToLeft },
                            set: { _ in onToggleReadingDirection() }
                        )) {
                            actionLabel("Lettura manga", systemImage: "arrow.left")
                        }
                        #endif
                    }
                    if showsProtectionAction {
                        let isProtected = protection.isProtected(comic)
                        Button {
                            protectionRequest = ProtectionRequest(kind: isProtected ? .unprotect : .protect, comics: [comic])
                        } label: {
                            actionLabel(
                                isProtected ? "Rimuovi protezione" : "Proteggi con codice",
                                systemImage: isProtected ? "lock.open" : "lock"
                            )
                        }
                    }
                }
                .foregroundColor(.primary)
            }
            #if !os(tvOS)
            trackerSection
            #endif
            Section {
                let pageCount = loadedPageCount ?? Int(comic.pageCount)
                row("Pagine", "\(pageCount)")
                row("Pagina corrente", "\(min(Int(comic.lastReadPage) + 1, max(pageCount, 1)))")
                row("Progresso", "\(Int((comic.readingProgress * 100).rounded()))%")
            }
            Section {
                row("Aggiunto il", dateFormatter.string(from: comic.dateAdded ?? Date()))
                if let lastOpened = comic.dateLastOpened {
                    row("Ultima lettura", dateFormatter.string(from: lastOpened))
                }
            }
        }
    }

    #if !os(tvOS)
    /// Linking this comic's series to the online list, once an account is connected.
    @ViewBuilder
    private var trackerSection: some View {
        let tracked = TrackedComic(comic)
        if TrackerConfiguration.isAvailable, trackers.canLink([tracked]) {
            Section {
                Button {
                    trackerTarget = TrackerLinkTarget(comic: tracked)
                } label: {
                    actionLabel(trackers.link(for: tracked) == nil ? "Collega ad AniList…" : "Collegamento AniList…",
                                systemImage: "checklist")
                }
            }
            .foregroundColor(.primary)
        }
    }
    #endif

    /// tvOS renders `Label`'s icon and title with zero gap between them in list rows;
    /// an explicit layout keeps a readable spacing there while iOS/macOS keep the
    /// system label with its own metrics.
    /// `title` is an Italian source key, like `row`'s `label`: `Text(String)` would show it verbatim.
    private func actionLabel(_ title: String, systemImage: String) -> some View {
        #if os(tvOS)
        tvOSRowLabel(title, systemImage: systemImage)
        #else
        Label {
            Text(LocalizedStringKey(title))
        } icon: {
            Image(systemName: systemImage)
        }
        #endif
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(LocalizedStringKey(label))
                .foregroundColor(.secondary)
            Spacer()
            Text(value)
                .multilineTextAlignment(.trailing)
        }
    }
}

#Preview {
    let controller = PersistenceController(inMemory: true)
    let context = controller.container.viewContext
    let comic = ComicEntity.create(
        title: "Anteprima",
        relativePath: "preview.cbz",
        format: .cbz,
        in: context
    )
    return ComicInfoSheet(comic: comic, loadedPageCount: 24)
        .environment(\.managedObjectContext, context)
}
