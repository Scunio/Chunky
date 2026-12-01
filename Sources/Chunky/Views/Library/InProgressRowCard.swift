import SwiftUI

#if os(iOS)
/// "In corso": the comics in progress side by side, most recent first; a tap picks one up.
struct InProgressRowCard: View {
    let comics: [ComicEntity]
    let onOpen: (ComicEntity) -> Void
    @ObservedObject private var theme = AppTheme.shared

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 14) {
                ForEach(comics, id: \.objectID) { comic in
                    InProgressItem(comic: comic) { onOpen(comic) }
                }
            }
            .padding(.vertical, 2)
        }
        .scrollClipDisabled()
    }
}

private struct InProgressItem: View {
    @ObservedObject var comic: ComicEntity
    let onOpen: () -> Void
    @ObservedObject private var theme = AppTheme.shared

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 6) {
                LibraryCardCover(comic: comic)
                    .frame(width: 96, height: 144)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
                    .overlay(alignment: .bottom) {
                        ProgressView(value: comic.cardProgress)
                            .tint(.white)
                            .padding(6)
                    }
                Text(comic.title ?? "")
                    .font(.caption.weight(.semibold))
                    .lineLimit(2)
                    .frame(width: 96, alignment: .leading)
                    .foregroundStyle(theme.text ?? .primary)
            }
        }
        .buttonStyle(.plain)
        .modifier(LibraryHeaderCardStyleMenu())
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text("Riprende la lettura"))
    }
}
#endif
