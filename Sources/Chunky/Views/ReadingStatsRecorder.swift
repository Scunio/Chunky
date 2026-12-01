import SwiftUI

/// Feeds `ReadingStats` from the open reader: pages reached going forward, time between page
/// turns (long pauses excluded), and a comic read to the end in this session.
struct ReadingStatsRecorder: ViewModifier {
    @ObservedObject var comic: ComicEntity
    let currentPage: Int
    /// Pages one forward step shows (2 for a double-page spread).
    let pageStep: Int
    @Environment(\.scenePhase) private var scenePhase
    @State private var furthestPage: Int?
    @State private var wasFinishedWhenOpened: Bool?

    func body(content: Content) -> some View {
        content
            .onAppear {
                if wasFinishedWhenOpened == nil { wasFinishedWhenOpened = comic.isFinished }
                // The saved page is where reading resumes: moving there isn't reading.
                if furthestPage == nil { furthestPage = Int(comic.lastReadPage) }
                ReadingStats.shared.sessionStarted()
            }
            .onDisappear {
                ReadingStats.shared.sessionEnded()
                if wasFinishedWhenOpened == false, comic.isFinished {
                    ReadingStats.shared.comicFinished()
                    wasFinishedWhenOpened = true
                }
            }
            .onChange(of: currentPage) { _, newValue in
                guard let furthest = furthestPage, newValue > furthest else { return }
                // A jump with the slider reads one step, not the whole distance.
                let read = min(newValue - furthest, max(pageStep, 1))
                for _ in 0..<read { ReadingStats.shared.pageRead() }
                furthestPage = newValue
            }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active: ReadingStats.shared.sessionStarted()
                case .background: ReadingStats.shared.sessionEnded()
                default: break
                }
            }
    }
}
