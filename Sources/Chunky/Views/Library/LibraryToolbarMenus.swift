import CoreData
import SwiftUI

#if !os(tvOS)
/// The library's three toolbar menus (iPhone/iPad; the Mac uses the add menu): every way of
/// bringing comics in under "+", every filter under one icon, the rest under "⋯".
/// Split out of LibraryView.swift, which is near SwiftLint's file length limit.

/// Sheets opened from the library toolbar.
enum LibrarySheet: Identifiable {
    case webUpload
    case addServer(RemoteAccountKind)
    case downloads
    /// Past the free server limit.
    case pro
    /// From a series header's menu.
    case trackerLink(TrackerLinkTarget)

    var id: String {
        switch self {
        case .webUpload: "webUpload"
        case .addServer(let kind): "addServer-\(kind.rawValue)"
        case .downloads: "downloads"
        case .pro: "pro"
        case .trackerLink(let target): "trackerLink-\(target.key)"
        }
    }
}

/// "+": files, a browser on the same Wi-Fi, a folder of images, or a server to connect.
///
/// `Equatable`, and always equal: its entries never change, and each time the library
/// redraws it (an iCloud download, a cover arriving) the open menu jumps back to the top.
struct LibraryAddMenu: View, Equatable {
    static func == (lhs: LibraryAddMenu, rhs: LibraryAddMenu) -> Bool { true }

    let onImportFiles: () -> Void
    let onImportFolder: () -> Void
    let onWebUpload: () -> Void
    let onAddServer: (RemoteAccountKind) -> Void

    var body: some View {
        Menu {
            Section("Importa") {
                Button(action: onImportFiles) {
                    Label("Da File", systemImage: "folder")
                }
                Button(action: onWebUpload) {
                    Label("Da un computer (Wi-Fi)", systemImage: "globe")
                }
                Button(action: onImportFolder) {
                    Label("Da cartella di immagini", systemImage: "photo.stack")
                }
            }
            Section("Leggi senza copiare") {
                Button { onAddServer(.folder) } label: {
                    Label("Da chiavetta, scheda SD o cartella", systemImage: RemoteAccountKind.folder.systemImage)
                }
            }
            Section("Collega un server") {
                // The same names as everywhere else (`RemoteAccountKind.label`).
                ForEach(RemoteAccountKind.addOrder.filter { $0 != .folder }) { kind in
                    Button { onAddServer(kind) } label: {
                        Label(kind.addTitle, systemImage: kind.systemImage)
                    }
                }
            }
        } label: {
            Label("Aggiungi", systemImage: "plus")
        }
        .accessibilityIdentifier("library.addMenu")
    }
}

/// One icon for every filter, filled while any is on (as in Mail and Photos).
struct LibraryFilterMenu<Sources: View>: View {
    @Binding var favoritesOnly: Bool
    let showsFavorites: Bool
    @Binding var downloadedOnly: Bool
    let showsDownloaded: Bool
    @Binding var status: ReadStatus?
    let isActive: Bool
    let onClear: () -> Void
    @ViewBuilder var sources: () -> Sources

    var body: some View {
        Menu {
            sources()
            Section {
                Picker(selection: $status) {
                    Text("Tutti").tag(ReadStatus?.none)
                    ForEach(ReadStatus.allCases) { status in
                        Text(status.label).tag(ReadStatus?.some(status))
                    }
                } label: {
                    Label("Stato", systemImage: "flag")
                }
                .pickerStyle(.menu)
                if showsFavorites {
                    Toggle(isOn: $favoritesOnly) {
                        Label("Preferiti", systemImage: "star")
                    }
                }
                if showsDownloaded {
                    Toggle(isOn: $downloadedOnly) {
                        Label("Solo scaricati", systemImage: "arrow.down.circle")
                    }
                }
            }
            if isActive {
                Button(role: .destructive, action: onClear) {
                    Label("Rimuovi i filtri", systemImage: "xmark.circle")
                }
            }
        } label: {
            // Plain glyph like "+" and "⋯" beside it; a filled circle only while a filter is on.
            Label("Filtri", systemImage: isActive
                  ? "line.3.horizontal.decrease.circle.fill"
                  : "line.3.horizontal.decrease")
        }
        .accessibilityIdentifier("library.filterMenu")
    }
}

/// "⋯": select, how the library is laid out, servers and downloads.
struct LibraryMoreMenu: View {
    let onSelect: () -> Void
    @Binding var displayMode: LibraryDisplayMode
    @Binding var coverSize: LibraryCoverSize
    /// nil in A–Z view, where there are no groups to style.
    var groupStyle: Binding<LibraryGroupStyle>?
    let onServers: () -> Void
    let onDownloads: () -> Void
    @ObservedObject private var incognito = IncognitoReading.shared

    var body: some View {
        Menu {
            Button(action: onSelect) {
                Label("Seleziona", systemImage: "checkmark.circle")
            }
            Toggle(isOn: $incognito.isOn) {
                Label("Lettura in incognito", systemImage: "eye.slash")
            }
            Section("Vista") {
                Picker("Ordina", selection: $displayMode) {
                    Label("Per serie", systemImage: "rectangle.stack").tag(LibraryDisplayMode.grouped)
                    Label("A–Z", systemImage: "textformat").tag(LibraryDisplayMode.alphabetical)
                }
                .pickerStyle(.inline)
            }
            // A row of four icons, as in Photos: smallest to largest.
            Section("Copertine") {
                Picker("Copertine", selection: $coverSize) {
                    ForEach(LibraryCoverSize.allCases) { size in
                        Label(size.label, systemImage: size.systemImage).tag(size)
                    }
                }
                .pickerStyle(.palette)
            }
            if let groupStyle {
                Section("Gruppi") {
                    Picker("Gruppi", selection: groupStyle) {
                        ForEach(LibraryGroupStyle.allCases) { style in
                            Label(style.label, systemImage: style.systemImage).tag(style)
                        }
                    }
                    .pickerStyle(.inline)
                }
            }
            Section {
                Button(action: onServers) {
                    Label("Server e account", systemImage: "server.rack")
                }
                Button(action: onDownloads) {
                    Label("Download", systemImage: "arrow.down.circle")
                }
            }
        } label: {
            Label("Altro", systemImage: "ellipsis")
        }
        .accessibilityIdentifier("library.moreMenu")
    }
}

/// Shown in the toolbar only while something is downloading: one tap to the progress.
struct LibraryDownloadsIndicator: View {
    @ObservedObject var manager = DownloadManager.shared
    let onTap: () -> Void

    var body: some View {
        if !manager.activeDownloads.isEmpty {
            Button(action: onTap) {
                Label("Download in corso", systemImage: "arrow.down.circle.dotted")
                    .symbolEffect(.pulse)
            }
            .accessibilityValue(Text("\(manager.activeDownloads.count)"))
        }
    }
}

/// Turns a folder of page images into a CBZ and imports it (the "+" menu's third entry).
enum LibraryFolderImport {
    static func importFolder(_ folderURL: URL, viewModel: LibraryViewModel, context: NSManagedObjectContext,
                             onError: @escaping (String) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let comicURL = try FolderToComicConverter.makeComic(fromFolder: folderURL)
                DispatchQueue.main.async {
                    viewModel.importFiles(
                        [comicURL],
                        into: context,
                        cleaningTemporaryDirectories: [comicURL.deletingLastPathComponent()]
                    )
                }
            } catch {
                DispatchQueue.main.async { onError(AppLocalization.userFacingError(error)) }
            }
        }
    }
}

#endif
