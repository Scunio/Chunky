import SwiftUI

#if os(iOS)
/// A comic's cover on the library's header cards: the placeholder for protected comics while
/// the session is locked, a neutral book while there is no image yet.
struct LibraryCardCover: View {
    @ObservedObject var comic: ComicEntity
    @ObservedObject private var protection = ProtectedComics.shared

    var body: some View {
        if protection.hidesContent(of: comic) {
            ProtectedCoverPlaceholder(isOpaque: true)
        } else if let image = CoverThumbnailCache.image(for: comic) {
            image.asSwiftUIImage
                .resizable()
                .scaledToFill()
        } else {
            Rectangle()
                .fill(Color.secondary.opacity(0.2))
                .overlay(Image(systemName: "book.closed").foregroundColor(.secondary))
        }
    }
}

/// The heading above a header card, like the library's section headings.
struct LibraryHeaderCardHeading: View {
    let title: LocalizedStringKey
    var showAllCount = 0
    var onShowAll: (() -> Void)?
    @ObservedObject private var theme = AppTheme.shared

    var body: some View {
        HStack {
            Text(title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(theme.text ?? .primary)
            Spacer()
            if showAllCount > 0, let onShowAll {
                Button("Vedi tutti", action: onShowAll)
                    .font(.subheadline)
                    .foregroundStyle(theme.accent ?? .accentColor)
            }
        }
    }
}

extension View {
    /// The material and cover tint every header card sits on.
    func libraryCardBackground(tint: Color?, cornerRadius: CGFloat = 20) -> some View {
        background(.thinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
            .background((tint ?? .clear).opacity(0.28), in: RoundedRectangle(cornerRadius: cornerRadius))
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius))
    }
}

extension ComicEntity {
    /// "Pagina 12 di 96", for the header cards.
    var pageProgressText: LocalizedStringKey {
        let count = max(Int(pageCount), 1)
        return "Pagina \(min(Int(lastReadPage) + 1, count)) di \(count)"
    }

    /// 0…1, the page on screen out of the total.
    var cardProgress: Double {
        let count = max(Int(pageCount), 1)
        return Double(min(Int(lastReadPage) + 1, count)) / Double(count)
    }
}
#endif
