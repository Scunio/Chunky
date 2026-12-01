import SwiftUI

#if os(iOS)
/// "Serie di giorni": how many days in a row you've read, and the pages of the last seven.
struct ReadingStreakCard: View {
    @ObservedObject private var stats = ReadingStats.shared
    @ObservedObject private var theme = AppTheme.shared

    private var streak: Int { stats.data.streak(today: Date()) }
    private var bars: [Double] { stats.data.weekBarFractions(endingOn: Date()) }
    private var weekPages: Int { stats.data.weekPages(endingOn: Date()).reduce(0, +) }

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 2) {
                Image(systemName: "flame.fill")
                    .font(.title2)
                    .foregroundStyle(streak > 0 ? Color.orange : Color.secondary)
                Text(verbatim: "\(streak)")
                    .font(.system(size: 44, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(theme.text ?? .primary)
                Text(streak == 1 ? "giorno di fila" : "giorni di fila")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(theme.secondaryText ?? .secondary)
            }
            VStack(alignment: .trailing, spacing: 6) {
                weekBars
                Text(AppLocalization.plural(
                    weekPages, singularKey: "%d pagina questa settimana", pluralKey: "%d pagine questa settimana",
                    comment: "Pages read in the last 7 days"
                ))
                .font(.footnote)
                .foregroundStyle(theme.secondaryText ?? .secondary)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(16)
        .libraryCardBackground(tint: .orange)
        .accessibilityElement(children: .combine)
    }

    private var weekBars: some View {
        let today = Calendar.current.startOfDay(for: Date())
        return HStack(alignment: .bottom, spacing: 6) {
            ForEach(Array(bars.enumerated()), id: \.offset) { index, fraction in
                VStack(spacing: 3) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(index == bars.count - 1 ? Color.orange : (theme.accent ?? .accentColor).opacity(fraction > 0 ? 0.8 : 0.2))
                        .frame(width: 14, height: fraction > 0 ? max(54 * fraction, 5) : 3)
                    if let day = Calendar.current.date(byAdding: .day, value: index - (bars.count - 1), to: today) {
                        Text(day, format: .dateTime.weekday(.narrow))
                            .font(.caption2)
                            .foregroundStyle(theme.secondaryText ?? .secondary)
                    }
                }
            }
        }
        .frame(height: 74, alignment: .bottom)
    }
}
#endif
