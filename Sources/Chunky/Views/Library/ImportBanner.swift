import SwiftUI

/// The dark box with a spinner and what the library is doing ("Importazione di 3 di 12…").
///
/// It only appears when the work lasts: the rebuild scan that runs at every launch and every
/// return to the foreground usually finishes in well under a second, and a box that flashes for
/// half a second says nothing and looks like a glitch. Once shown it stays up for a moment, so
/// it doesn't flicker out either. This is the banner's own timing: `isImporting` itself is
/// untouched, since the empty state and the iCloud screen read it too.
///
/// Explicit, non-inherited colors: the box is fixed dark, but `.foregroundColor(theme.text)` and
/// `.accentColor(theme.accent)` further up also apply to this overlay — with a theme with dark
/// text, the spinner and label ended up black on black and all that was left was an empty
/// rectangle with nothing written inside it.
struct ImportBanner: View {
    @ObservedObject var viewModel: LibraryViewModel
    @State private var isShown = false
    @State private var shownAt: Date?
    /// The last real status, kept for the moment the banner lingers after the work is done
    /// (by then `importStatus` is already nil).
    @State private var lastText = ""

    /// How long the work must last before the banner appears.
    private static let showDelay: Duration = .milliseconds(800)
    /// Once shown, at least this long.
    private static let minimumVisible: TimeInterval = 1

    var body: some View {
        Group {
            if isShown {
                HStack(spacing: 12) {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(.white)
                    Text(viewModel.importStatus ?? (lastText.isEmpty ? "Importazione…" : lastText))
                        .font(.callout)
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .background(Color(white: 0.15).opacity(0.92))
                .cornerRadius(12)
                .shadow(radius: 8)
                .accessibilityElement(children: .combine)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: isShown)
        .onChange(of: viewModel.importStatus) { _, status in
            if let status { lastText = status }
        }
        // A new task (and the cancellation of the old one) every time the state flips.
        .task(id: viewModel.isImporting) { await syncVisibility() }
    }

    private func syncVisibility() async {
        if viewModel.isImporting {
            guard !isShown else { return }
            try? await Task.sleep(for: Self.showDelay)
            guard !Task.isCancelled, viewModel.isImporting else { return }
            if let status = viewModel.importStatus { lastText = status }
            shownAt = Date()
            isShown = true
        } else if isShown {
            let remaining = Self.minimumVisible - Date().timeIntervalSince(shownAt ?? .distantPast)
            if remaining > 0 {
                try? await Task.sleep(for: .seconds(remaining))
            }
            guard !Task.isCancelled else { return }
            isShown = false
        }
    }
}
