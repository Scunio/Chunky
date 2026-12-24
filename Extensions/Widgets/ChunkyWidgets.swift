import SwiftUI
import WidgetKit

/// The widgets read `ReadingSnapshot`, which the app writes into the App Group: they never open
/// the library database. A tap on a comic opens it (`chunky://open?id=…`); elsewhere, the app.
@main
struct ChunkyWidgets: WidgetBundle {
    var body: some Widget {
        ContinueReadingWidget()
        ReadingStreakWidget()
        WeeklyActivityWidget()
        LibraryShelfWidget()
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
        let isEmpty = snapshot.items.isEmpty && snapshot.recent.isEmpty
        completion(ReadingEntry(date: Date(), snapshot: context.isPreview && isEmpty ? .preview : snapshot))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ReadingEntry>) -> Void) {
        // The app asks for a reload whenever the reading changes; the only other change is the
        // day rolling over (streak, week), so one more entry at midnight.
        let now = Date()
        let snapshot = ReadingSnapshot.load()
        var entries = [ReadingEntry(date: now, snapshot: snapshot)]
        let calendar = Calendar.current
        if let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) {
            entries.append(ReadingEntry(date: midnight, snapshot: snapshot))
        }
        completion(Timeline(entries: entries, policy: .never))
    }
}

/// Shared look: dark like the reader, white text, orange for the streak.
enum WidgetStyle {
    static let background = Color(white: 0.1)
    static let secondary = Color.white.opacity(0.65)
    static let streak = Color.orange
}

/// A comic's cover from the shared folder, or a neutral placeholder.
struct WidgetCover: View {
    let snapshot: ReadingSnapshot
    let item: ReadingSnapshot.Item
    var contentMode: ContentMode = .fit
    var cornerRadius: CGFloat = 4

    var body: some View {
        if let url = snapshot.coverURL(for: item), let image = UIImage(contentsOfFile: url.path) {
            Image(uiImage: image)
                .resizable()
                .aspectRatio(contentMode: contentMode)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.white.opacity(0.12))
                .overlay(Image(systemName: "book.closed").foregroundStyle(WidgetStyle.secondary))
        }
    }
}

/// A thin progress bar, drawn by hand: `ProgressView` doesn't take a height in widgets.
struct WidgetProgressBar: View {
    let value: Double
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.25))
                Capsule().fill(Color.white)
                    .frame(width: max(proxy.size.width * value, value > 0 ? height : 0))
                    .widgetAccentable()
            }
        }
        .frame(height: height)
    }
}

/// What a widget shows before anything is there to show.
struct WidgetEmptyState: View {
    let systemImage: String
    let text: LocalizedStringKey

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.title)
            Text(text)
                .font(.footnote)
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(WidgetStyle.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// What a Pro widget shows without Pro; a tap opens the app, like anywhere else on a widget.
struct WidgetProState: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryCircular:
            Image(systemName: "star.circle").font(.title2)
        case .accessoryRectangular, .accessoryInline:
            Label { Text(verbatim: "Chunky Pro") } icon: { Image(systemName: "star.circle") }
        default:
            VStack(spacing: 8) {
                Image(systemName: "star.circle")
                    .font(.title)
                Text(verbatim: "Chunky Pro")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text("Sblocca in Chunky")
                    .font(.footnote)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(WidgetStyle.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

extension ReadingSnapshot.Item {
    var percent: Int { Int((progress * 100).rounded()) }
}

extension ReadingSnapshot {
    /// Shown in the widget gallery before anything has been read.
    static var preview: ReadingSnapshot {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let pages = [12, 0, 30, 22, 8, 41, 18]
        let days = pages.enumerated().compactMap { index, count -> Day? in
            guard let date = calendar.date(byAdding: .day, value: index - 6, to: today) else { return nil }
            return Day(date: date, pages: count, seconds: count * 40)
        }
        let dylan = Item(id: UUID().uuidString, title: "Dylan Dog 001", series: "Dylan Dog", page: 41, pageCount: 98,
                         lastOpened: Date(), coverFile: nil)
        let tex = Item(id: UUID().uuidString, title: "Tex 700", series: "Tex", page: 10, pageCount: 114,
                       lastOpened: Date(), coverFile: nil)
        let next = Item(id: UUID().uuidString, title: "Martin Mystère 12", series: "Martin Mystère", page: 0, pageCount: 96,
                        lastOpened: Date(), coverFile: nil)
        return ReadingSnapshot(items: [dylan, tex], upNext: [next], recent: [next, dylan, tex], days: days, longestStreak: 9)
    }
}
