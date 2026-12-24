#if !os(tvOS)
import SwiftUI

/// The series being linked.
struct TrackerLinkTarget: Identifiable, Equatable {
    /// Where the link is stored.
    let key: String
    /// What the search starts from.
    let name: String
    let suggestedUnit: TrackerUnit

    var id: String { key }

    init(comic: TrackedComic) {
        key = comic.linkKey
        name = comic.series.flatMap { $0.isEmpty ? nil : $0 } ?? comic.title
        suggestedUnit = IssueNumber.parse(comic.title, series: comic.series).suggestedUnit
    }
}

/// Matches a series to its entry: the user searches and confirms, nothing is linked on its own.
struct TrackerLinkSheet: View {
    let target: TrackerLinkTarget
    @ObservedObject private var sync = TrackerSync.shared
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var results: [TrackerMedia]?
    @State private var chosen: TrackerMedia?
    @State private var unit: TrackerUnit
    @State private var isSearching = false
    @State private var errorMessage: LocalizedStringKey?

    init(target: TrackerLinkTarget) {
        self.target = target
        _text = State(initialValue: target.name)
        _unit = State(initialValue: target.suggestedUnit)
    }

    var body: some View {
        NavigationStack {
            Form {
                accountSection
                linkedSection
                if let chosen {
                    confirmationSection(chosen)
                } else if sync.isSignedIn {
                    searchSection
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle("AniList")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    SheetCloseButton { dismiss() }
                }
            }
        }
        .sheetSized()
        // The lock screen doesn't cover sheets: leave, like the other screens do.
        .onReceive(ParentalLock.shared.$isLocked.removeDuplicates().filter { $0 }) { _ in dismiss() }
    }

    @ViewBuilder
    private var accountSection: some View {
        if case .expired = sync.account {
            Section {
                Text("L'accesso è scaduto.")
                NavigationLink("Accedi di nuovo") { TrackerSettingsView() }
            }
        }
    }

    @ViewBuilder
    private var linkedSection: some View {
        if let link = sync.links.link(for: target.key, tracker: sync.service) {
            Section("Collegata a") {
                Text(link.title)
                Text(link.unit == .chapters ? "Conta i capitoli" : "Conta i volumi")
                    .foregroundStyle(.secondary)
                Button("Scollega", role: .destructive) { sync.setLink(nil, for: target.key) }
            }
        }
    }

    private var searchSection: some View {
        Section {
            TextField("Titolo della serie", text: $text)
                .autocorrectionDisabled()
                .onSubmit { search() }
            Button("Cerca") { search() }
                .disabled(isSearching || text.trimmingCharacters(in: .whitespaces).isEmpty)
            if isSearching {
                ProgressView()
            }
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.secondary)
            }
            if let results {
                if results.isEmpty {
                    Text("Nessun risultato.").foregroundStyle(.secondary)
                }
                ForEach(results) { media in
                    Button { chosen = media } label: { TrackerMediaRow(media: media) }
                        .buttonStyle(.plain)
                }
            }
        }
    }

    private func confirmationSection(_ media: TrackerMedia) -> some View {
        Section {
            TrackerMediaRow(media: media)
            Picker("Conta", selection: $unit) {
                Text("Capitoli").tag(TrackerUnit.chapters)
                Text("Volumi").tag(TrackerUnit.volumes)
            }
            Button("Collega") {
                sync.setLink(TrackerLink(mediaID: media.id, title: media.title, unit: unit), for: target.key)
                dismiss()
            }
            Button("Scegli un altro") { chosen = nil }
        } footer: {
            Text("I progressi vanno solo avanti, con il numero scritto nel titolo del fumetto.")
        }
    }

    private func search() {
        let query = text.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, !isSearching else { return }
        isSearching = true
        errorMessage = nil
        Task {
            defer { isSearching = false }
            do {
                results = try await sync.tracker.search(query)
            } catch TrackerError.expired {
                sync.markExpired()
            } catch TrackerError.rateLimited {
                errorMessage = "Troppe richieste: riprova tra un minuto."
            } catch {
                errorMessage = "Ricerca non riuscita. Riprova."
            }
        }
    }
}

private struct TrackerMediaRow: View {
    let media: TrackerMedia

    private var details: String {
        let formats = ["MANGA": "Manga", "NOVEL": "Light novel", "ONE_SHOT": "One-shot"]
        return [media.format.flatMap { formats[$0] }, media.year.map(String.init), media.alternativeTitle]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: media.coverURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Color.secondary.opacity(0.2)
            }
            .frame(width: 40, height: 58)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 2) {
                Text(media.title)
                Text(details)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}
#endif
