import SwiftUI

#if !os(tvOS)
/// A collapsed group in the "Pila" style: up to three covers fanned out, with the group's
/// title, how many comics it holds and a checkmark when they're all read. The covers hide
/// themselves for protected comics (`ComicCoverView`).
struct LibraryGroupStackView: View {
    let title: String
    let comics: [ComicEntity]
    @ObservedObject private var theme = AppTheme.shared

    private static let coverWidth: CGFloat = 72

    /// The first covers of the group, the one to open on top.
    private var covers: [ComicEntity] { Array(comics.prefix(3)) }

    var body: some View {
        HStack(spacing: 18) {
            ZStack(alignment: .bottomLeading) {
                ForEach(Array(covers.enumerated().reversed()), id: \.element.objectID) { index, comic in
                    ComicCoverView(comic: comic)
                        .frame(width: Self.coverWidth, height: Self.coverWidth * 1.5)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                        .rotationEffect(.degrees(Double(index) * 4), anchor: .bottomLeading)
                        .offset(x: CGFloat(index) * 14, y: 0)
                }
            }
            .frame(width: Self.coverWidth + CGFloat(max(covers.count - 1, 0)) * 14 + 10,
                   height: Self.coverWidth * 1.5 + 10, alignment: .bottomLeading)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(displayTitle)
                        .font(.title3.weight(.semibold))
                        .lineLimit(2)
                        .foregroundColor(theme.text)
                    if LibraryGrouping.isFullyRead(comics) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(theme.accent ?? .accentColor)
                            .accessibilityLabel(Text("Tutti letti"))
                    }
                }
                Text(AppLocalization.plural(
                    comics.count,
                    singularKey: "%d fumetto",
                    pluralKey: "%d fumetti",
                    comment: "Comic count in a library section"
                ))
                .font(.footnote)
                .foregroundColor(theme.secondaryText)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundColor(theme.secondaryText)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text("Apre il gruppo"))
        .accessibilityIdentifier("library.groupStack")
    }

    private var displayTitle: String {
        LibraryGrouping.displayTitle(title).capitalized
    }
}
#endif
