import SwiftUI
import UniformTypeIdentifiers

#if !os(tvOS)
/// Linking a folder (a USB drive, an SD card, any folder in Files) as a comic source: pick it,
/// name it, done. Its comics show up in the library and open where they are — nothing is
/// copied. See `FolderSource`.
struct FolderSourceAddView: View {
    var editing: RemoteAccountEntity?
    var onSaved: (() -> Void)?
    var onDeleted: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.managedObjectContext) private var context
    @State private var name = ""
    @State private var pickedFolder: URL?
    @State private var isPickerPresented = false
    @State private var errorMessage: String?
    @State private var isConfirmingDelete = false

    private var isAvailableHere: Bool {
        guard let id = editing?.id else { return true }
        return FolderSource.hasBookmark(accountID: id)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 8) {
                        Image(systemName: RemoteAccountKind.folder.systemImage)
                            .font(.system(size: 48))
                            .foregroundStyle(.tint)
                        Text(RemoteAccountKind.folder.label)
                            .font(.title2.bold())
                            .multilineTextAlignment(.center)
                        Text(RemoteAccountKind.folder.addSubtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 8, trailing: 16))
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                }

                if let errorMessage {
                    Section { Text(errorMessage).foregroundStyle(.red) }
                }

                Section {
                    Button {
                        isPickerPresented = true
                    } label: {
                        Label(pickedFolder?.lastPathComponent ?? (editing == nil ? AppLocalization.localizedString("Scegli la cartella…", comment: "Folder source picker button") : AppLocalization.localizedString("Scegli un'altra cartella…", comment: "Folder source picker button")),
                              systemImage: "folder")
                    }
                } footer: {
                    Text(editing != nil && !isAvailableHere
                         ? "Questa cartella è stata collegata su un altro dispositivo: sceglila di nuovo per leggerla qui."
                         : "I fumetti restano dove sono: Chunky li legge da lì e ricorda dove sei arrivato. Se scolleghi la chiavetta li ritrovi appena la ricolleghi.")
                }

                Section("Nome") {
                    TextField("Nome", text: $name)
                }

                if editing != nil {
                    Section {
                        Button("Elimina account", role: .destructive) { isConfirmingDelete = true }
                    }
                }
            }
            .navigationTitle(editing == nil ? "Nuova cartella" : "Modifica cartella")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #else
            .formStyle(.grouped)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annulla") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Salva", action: save)
                        .disabled(editing == nil ? pickedFolder == nil : name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .fileImporter(isPresented: $isPickerPresented, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let url):
                    pickedFolder = url
                    if name.trimmingCharacters(in: .whitespaces).isEmpty || name == editing?.name {
                        name = url.lastPathComponent
                    }
                case .failure(let error):
                    errorMessage = error.localizedDescription
                }
            }
            .alert("Eliminare questo account?", isPresented: $isConfirmingDelete) {
                Button("Elimina", role: .destructive, action: deleteAccount)
                Button("Annulla", role: .cancel) {}
            } message: {
                Text("I suoi fumetti spariscono dalla libreria. I file nella cartella non vengono toccati.")
            }
            .onAppear {
                if let editing { name = editing.name ?? "" }
                // A new link starts from the picker: it's the only thing to do here.
                if editing == nil, pickedFolder == nil { isPickerPresented = true }
            }
        }
        .sheetSized()
    }

    /// The folder's comics go with it (they were never copied, see `deleteOrphanPlaceholders`);
    /// the files in the folder itself are never touched.
    private func deleteAccount() {
        guard let account = editing else { return }
        ComicEntity.deleteOrphanPlaceholders(ofAccountID: account.stableID, in: context)
        if let id = account.id { FolderSource.removeBookmark(accountID: id) }
        context.delete(account)
        try? context.save()
        if let onSaved { onSaved() } else { dismiss() }
        onDeleted?()
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let account: RemoteAccountEntity
        if let editing {
            account = editing
        } else {
            let id = UUID()
            account = RemoteAccountEntity.create(
                kind: .folder,
                name: trimmed.isEmpty ? (pickedFolder?.lastPathComponent ?? "") : trimmed,
                serverURLString: FolderSource.rootSourceURL(accountID: id).absoluteString,
                username: nil,
                password: nil,
                in: context
            )
            // `create` makes its own id: the root URL must name the account's real one.
            if let realID = account.id {
                account.serverURLString = FolderSource.rootSourceURL(accountID: realID).absoluteString
            }
        }
        if !trimmed.isEmpty { account.name = trimmed }
        if let pickedFolder, let id = account.id {
            do {
                try FolderSource.saveBookmark(for: pickedFolder, accountID: id)
            } catch {
                errorMessage = error.localizedDescription
                if editing == nil { context.delete(account) }
                return
            }
        }
        do {
            try context.save()
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        let saved = account
        Task { @MainActor in
            await RemoteAccountScanner.scan(account: saved, context: context)
        }
        onSaved?()
        dismiss()
    }
}
#endif
