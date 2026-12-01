import SwiftUI
import WidgetKit

/// "Continua a leggere": the comic being read. Small: its cover edge to edge. Medium: the cover
/// with the details, and what's next. Large: the comics in progress and the next issues. On the
/// Lock Screen: a ring with the percentage, or a line with the page.
struct ContinueReadingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "ContinueReading", provider: ReadingProvider()) { entry in
            ContinueReadingView(snapshot: entry.snapshot)
        }
        .configurationDisplayName("Continua a leggere")
        .description("Il fumetto che stai leggendo, a un tocco.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge,
                            .accessoryCircular, .accessoryRectangular, .accessoryInline])
        .contentMarginsDisabled()
    }
}

struct ContinueReadingView: View {
    @Environment(\.widgetFamily) private var family
    let snapshot: ReadingSnapshot

    var body: some View {
        content
            .containerBackground(for: .widget) { background }
    }

    @ViewBuilder private var background: some View {
        switch family {
        case .accessoryCircular, .accessoryRectangular, .accessoryInline:
            AccessoryWidgetBackground()
        case .systemSmall:
            // The cover is the background: a blurred copy behind, where it doesn't fill.
            if let item = snapshot.items.first {
                ZStack {
                    WidgetStyle.background
                    WidgetCover(snapshot: snapshot, item: item, contentMode: .fill, cornerRadius: 0)
                }
            } else {
                WidgetStyle.background
            }
        default:
            WidgetStyle.background
        }
    }

    @ViewBuilder private var content: some View {
        if let first = snapshot.items.first {
            switch family {
            case .systemSmall: small(first)
            case .systemMedium: medium(first)
            case .systemLarge: large
            case .accessoryCircular: circular(first)
            case .accessoryRectangular: rectangular(first)
            case .accessoryInline: inline(first)
            default: small(first)
            }
        } else {
            switch family {
            case .accessoryCircular:
                Image(systemName: "book").font(.title2)
            case .accessoryRectangular, .accessoryInline:
                Label("Nessun fumetto in lettura", systemImage: "book")
            default:
                WidgetEmptyState(systemImage: "books.vertical", text: "Apri un fumetto in Chunky e lo ritrovi qui.")
                    .padding()
            }
        }
    }

    // MARK: Home Screen

    /// The cover fills the widget; title and progress on a dark fade at the bottom.
    private func small(_ item: ReadingSnapshot.Item) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Spacer(minLength: 0)
            Text(item.title)
                .font(.caption.weight(.semibold))
                .lineLimit(2)
            WidgetProgressBar(value: item.progress, height: 3)
            Text(verbatim: "\(item.percent)%")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(WidgetStyle.secondary)
        }
        .foregroundStyle(.white)
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(alignment: .bottom) {
            LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
                .frame(height: 90)
        }
        .widgetURL(item.openURL)
    }

    /// Cover on the left, details on the right; below them what to read next.
    private func medium(_ item: ReadingSnapshot.Item) -> some View {
        HStack(spacing: 14) {
            WidgetCover(snapshot: snapshot, item: item, contentMode: .fill, cornerRadius: 8)
                .frame(width: 90)
                .frame(maxHeight: .infinity)
                .clipped()
            VStack(alignment: .leading, spacing: 4) {
                Text("Continua a leggere")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(WidgetStyle.secondary)
                    .textCase(.uppercase)
                Text(item.title)
                    .font(.headline)
                    .lineLimit(2)
                if let series = item.series, !series.isEmpty {
                    Text(series)
                        .font(.caption)
                        .foregroundStyle(WidgetStyle.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 2)
                WidgetProgressBar(value: item.progress)
                Text("Pagina \(item.page + 1) di \(max(item.pageCount, 1))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(WidgetStyle.secondary)
                if let next = snapshot.upNext.first ?? snapshot.items.dropFirst().first {
                    Link(destination: next.openURL ?? URL(fileURLWithPath: "/")) {
                        HStack(spacing: 4) {
                            Text(snapshot.upNext.isEmpty ? LocalizedStringKey("In corso:") : LocalizedStringKey("Prossimo:"))
                                .foregroundStyle(WidgetStyle.secondary)
                            Text(next.title).lineLimit(1)
                        }
                        .font(.caption2.weight(.medium))
                        .padding(.top, 4)
                    }
                }
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .widgetURL(item.openURL)
    }

    /// The comics in progress, and the next issues if there's room.
    private var large: some View {
        let reading = Array(snapshot.items.prefix(snapshot.upNext.isEmpty ? 4 : 3))
        let next = Array(snapshot.upNext.prefix(4 - reading.count))
        return VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Continua a leggere")
            ForEach(reading) { row($0) }
            if !next.isEmpty {
                sectionTitle("Il prossimo della serie")
                ForEach(next) { row($0, isNext: true) }
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sectionTitle(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(WidgetStyle.secondary)
            .textCase(.uppercase)
    }

    private func row(_ item: ReadingSnapshot.Item, isNext: Bool = false) -> some View {
        Link(destination: item.openURL ?? URL(fileURLWithPath: "/")) {
            HStack(spacing: 10) {
                WidgetCover(snapshot: snapshot, item: item)
                    .frame(width: 40, height: 60)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if let series = item.series, !series.isEmpty {
                        Text(series)
                            .font(.caption)
                            .foregroundStyle(WidgetStyle.secondary)
                            .lineLimit(1)
                    }
                    if !isNext {
                        WidgetProgressBar(value: item.progress, height: 3)
                    }
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                if !isNext {
                    Text(verbatim: "\(item.percent)%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(WidgetStyle.secondary)
                        .frame(width: 40, alignment: .trailing)
                }
            }
        }
    }

    // MARK: Lock Screen

    private func circular(_ item: ReadingSnapshot.Item) -> some View {
        Gauge(value: item.progress) {
            Image(systemName: "book")
        } currentValueLabel: {
            Text(verbatim: "\(item.percent)")
        }
        .gaugeStyle(.accessoryCircular)
        .widgetURL(item.openURL)
    }

    private func rectangular(_ item: ReadingSnapshot.Item) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.title)
                .font(.headline)
                .widgetAccentable()
                .lineLimit(1)
            Text("Pagina \(item.page + 1) di \(max(item.pageCount, 1))")
                .font(.caption)
            ProgressView(value: item.progress)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .widgetURL(item.openURL)
    }

    private func inline(_ item: ReadingSnapshot.Item) -> some View {
        Label { Text(verbatim: "\(item.title) · \(item.percent)%") } icon: { Image(systemName: "book") }
            .widgetURL(item.openURL)
    }
}
