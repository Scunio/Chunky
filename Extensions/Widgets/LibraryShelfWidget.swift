import SwiftUI
import WidgetKit

/// "Scaffale": the covers of the comics added last, side by side; a tap opens one.
struct LibraryShelfWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LibraryShelf", provider: ReadingProvider()) { entry in
            LibraryShelfView(snapshot: entry.snapshot)
                .containerBackground(for: .widget) { WidgetStyle.background }
        }
        .configurationDisplayName("Scaffale")
        .description("Gli ultimi fumetti aggiunti alla libreria.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

struct LibraryShelfView: View {
    @Environment(\.widgetFamily) private var family
    let snapshot: ReadingSnapshot

    var body: some View {
        if snapshot.isLocked(.shelf) {
            WidgetProState()
        } else {
            shelf
        }
    }

    @ViewBuilder private var shelf: some View {
        let perRow = 4
        let rows = family == .systemLarge ? 2 : 1
        let items = Array(snapshot.recent.prefix(perRow * rows))
        if items.isEmpty {
            WidgetEmptyState(systemImage: "books.vertical", text: "I fumetti che aggiungi compaiono qui.")
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("Aggiunti di recente")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(WidgetStyle.secondary)
                    .textCase(.uppercase)
                ForEach(0..<rows, id: \.self) { row in
                    let slice = Array(items.dropFirst(row * perRow).prefix(perRow))
                    HStack(spacing: 8) {
                        ForEach(0..<perRow, id: \.self) { column in
                            if column < slice.count {
                                cover(slice[column])
                            } else {
                                Color.clear
                            }
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
            }
        }
    }

    private func cover(_ item: ReadingSnapshot.Item) -> some View {
        Link(destination: item.openURL ?? URL(fileURLWithPath: "/")) {
            VStack(spacing: 3) {
                WidgetCover(snapshot: snapshot, item: item, contentMode: .fill, cornerRadius: 5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .overlay(alignment: .bottom) {
                        // Started comics show how far along they are.
                        if item.page > 0 {
                            WidgetProgressBar(value: item.progress, height: 3)
                                .padding(4)
                        }
                    }
            }
        }
    }
}
