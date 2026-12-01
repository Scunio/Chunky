import CoreData

enum ReadStatus: CaseIterable, Identifiable {
    case unread
    case reading
    case finished

    var id: Self { self }

    var label: String {
        switch self {
        case .unread: AppLocalization.localizedString("Non letto", comment: "Reading status")
        case .reading: AppLocalization.localizedString("In lettura", comment: "Reading status")
        case .finished: AppLocalization.localizedString("Terminato", comment: "Reading status")
        }
    }

    /// Sets this status by acting directly on `lastReadPage`, the only state the model
    /// already tracks (no need for a dedicated field). Shared by the bulk-selection status
    /// menu and the per-comic context menu.
    func apply(to comic: ComicEntity) {
        switch self {
        case .unread:
            comic.lastReadPage = 0
            comic.dateLastOpened = nil
        case .reading:
            let count = comic.pageCount
            comic.lastReadPage = count > 1 ? min(max(comic.lastReadPage, 1), count - 2) : 0
            if comic.dateLastOpened == nil { comic.dateLastOpened = Date() }
        case .finished:
            comic.lastReadPage = max(comic.pageCount - 1, 0)
            if comic.dateLastOpened == nil { comic.dateLastOpened = Date() }
        }
    }
}

/// Back to page 1, keeping the comic "in lettura" (unlike `ReadStatus.unread`, which also
/// clears `dateLastOpened`). Bookmarks are untouched (they live in `Bookmarks`). The newer
/// `dateLastOpened` makes the restart win against older progress on other devices.
func restartComicFromBeginning(_ comic: ComicEntity, now: Date = Date()) {
    comic.lastReadPage = 0
    comic.dateLastOpened = now
    try? comic.managedObjectContext?.save()
}

func readStatus(for comic: ComicEntity) -> ReadStatus {
    if comic.lastReadPage <= 0 { return .unread }
    if comic.isFinished { return .finished }
    return .reading
}
