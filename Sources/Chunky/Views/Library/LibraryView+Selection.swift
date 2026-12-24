import CoreData
import SwiftUI

/// Bulk actions on the selected comics (status, group): split out of LibraryView.swift to keep
/// it under SwiftLint's file length limit.
extension LibraryView {
    /// Marks the selected comics as Unread/Reading/Finished by acting directly on
    /// `lastReadPage`, the only state the model already tracks (no need for a
    /// dedicated field).
    var statusMenu: some View {
        Menu {
            Picker("Stato", selection: statusBinding) {
                ForEach(ReadStatus.allCases) { status in
                    Text(status.label).tag(status)
                }
            }
        } label: {
            Image(systemName: "flag")
        }
    }

    /// Auto re-derives the series name from the title (same heuristic used at import time), otherwise
    /// an existing group is assigned or a new one is created.
    var groupMenu: some View {
        Menu {
            Picker("Gruppo", selection: groupBinding) {
                Text("Auto").tag(Self.autoGroupTag)
            }
            Button("Nuovo gruppo…") { isNewGroupPromptPresented = true }
            if !existingGroupNames.isEmpty {
                Picker("Gruppi esistenti", selection: groupBinding) {
                    ForEach(existingGroupNames, id: \.self) { name in
                        Text(name).tag(name)
                    }
                }
            }
        } label: {
            Image(systemName: "rectangle.stack")
        }
    }

    var selectedComics: [ComicEntity] {
        comics.filter { selectedIDs.contains($0.objectID) }
    }

    var statusBinding: Binding<ReadStatus> {
        Binding(
            get: {
                let statuses = Set(selectedComics.map(readStatus(for:)))
                // Mixed (or empty) selection: the picker shows "Reading" without applying anything.
                guard statuses.count == 1, let onlyStatus = statuses.first else { return .reading }
                return onlyStatus
            },
            set: applyStatus
        )
    }

    func applyStatus(_ status: ReadStatus) {
        for comic in selectedComics {
            status.apply(to: comic)
        }
        try? context.save()
        // Explicit status changes (e.g. "mark unread") must propagate cross-device too:
        // a reset nils `dateLastOpened`, and the push carries it as newer-than-anything.
        Task { @MainActor in
            RemoteProgressSync.requestPush(selectedComics)
            if status == .finished { TrackerSync.shared.comicsFinished(Array(selectedComics)) }
        }
    }

    static let autoGroupTag = "__auto__"

    var existingGroupNames: [String] {
        Set(comics.compactMap(\.seriesName))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var groupBinding: Binding<String> {
        Binding(
            get: {
                let names = Set(selectedComics.map { $0.seriesName ?? Self.autoGroupTag })
                guard names.count == 1, let onlyName = names.first else { return Self.autoGroupTag }
                return onlyName
            },
            set: { applyGroup($0 == Self.autoGroupTag ? nil : $0) }
        )
    }

    func applyGroup(_ name: String?) {
        for comic in selectedComics {
            comic.seriesName = name ?? LibraryViewModel.deriveSeriesName(fromFallbackTitle: comic.title ?? "")
        }
        try? context.save()
    }
}
