import SwiftUI

#if os(iOS)
/// "Compatta": one line with the comic being read, how far along, and a play button.
struct CompactReadingCard: View {
    @ObservedObject var comic: ComicEntity
    let onResume: () -> Void
    @ObservedObject private var theme = AppTheme.shared

    var body: some View {
        Button(action: onResume) {
            HStack(spacing: 12) {
                LibraryCardCover(comic: comic)
                    .frame(width: 34, height: 51)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text(comic.title ?? "")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .foregroundStyle(theme.text ?? .primary)
                    ProgressView(value: comic.cardProgress)
                        .tint(theme.accent ?? .accentColor)
                }
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(theme.accent ?? .accentColor)
                    .accessibilityHidden(true)
            }
            .padding(10)
            .libraryCardBackground(tint: CoverTint.color(for: comic), cornerRadius: 16)
        }
        .buttonStyle(.plain)
        .modifier(LibraryHeaderCardStyleMenu())
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text("Riprende la lettura"))
    }
}
#endif
