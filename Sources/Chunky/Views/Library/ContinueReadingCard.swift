import SwiftUI

/// Card at the top of the library with the comic most recently opened and not yet finished:
/// cover, progress and pages left, one tap to pick up where you stopped.
struct ContinueReadingCard: View {
    @ObservedObject var comic: ComicEntity
    /// The other comics in progress: "Vedi tutti" opens the reading list when there are some.
    var otherCount = 0
    var onShowAll: (() -> Void)?
    let onResume: () -> Void
    @ObservedObject private var protection = ProtectedComics.shared
    @ObservedObject private var theme = AppTheme.shared

    /// The comic to feature: the most recently opened among those started and not finished.
    static func featured(in comics: [ComicEntity]) -> ComicEntity? {
        comics
            .filter { LibrarySources.isReading($0) && $0.pageCount > 0 }
            .max { ($0.dateLastOpened ?? .distantPast) < ($1.dateLastOpened ?? .distantPast) }
    }

    private var pageCount: Int { max(Int(comic.pageCount), 1) }
    private var currentPage: Int { min(Int(comic.lastReadPage) + 1, pageCount) }
    private var pagesLeft: Int { max(pageCount - currentPage, 0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // A section heading like the others in the library, "Vedi tutti" on its right.
            HStack {
                Text("Continua a leggere")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(theme.text ?? .primary)
                Spacer()
                if otherCount > 0, let onShowAll {
                    Button("Vedi tutti", action: onShowAll)
                        .font(.subheadline)
                        .foregroundStyle(theme.accent ?? .accentColor)
                }
            }
            card
        }
    }

    private var card: some View {
        Button(action: onResume) {
            HStack(spacing: 16) {
                cover
                    .aspectRatio(2/3, contentMode: .fill)
                    .frame(width: 78, height: 117)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .shadow(color: .black.opacity(0.18), radius: 6, y: 3)

                VStack(alignment: .leading, spacing: 6) {
                    Text(comic.title ?? "")
                        .font(.headline)
                        .lineLimit(2)
                        .foregroundStyle(theme.text ?? .primary)
                    ProgressView(value: Double(currentPage), total: Double(pageCount))
                        .tint(theme.accent ?? .accentColor)
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            Text("Pagina \(currentPage) di \(pageCount)")
                            Spacer(minLength: 8)
                            Text(pagesLeftText)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Pagina \(currentPage) di \(pageCount)")
                            Text(pagesLeftText)
                        }
                    }
                    .lineLimit(1)
                    .font(.footnote)
                    .foregroundStyle(theme.secondaryText ?? .secondary)
                }

                Image(systemName: "play.circle.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(theme.accent ?? .accentColor)
                    .accessibilityHidden(true)
            }
            .padding(14)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 20))
            // The cover's colour, faintly, behind the card (as the reader's controls).
            .background((CoverTint.color(for: comic) ?? .clear).opacity(0.28), in: RoundedRectangle(cornerRadius: 20))
            .contentShape(RoundedRectangle(cornerRadius: 20))
        }
        .buttonStyle(.plain)
        #if os(iOS)
        .modifier(LibraryHeaderCardStyleMenu())
        #endif
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text("Riprende la lettura"))
    }

    private var pagesLeftText: String {
        AppLocalization.plural(
            pagesLeft,
            singularKey: "%d pagina rimasta",
            pluralKey: "%d pagine rimaste",
            comment: "Pages left in the comic being read"
        )
    }

    @ViewBuilder
    private var cover: some View {
        if protection.hidesContent(of: comic) {
            ProtectedCoverPlaceholder(isOpaque: true)
        } else if let platformImage = CoverThumbnailCache.image(for: comic) {
            platformImage.asSwiftUIImage
                .resizable()
        } else {
            Rectangle()
                .fill(Color.secondary.opacity(0.2))
                .overlay(
                    Image(systemName: "book.closed")
                        .foregroundColor(.secondary)
                )
        }
    }
}
