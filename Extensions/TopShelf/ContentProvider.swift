import TVServices

/// Apple TV Top Shelf: with Chunky in the top row of the Home Screen, the comics being read
/// appear above it; selecting one opens it straight away.
final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent() async -> TVTopShelfContent? {
        let snapshot = ReadingSnapshot.load()
        guard !snapshot.items.isEmpty else { return nil }
        let items = snapshot.items.map { entry -> TVTopShelfSectionedItem in
            let item = TVTopShelfSectionedItem(identifier: entry.id)
            item.title = entry.title
            item.imageShape = .poster
            if let url = snapshot.coverURL(for: entry) {
                item.setImageURL(url, for: [.screenScale1x, .screenScale2x])
            }
            item.playbackProgress = entry.progress
            if let open = entry.openURL {
                item.displayAction = TVTopShelfAction(url: open)
                item.playAction = TVTopShelfAction(url: open)
            }
            return item
        }
        let section = TVTopShelfItemCollection(items: items)
        section.title = String(localized: "Continua a leggere")
        return TVTopShelfSectionedContent(sections: [section])
    }
}
