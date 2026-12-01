import SwiftUI
import WidgetKit

/// "Continua a leggere": the comic being read, with its cover and how far along it is; the
/// medium and large sizes also list the other comics in progress. A tap opens the comic.
@main
struct ChunkyWidgets: WidgetBundle {
    var body: some Widget {
        ContinueReadingWidget()
    }
}

struct ReadingEntry: TimelineEntry {
    let date: Date
    let snapshot: ReadingSnapshot
}

struct ReadingProvider: TimelineProvider {
    func placeholder(in context: Context) -> ReadingEntry {
        ReadingEntry(date: Date(), snapshot: .preview)
    }

    func getSnapshot(in context: Context, completion: @escaping (ReadingEntry) -> Void) {
        let snapshot = ReadingSnapshot.load()
        completion(ReadingEntry(date: Date(), snapshot: context.isPreview && snapshot.items.isEmpty ? .preview : snapshot))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ReadingEntry>) -> Void) {
        // The app asks for a reload whenever the reading changes: no periodic refresh needed.
        completion(Timeline(entries: [ReadingEntry(date: Date(), snapshot: ReadingSnapshot.load())], policy: .never))
    }
}

struct ContinueReadingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "ContinueReading", provider: ReadingProvider()) { entry in
            ContinueReadingView(snapshot: entry.snapshot)
                .containerBackground(for: .widget) { Color(white: 0.1) }
        }
        .configurationDisplayName("Continua a leggere")
        .description("Il fumetto che stai leggendo, a un tocco.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct ContinueReadingView: View {
    @Environment(\.widgetFamily) private var family
    let snapshot: ReadingSnapshot

    var body: some View {
        if let first = snapshot.items.first {
            switch family {
            case .systemSmall:
                small(first)
            default:
                list(Array(snapshot.items.prefix(family == .systemLarge ? 4 : 2)))
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "books.vertical")
                    .font(.title)
                Text("Apri un fumetto in Chunky e lo ritrovi qui.")
                    .font(.footnote)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(.white.opacity(0.8))
        }
    }

    private func small(_ item: ReadingSnapshot.Item) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            cover(item)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Text(item.title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            ProgressView(value: item.progress)
                .tint(.white)
        }
        .widgetURL(item.openURL)
    }

    private func list(_ items: [ReadingSnapshot.Item]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Continua a leggere")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.7))
            ForEach(items) { item in
                Link(destination: item.openURL ?? URL(fileURLWithPath: "/")) {
                    HStack(spacing: 10) {
                        cover(item)
                            .frame(width: 44, height: 64)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            if let series = item.series, !series.isEmpty {
                                Text(series)
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.6))
                                    .lineLimit(1)
                            }
                            ProgressView(value: item.progress)
                                .tint(.white)
                            Text("Pagina \(item.page + 1) di \(max(item.pageCount, 1))")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.6))
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func cover(_ item: ReadingSnapshot.Item) -> some View {
        if let url = snapshot.coverURL(for: item), let image = UIImage(contentsOfFile: url.path) {
            Image(uiImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Color.white.opacity(0.12))
                .overlay(Image(systemName: "book.closed").foregroundStyle(.white.opacity(0.6)))
        }
    }
}

extension ReadingSnapshot {
    /// Shown in the widget gallery before anything has been read.
    static var preview: ReadingSnapshot {
        ReadingSnapshot(items: [
            Item(id: UUID().uuidString, title: "Dylan Dog 001", series: "Dylan Dog", page: 41, pageCount: 98,
                 lastOpened: Date(), coverFile: nil),
            Item(id: UUID().uuidString, title: "Tex 700", series: "Tex", page: 10, pageCount: 114,
                 lastOpened: Date(), coverFile: nil)
        ])
    }
}
