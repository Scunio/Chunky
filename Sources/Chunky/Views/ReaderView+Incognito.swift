import SwiftUI

/// The reader side of incognito reading (see `IncognitoReading`).
extension ReaderContentView {
    var recordingPolicy: ProgressRecordingPolicy {
        ProgressRecordingPolicy(isIncognito: isIncognito)
    }

    /// Records the page just turned to: the saved position, then the other devices and servers.
    /// Does nothing in incognito. The row itself must stay untouched, not just unsaved: any
    /// later `context.save()` would write it.
    func recordProgress(page newValue: Int, pageCount: Int) {
        guard recordingPolicy.savesProgress else { return }
        #if os(tvOS)
        // `currentPage` is the spread's *first* page: in double page the last spread
        // (n-2, n-1) never reached `pageCount - 1`, so `isFinished` stayed false and the
        // detail screen kept saying "In lettura" for a comic read to the end. Record the
        // last page actually on screen instead; restoring realigns to the spread start.
        let shownPage = pagination(pageCount: pageCount).showsSecondPage(from: newValue) ? newValue + 1 : newValue
        #else
        let shownPage = newValue
        #endif
        comic.lastReadPage = Int32(min(max(shownPage, 0), pageCount - 1))
        let now = Date()
        comic.dateLastOpened = now
        localProgress = (comic.lastReadPage, now)
        scheduleProgressSave(page: Int(comic.lastReadPage))
        guard recordingPolicy.pushesProgress else { return }
        // Cross-device progress for remote-library comics (no-op for local ones):
        // `Task { @MainActor in }` because `onChange` is a synchronous context.
        Task { @MainActor in
            RemoteProgressSync.requestPush(comic)
            // Komga and Kavita accounts also get the page on the server itself.
            KomgaProgressPush.requestPush(comic)
            KavitaProgressPush.requestPush(comic)
            JellyfinProgressPush.requestPush(comic)
        }
    }
}

/// The eye with a slash that says this comic's reading isn't being recorded.
struct IncognitoBadge: View {
    var body: some View {
        Image(systemName: "eye.slash")
            .accessibilityLabel(Text("Lettura in incognito"))
    }
}
