import SwiftUI

#if !os(tvOS)
/// "In lettura" on iPhone, iPad and Mac: a reading list in rows (see `ReadingList`) — next issue
/// suggestions, what's in progress by last read, and the comics left halfway in their own
/// section. A tap picks up where you stopped.
struct ReadingListView: View {
    /// Every comic in the library: the next issues come from all of them.
    let comics: [ComicEntity]
    let open: (ComicEntity) -> Void
    @ObservedObject private var theme = AppTheme.shared

    private var list: (upNext: [ComicEntity], active: [ComicEntity], stale: [ComicEntity]) {
        let result = ReadingList.build(comics.enumerated().map { index, comic in
            ReadingList.Item(
                id: index,
                title: comic.title ?? "",
                series: comic.seriesName,
                lastReadPage: Int(comic.lastReadPage),
                pageCount: Int(comic.pageCount),
                lastOpened: comic.dateLastOpened
            )
        })
        return (result.upNext.map { comics[$0] }, result.active.map { comics[$0] }, result.stale.map { comics[$0] })
    }

    var body: some View {
        let list = list
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                if list.upNext.isEmpty && list.active.isEmpty && list.stale.isEmpty {
                    ContentUnavailableView(
                        "Niente in lettura",
                        systemImage: "book",
                        description: Text("I fumetti che inizi compaiono qui, dal più recente.")
                    )
                    .padding(.top, 60)
                }
                section("PROSSIMO", list.upNext, isNext: true)
                section("IN CORSO", list.active)
                section("LASCIATI A METÀ", list.stale)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .accessibilityIdentifier("library.readingList")
    }

    @ViewBuilder
    private func section(_ title: LocalizedStringKey, _ items: [ComicEntity], isNext: Bool = false) -> some View {
        if !items.isEmpty {
            Text(title)
                .font(.subheadline.bold())
                .foregroundColor(theme.secondaryText)
                .padding(.top, 16)
            ForEach(items, id: \.objectID) { comic in
                ReadingListRow(comic: comic, isNext: isNext) { open(comic) }
            }
        }
    }
}

private struct ReadingListRow: View {
    @ObservedObject var comic: ComicEntity
    let isNext: Bool
    let onOpen: () -> Void
    @ObservedObject private var protection = ProtectedComics.shared
    @ObservedObject private var theme = AppTheme.shared

    private var pageCount: Int { max(Int(comic.pageCount), 1) }
    private var page: Int { min(Int(comic.lastReadPage) + 1, pageCount) }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 14) {
                cover
                    .aspectRatio(2/3, contentMode: .fill)
                    .frame(width: 52, height: 78)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 4) {
                    Text(comic.title ?? "")
                        .font(.headline)
                        .lineLimit(2)
                        .foregroundStyle(theme.text ?? .primary)
                    if let series = comic.seriesName, !series.isEmpty {
                        Text(series)
                            .font(.footnote)
                            .foregroundStyle(theme.secondaryText ?? .secondary)
                            .lineLimit(1)
                    }
                    if isNext {
                        Text("Il prossimo della serie")
                            .font(.footnote)
                            .foregroundStyle(theme.accent ?? .accentColor)
                    } else {
                        ProgressView(value: Double(page), total: Double(pageCount))
                            .tint(theme.accent ?? .accentColor)
                        HStack(spacing: 6) {
                            Text("Pagina \(page) di \(pageCount)")
                            if let opened = comic.dateLastOpened {
                                Text("·")
                                Text(opened, format: .relative(presentation: .named))
                            }
                        }
                        .font(.footnote)
                        .foregroundStyle(theme.secondaryText ?? .secondary)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: isNext ? "book" : "play.circle.fill")
                    .font(.title2)
                    .foregroundStyle(theme.accent ?? .accentColor)
                    .accessibilityHidden(true)
            }
            .padding(10)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(action: onOpen) { Label("Apri", systemImage: "book") }
            if !isNext {
                Button { set(.finished) } label: { Label("Segna come letto", systemImage: "checkmark.circle") }
                // Out of the list without pretending it was read.
                Button { set(.unread) } label: { Label("Togli da In lettura", systemImage: "minus.circle") }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func set(_ status: ReadStatus) {
        status.apply(to: comic)
        try? comic.managedObjectContext?.save()
        Task { @MainActor in RemoteProgressSync.requestPush(comic) }
    }

    @ViewBuilder
    private var cover: some View {
        if protection.hidesContent(of: comic) {
            ProtectedCoverPlaceholder(isOpaque: true)
        } else if let image = CoverThumbnailCache.image(for: comic) {
            image.asSwiftUIImage.resizable()
        } else {
            Color.secondary.opacity(0.2)
        }
    }
}
#endif
