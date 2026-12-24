import SwiftUI
import WidgetKit

/// "Giorni di lettura": the current streak of days with at least one page read.
struct ReadingStreakWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "ReadingStreak", provider: ReadingProvider()) { entry in
            ReadingStreakView(entry: entry)
        }
        .configurationDisplayName("Giorni di lettura")
        .description("Quanti giorni di fila hai letto.")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryInline])
    }
}

struct ReadingStreakView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ReadingEntry

    private var streak: Int { entry.snapshot.streak(today: entry.date) }
    private var readToday: Bool {
        entry.snapshot.week(endingOn: entry.date).last.map { $0.pages > 0 } ?? false
    }

    var body: some View {
        content
            .containerBackground(for: .widget) {
                if family == .systemSmall { WidgetStyle.background } else { AccessoryWidgetBackground() }
            }
    }

    @ViewBuilder private var content: some View {
        if entry.snapshot.isLocked(.streak) {
            WidgetProState()
        } else {
            streakContent
        }
    }

    @ViewBuilder private var streakContent: some View {
        switch family {
        case .accessoryCircular:
            VStack(spacing: 0) {
                Image(systemName: "flame.fill")
                    .font(.caption)
                    .widgetAccentable()
                Text(verbatim: "\(streak)")
                    .font(.title2.weight(.bold).monospacedDigit())
            }
        case .accessoryInline:
            Label(daysText(streak), systemImage: "flame.fill")
        default:
            small
        }
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: "flame.fill")
                .font(.title2)
                .foregroundStyle(streak > 0 ? WidgetStyle.streak : WidgetStyle.secondary)
                .widgetAccentable()
            Spacer(minLength: 0)
            Text(verbatim: "\(streak)")
                .font(.system(size: 44, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white)
                .minimumScaleFactor(0.6)
            Text(streak == 1 ? "giorno di fila" : "giorni di fila")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
            Text(readToday ? "Oggi hai già letto" : (streak > 0 ? "Leggi oggi per continuare" : "Leggi una pagina per iniziare"))
                .font(.caption2)
                .foregroundStyle(WidgetStyle.secondary)
                .lineLimit(2)
            weekDots
            if entry.snapshot.longestStreak > streak {
                Text("Record: \(entry.snapshot.longestStreak)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(WidgetStyle.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    /// The last 7 days: filled where something was read.
    private var weekDots: some View {
        HStack(spacing: 4) {
            ForEach(Array(entry.snapshot.week(endingOn: entry.date).enumerated()), id: \.offset) { _, day in
                Circle()
                    .fill(day.pages > 0 ? WidgetStyle.streak : Color.white.opacity(0.2))
                    .frame(width: 8, height: 8)
                    .widgetAccentable()
            }
        }
        .padding(.top, 2)
    }

    private func daysText(_ count: Int) -> String {
        count == 1
            ? String(localized: "1 giorno di fila")
            : String(localized: "\(count) giorni di fila")
    }
}

/// "Attività della settimana": pages read each of the last 7 days.
struct WeeklyActivityWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "WeeklyActivity", provider: ReadingProvider()) { entry in
            WeeklyActivityView(entry: entry)
                .containerBackground(for: .widget) { WidgetStyle.background }
        }
        .configurationDisplayName("Attività della settimana")
        .description("Le pagine lette negli ultimi sette giorni.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct WeeklyActivityView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ReadingEntry

    private var week: [ReadingSnapshot.Day] { entry.snapshot.week(endingOn: entry.date) }

    var body: some View {
        if entry.snapshot.isLocked(.weeklyActivity) {
            WidgetProState()
        } else {
            activity
        }
    }

    @ViewBuilder private var activity: some View {
        let week = week
        let pages = week.reduce(0) { $0 + $1.pages }
        let minutes = week.reduce(0) { $0 + $1.seconds } / 60
        if family == .systemMedium {
            HStack(alignment: .bottom, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    title
                    Spacer(minLength: 0)
                    figure("\(pages)", pages == 1 ? "pagina" : "pagine")
                    figure(durationText(minutes), "di lettura")
                    figure("\(entry.snapshot.streak(today: entry.date))", "giorni di fila", accent: WidgetStyle.streak)
                }
                bars(week)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                title
                figure("\(pages)", pages == 1 ? "pagina" : "pagine")
                bars(week)
            }
        }
    }

    private var title: some View {
        Text("Questa settimana")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(WidgetStyle.secondary)
            .textCase(.uppercase)
    }

    private func figure(_ value: String, _ label: LocalizedStringKey, accent: Color = .white) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
                .foregroundStyle(accent)
            Text(label)
                .font(.caption2)
                .foregroundStyle(WidgetStyle.secondary)
        }
    }

    /// One bar per day, today brightest. Measured once for the whole chart so the bars can't
    /// grow past the widget's margins.
    private func bars(_ week: [ReadingSnapshot.Day]) -> some View {
        let most = max(week.map(\.pages).max() ?? 0, 1)
        return GeometryReader { proxy in
            let labelHeight: CGFloat = 16
            let chartHeight = max(proxy.size.height - labelHeight - 4, 8)
            let barWidth = min(max((proxy.size.width - 6 * 6) / 7, 6), 16)
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(Array(week.enumerated()), id: \.offset) { index, day in
                    VStack(spacing: 4) {
                        Spacer(minLength: 0)
                        RoundedRectangle(cornerRadius: min(barWidth / 2, 4), style: .continuous)
                            .fill(index == week.count - 1 ? Color.white : Color.white.opacity(day.pages > 0 ? 0.55 : 0.2))
                            .frame(width: barWidth,
                                   height: day.pages > 0 ? max(chartHeight * Double(day.pages) / Double(most), 4) : 3)
                            .widgetAccentable()
                        Text(day.date, format: .dateTime.weekday(.narrow))
                            .font(.caption2)
                            .foregroundStyle(WidgetStyle.secondary)
                            .frame(height: labelHeight)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func durationText(_ minutes: Int) -> String {
        minutes < 60
            ? String(localized: "\(minutes) min")
            : String(localized: "\(minutes / 60) h \(minutes % 60) min")
    }
}
