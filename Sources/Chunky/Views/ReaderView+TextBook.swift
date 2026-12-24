import SwiftUI

extension ReaderContentView {
    /// The file opened turned out to be a text book: `ReaderView` swaps in its reader.
    func showTextBook(_ book: TextEPUBBook) {
        isLoadingComic = false
        #if os(tvOS)
        loadError = ComicReadError.textBookNotOnTV.localizedDescription
        #else
        onTextBook?(book)
        #endif
    }
}

#if !os(tvOS)
/// A text book without Chunky Pro: the purchase screen, not an error.
struct TextBookPurchaseView: View {
    let onClose: () -> Void

    var body: some View {
        NavigationStack {
            ProView().toolbarDoneButton(action: onClose)
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 480)
        #endif
        #if os(iOS)
        // Not reopened at the next launch: that would be the purchase screen at every start.
        .onAppear { OpenReaderMemory.forget() }
        #endif
    }
}
#endif
