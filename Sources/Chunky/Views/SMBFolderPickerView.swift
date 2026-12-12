import SwiftUI

/// Walks the folders of an SMB share so the account's start folder can be picked instead of
/// typed. Reads with the connection details currently in the form (nothing is saved yet).
struct SMBFolderPickerView: View {
    let connection: SMBConnectionInfo
    /// Where to begin ("Manga/English", or empty for the share's root).
    let initialPath: String
    let onPick: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var path: [String] = []
    @State private var folders: [String] = []
    @State private var isLoading = false
    @State private var errorMessage: String?

    private var currentPath: String { path.joined(separator: "/") }

    var body: some View {
        #if os(tvOS)
        tvBody
        #else
        pickerBody
        #endif
    }

    #if os(tvOS)
    /// Remote-friendly: big card buttons instead of a toolbar, which tvOS lays out poorly.
    private var tvBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(verbatim: path.isEmpty ? connection.share : "\(connection.share)/\(currentPath)")
                    .font(.title3)
                    .foregroundColor(.secondary)
                HStack(spacing: 24) {
                    Button { onPick(currentPath); dismiss() } label: {
                        Text("Usa questa cartella").padding(.horizontal, 24).padding(.vertical, 14)
                    }
                    .buttonStyle(.card)
                    Button { dismiss() } label: {
                        Text("Annulla").padding(.horizontal, 24).padding(.vertical, 14)
                    }
                    .buttonStyle(.card)
                }
                if let errorMessage {
                    Text(errorMessage).foregroundColor(.red).font(.callout)
                }
                if !path.isEmpty {
                    Button { path.removeLast(); load() } label: {
                        Label("Cartella superiore", systemImage: "arrow.up")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 24).padding(.vertical, 14)
                    }
                    .buttonStyle(.card)
                }
                ForEach(folders, id: \.self) { name in
                    Button { path.append(name); load() } label: {
                        Label { Text(verbatim: name) } icon: { Image(systemName: "folder") }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 24).padding(.vertical, 14)
                    }
                    .buttonStyle(.card)
                }
                if isLoading {
                    ProgressView().frame(maxWidth: .infinity)
                } else if folders.isEmpty && errorMessage == nil {
                    Text("Nessuna sottocartella.").foregroundColor(.secondary)
                }
            }
            .padding(60)
        }
        // Opaque: a full-screen cover on tvOS is translucent, and the form behind showed through.
        .background(Color.black.ignoresSafeArea())
        .onAppear { start() }
    }
    #else
    private var pickerBody: some View {
        NavigationStack {
            List {
                // The whole path, wrapping: the title only has room for the folder's name.
                Text(verbatim: ([connection.share] + path).joined(separator: " / "))
                    .font(.footnote)
                    .foregroundColor(.secondary)
                if let errorMessage {
                    Text(errorMessage).foregroundColor(.red).font(.footnote)
                }
                if !path.isEmpty {
                    Button { path.removeLast(); load() } label: {
                        Label("Cartella superiore", systemImage: "arrow.up")
                    }
                }
                ForEach(folders, id: \.self) { name in
                    Button { path.append(name); load() } label: {
                        Label { Text(verbatim: name) } icon: { Image(systemName: "folder") }
                    }
                    .foregroundColor(.primary)
                }
                if isLoading {
                    ProgressView().frame(maxWidth: .infinity)
                } else if folders.isEmpty && errorMessage == nil {
                    Text("Nessuna sottocartella.").foregroundColor(.secondary)
                }
            }
            .navigationTitle(path.last ?? connection.share)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annulla") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    // Short on purpose: a longer label left the title no room and truncated it.
                    Button("Scegli") { onPick(currentPath); dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 420)
        #endif
        .onAppear { start() }
    }
    #endif

    private func start() {
        path = SMBStartFolder.normalized(initialPath).split(separator: "/").map(String.init)
        load()
    }

    private func load() {
        isLoading = true
        errorMessage = nil
        let target = currentPath
        Task {
            do {
                let names = try await SMBClient().listFolders(in: connection, path: target)
                await MainActor.run {
                    guard target == currentPath else { return }
                    folders = names
                    isLoading = false
                }
            } catch {
                await MainActor.run {
                    guard target == currentPath else { return }
                    folders = []
                    errorMessage = error.chunkyFriendlyDescription
                    isLoading = false
                }
            }
        }
    }
}
