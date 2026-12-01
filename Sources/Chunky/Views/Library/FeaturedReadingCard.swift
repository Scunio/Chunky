import SwiftUI

#if os(iOS)
/// "In evidenza": the comic being read with a big cover, its progress and a clear way back in.
struct FeaturedReadingCard: View {
    @ObservedObject var comic: ComicEntity
    let onResume: () -> Void
    @ObservedObject private var theme = AppTheme.shared

    var body: some View {
        Button(action: onResume) {
            HStack(spacing: 18) {
                LibraryCardCover(comic: comic)
                    .frame(width: 124, height: 186)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .shadow(color: .black.opacity(0.25), radius: 8, y: 4)

                VStack(alignment: .leading, spacing: 8) {
                    Text(comic.title ?? "")
                        .font(.title3.weight(.bold))
                        .lineLimit(3)
                        .foregroundStyle(theme.text ?? .primary)
                    if let series = comic.seriesName, !series.isEmpty {
                        Text(series)
                            .font(.subheadline)
                            .foregroundStyle(theme.secondaryText ?? .secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    ProgressView(value: comic.cardProgress)
                        .tint(theme.accent ?? .accentColor)
                    Text(comic.pageProgressText)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(theme.secondaryText ?? .secondary)
                    Label("Continua", systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .foregroundStyle(.white)
                        .background(theme.accent ?? .accentColor, in: Capsule())
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(14)
            .libraryCardBackground(tint: CoverTint.color(for: comic), cornerRadius: 24)
        }
        .buttonStyle(.plain)
        .modifier(LibraryHeaderCardStyleMenu())
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text("Riprende la lettura"))
    }
}
#endif
