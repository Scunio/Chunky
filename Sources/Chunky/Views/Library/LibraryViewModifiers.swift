import SwiftUI
import CoreData

/// Small modifiers the library applies, kept out of `LibraryView` so its modifier chain stays
/// within what the compiler can type-check.
struct NewGroupPromptModifier: ViewModifier {
    @Binding var isPresented: Bool
    @Binding var name: String
    let onCreate: (String) -> Void

    func body(content: Content) -> some View {
        content.alert("Nuovo gruppo", isPresented: $isPresented) {
            TextField("Nome gruppo", text: $name)
            Button("Annulla", role: .cancel) { name = "" }
            Button("Crea") {
                let trimmed = name.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty { onCreate(trimmed) }
                name = ""
            }
        }
    }
}

#if os(tvOS)
/// `.searchable` only when enabled — a modifier can't be applied conditionally inline
/// without changing the view's type on each branch.
struct TVSearchableModifier: ViewModifier {
    let isEnabled: Bool
    @Binding var text: String

    func body(content: Content) -> some View {
        if isEnabled {
            content.searchable(text: $text, prompt: "Cerca per titolo o serie")
        } else {
            content
        }
    }
}
#endif

#if os(iOS)
/// `LibraryView`'s part of `OpenReaderMemory`, in its own modifier so the library's long
/// modifier chain stays within what the compiler can type-check.
struct OpenReaderRestoration: ViewModifier {
    let selectedComic: ComicEntity?
    let isLibraryEmpty: Bool
    let restore: () -> Void
    let onReaderClosed: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: selectedComic) { _, comic in
                if comic == nil { onReaderClosed() }
            }
            // The library loads after the first frame, and a launch with "Blocca Chunky
            // all'apertura" waits for the unlock: try again on both.
            .onAppear(perform: restore)
            .onChange(of: isLibraryEmpty) { restore() }
            .onReceive(ParentalLock.shared.$isLocked.removeDuplicates().filter { !$0 }) { _ in restore() }
    }
}
#endif

#if os(iOS)
/// What the library's animations need from above: the namespace the covers zoom into the
/// reader through, and the haptic on delete. A modifier of its own to keep `body`'s chain
/// short enough for the compiler to type-check.
struct LibraryIOSAnimationSupport: ViewModifier {
    let zoomNamespace: Namespace.ID
    let deleteFeedbackTick: Int

    func body(content: Content) -> some View {
        content
            .environment(\.readerZoomNamespace, zoomNamespace)
            .sensoryFeedback(.success, trigger: deleteFeedbackTick)
    }
}
#endif
