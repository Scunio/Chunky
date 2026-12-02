import Charts
import SwiftUI

/// "Statistiche di lettura": the current streak first, then this week as a chart and the
/// all-time totals, added up across the user's devices, with a per-device breakdown when there is
/// more than one. Everything comes from `ReadingStats`.
#if !os(tvOS)
struct ReadingStatsView: View {
    @ObservedObject private var stats = ReadingStats.shared
    @State private var isConfirmingReset = false

    private var today: Date { Date() }

    var body: some View {
        Form {
            Section {
                streakHeader
            }

            Section(header: Text("Ultimi 7 giorni")) {
                weekChart
                    .frame(height: 160)
                    .padding(.vertical, 6)
                let week = stats.data.lastDays(7, endingOn: today)
                row("Pagine", value: "\(week.reduce(0) { $0 + $1.day.pages })")
                row("Tempo di lettura", value: Self.duration(week.reduce(0) { $0 + $1.day.seconds }))
            }

            Section(header: Text("Da sempre")) {
                row("Pagine lette", value: "\(stats.data.totalPages)")
                row("Fumetti finiti", value: "\(stats.data.totalFinished)")
                row("Tempo di lettura", value: Self.duration(stats.data.totalSeconds))
                row("Serie più lunga", value: AppLocalization.plural(
                    stats.data.longestStreak(), singularKey: "%d giorno", pluralKey: "%d giorni", comment: "Longest reading streak"
                ))
            }

            if !stats.otherDevices.isEmpty {
                Section(header: Text("Per dispositivo")) {
                    deviceRow(name: AppLocalization.localizedString("Questo dispositivo", comment: "Stats: this device"), data: stats.local)
                    ForEach(stats.otherDevices) { device in
                        deviceRow(name: device.name, data: device.data)
                    }
                }
            }

            Section(footer: Text("Le statistiche dei tuoi dispositivi si sommano tramite iCloud: nessun account da creare e nessun server nostro.")) {
                Button("Azzera le statistiche di questo dispositivo", role: .destructive) { isConfirmingReset = true }
                    .disabled(stats.local.days.isEmpty)
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .navigationTitle("Statistiche di lettura")
        .confirmationDialog("Azzerare le statistiche di questo dispositivo?", isPresented: $isConfirmingReset, titleVisibility: .visible) {
            Button("Azzera", role: .destructive) { stats.reset() }
            Button("Annulla", role: .cancel) {}
        } message: {
            Text("Le statistiche degli altri dispositivi non cambiano. I fumetti e i segni di lettura restano come sono.")
        }
    }

    private var streakHeader: some View {
        let streak = stats.data.streak(today: today)
        let readToday = stats.data.day(today).pages
        return HStack(spacing: 16) {
            ZStack {
                Circle()
                    .stroke(Color.orange.opacity(0.2), lineWidth: 10)
                Circle()
                    .trim(from: 0, to: min(Double(streak) / 7, 1))
                    .stroke(Color.orange, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: "flame.fill")
                    .font(.title2)
                    .foregroundStyle(.orange)
            }
            .frame(width: 64, height: 64)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(AppLocalization.plural(streak, singularKey: "%d giorno di fila", pluralKey: "%d giorni di fila", comment: "Current reading streak"))
                    .font(.title2.bold())
                Text(readToday > 0
                     ? AppLocalization.plural(readToday, singularKey: "Oggi: %d pagina", pluralKey: "Oggi: %d pagine", comment: "Pages read today")
                     : AppLocalization.localizedString("Leggi qualche pagina oggi per continuare la serie.", comment: "Streak hint"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private var weekChart: some View {
        let week = stats.data.lastDays(7, endingOn: today)
        return Chart(week, id: \.date) { entry in
            BarMark(
                x: .value("Giorno", entry.date, unit: .day),
                y: .value("Pagine", entry.day.pages)
            )
            .foregroundStyle(Calendar.current.isDateInToday(entry.date) ? Color.orange : Color.orange.opacity(0.45))
            .cornerRadius(4)
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .day)) { _ in
                AxisValueLabel(format: .dateTime.weekday(.abbreviated))
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { _ in
                AxisGridLine()
                AxisValueLabel()
            }
        }
        .accessibilityLabel(Text("Pagine lette negli ultimi 7 giorni"))
    }

    private func deviceRow(name: String, data: ReadingStatsData) -> some View {
        HStack {
            Text(name)
            Spacer()
            Text("\(data.totalPages) · \(Self.duration(data.totalSeconds))")
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    private func row(_ title: LocalizedStringKey, value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    /// "2 h 15 min", "40 min", "0 min".
    static func duration(_ seconds: Int) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute]
        formatter.unitsStyle = .abbreviated
        formatter.calendar?.locale = AppLanguage.current.locale
        return formatter.string(from: TimeInterval(seconds)) ?? "0 min"
    }
}
#endif
