import CoreData
import SwiftUI

/// Adds or edits a Dropbox or OneDrive account: a sign-in instead of an address and a password.
/// Apart from `AddAccountView` because there's no password to edit here: the stored secret is a
/// token the clients renew on their own, which a form must never write back.
struct CloudAccountView: View {
    @Environment(\.managedObjectContext) private var context
    @Environment(\.dismiss) private var dismiss

    let provider: CloudProvider
    let editing: RemoteAccountEntity?
    var onSaved: (() -> Void)?
    var onDeleted: (() -> Void)?

    @State private var name: String
    @State private var autoScanEnabled: Bool
    @State private var smartFoldersEnabled: Bool
    /// Off by default: the scan downloads whole files.
    @State private var preCacheEnabled: Bool
    /// A sign-in made here, stored on "Salva".
    @State private var credential: CloudCredential?
    @State private var errorMessage: String?
    @State private var isWorking = false
    @State private var isConfirmingDelete = false
    /// A token is stored here already: read once, not on every redraw.
    @State private var hasStoredToken: Bool
    #if !os(tvOS)
    @State private var session = OAuthSession()
    #endif

    init(provider: CloudProvider,
         editing: RemoteAccountEntity? = nil,
         onSaved: (() -> Void)? = nil,
         onDeleted: (() -> Void)? = nil) {
        self.provider = provider
        self.editing = editing
        self.onSaved = onSaved
        self.onDeleted = onDeleted
        _hasStoredToken = State(initialValue: editing.map { KeychainStore.password(forAccount: $0.stableID) != nil } ?? false)
        _name = State(initialValue: editing?.name ?? "")
        _autoScanEnabled = State(initialValue: editing?.autoScanEnabled ?? true)
        _smartFoldersEnabled = State(initialValue: editing?.smartFoldersEnabled ?? true)
        _preCacheEnabled = State(initialValue: editing.map { $0.preCacheDetailsEnabled && $0.preCacheCoversEnabled } ?? false)
    }

    #if os(tvOS)
    /// No sign-in sheet here: an account that arrived through iCloud can only be removed.
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text(editing?.name ?? provider.name)
                .font(.largeTitle.bold())
            Text(CloudError.unavailableOnAppleTV(provider).localizedDescription)
                .foregroundColor(.secondary)
            if editing != nil {
                Button("Elimina account") { isConfirmingDelete = true }
                    .buttonStyle(.card)
                    .foregroundColor(.red)
            }
            Spacer()
        }
        .padding(.top, 24)
        .navigationTitle("")
        .alert("Eliminare questo account?", isPresented: $isConfirmingDelete) {
            deleteButtons
        } message: {
            deleteMessage
        }
    }
    #else
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 8) {
                        Image(systemName: provider.kind.systemImage)
                            .font(.system(size: 48))
                            .foregroundStyle(.tint)
                        Text(provider.name)
                            .font(.title2.bold())
                        Text(provider.kind.addSubtitle)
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
                    if let status {
                        Label(status, systemImage: "person.crop.circle")
                    }
                    Button(isSignedIn ? "Accedi di nuovo" : "Accedi", action: signIn)
                        .disabled(isWorking || CloudConfiguration.current.clientID(for: provider) == nil)
                } footer: {
                    Text("L'accesso avviene nella pagina del servizio. Chunky può solo leggere i tuoi file.")
                }

                Section("Nome") {
                    TextField("Nome account", text: $name)
                }

                Section(
                    header: Text("Automazione"),
                    footer: Text("Con il precaricamento attivo, ogni nuovo fumetto trovato viene scaricato subito per intero invece di aspettare che tu lo apra: non è possibile leggerne titolo e copertina senza scaricare il file completo, quindi su librerie grandi può consumare parecchia banda.")
                ) {
                    Toggle("Scansione automatica", isOn: $autoScanEnabled)
                    Toggle("Cartelle Smart", isOn: $smartFoldersEnabled)
                    Toggle("Precaricamento di dettagli e copertine", isOn: $preCacheEnabled)
                }

                if editing != nil {
                    Section {
                        Button("Elimina account", role: .destructive) { isConfirmingDelete = true }
                    }
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle(editing == nil ? "Nuovo account" : "Modifica account")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annulla") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Salva", action: save)
                        .disabled(isWorking || (editing == nil && credential == nil))
                }
            }
            .alert("Eliminare questo account?", isPresented: $isConfirmingDelete) {
                deleteButtons
            } message: {
                deleteMessage
            }
        }
        .sheetSized()
    }

    private var isSignedIn: Bool {
        credential != nil || hasStoredToken
    }

    private var status: String? {
        guard isSignedIn else { return nil }
        guard let userName = credential?.userName else {
            return AppLocalization.localizedString("Accesso effettuato", comment: "Cloud account signed in")
        }
        return AppLocalization.format("Collegato come %@", comment: "Signed-in account name",
                                      arguments: [userName as NSString])
    }

    private func signIn() {
        let pkce = PKCE()
        guard let clientID = CloudConfiguration.current.clientID(for: provider),
              let request = provider.signInRequest(clientID: clientID, pkce: pkce) else { return }
        isWorking = true
        errorMessage = nil
        Task {
            defer { isWorking = false }
            do {
                let parameters = try await session.authorize(request)
                let new = try await CloudSignIn.credential(provider: provider, clientID: clientID,
                                                           parameters: parameters, pkce: pkce)
                // The comics already listed carry that account's file IDs.
                if let known = editing?.username, !known.isEmpty, known != new.accountID {
                    errorMessage = AppLocalization.localizedString(
                        "È un altro account: accedi con quello già collegato, oppure elimina questo e aggiungine uno nuovo.",
                        comment: "Signed in again with a different cloud account"
                    )
                    return
                }
                credential = new
                if name.trimmingCharacters(in: .whitespaces).isEmpty { name = new.userName ?? provider.name }
            } catch OAuthError.cancelled {
                // Closed on purpose: nothing to say.
            } catch {
                // Never the callback or the answer itself: they hold the tokens.
                AppLog.log("\(provider.name): sign-in failed (\(type(of: error)))")
                errorMessage = AppLocalization.localizedString("Accesso non riuscito. Riprova.", comment: "Sign-in failed")
            }
        }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let account: RemoteAccountEntity
        if let editing {
            account = editing
            account.lastScanError = nil
        } else {
            guard let credential else { return }
            // Last check before creating; signing in again and editing are never gated.
            guard ServerLimitPolicy.canAdd(provider.kind, in: context) else {
                errorMessage = AppLocalization.format(
                    "Per collegare %@ serve Chunky Pro, nelle Impostazioni.",
                    comment: "Cloud accounts need Pro",
                    arguments: [provider.name as NSString]
                )
                return
            }
            account = RemoteAccountEntity.create(
                kind: provider.kind,
                name: trimmed,
                serverURLString: provider.rootURLString,
                username: credential.accountID,
                password: nil,
                preCacheDetailsEnabled: false,
                preCacheCoversEnabled: false,
                in: context
            )
        }
        if let credential {
            let report = KeychainStore.savePassword(credential.refreshToken, forAccount: account.stableID)
            guard report.ok else {
                if editing == nil { context.delete(account) }
                errorMessage = AppLocalization.format(
                    "Password non salvata (scrittura %d, lettura %d).",
                    comment: "Keychain password save failed",
                    arguments: [Int(report.writeStatus), Int(report.readStatus)]
                )
                return
            }
            RemoteAccountEntity.markConfiguredOnThisDevice(account.stableID)
        }
        account.name = trimmed.isEmpty ? provider.name : trimmed
        account.autoScanEnabled = autoScanEnabled
        account.smartFoldersEnabled = smartFoldersEnabled
        account.preCacheDetailsEnabled = preCacheEnabled
        account.preCacheCoversEnabled = preCacheEnabled
        try? context.save()
        if let onSaved { onSaved() } else { dismiss() }
    }
    #endif

    @ViewBuilder
    private var deleteButtons: some View {
        Button("Elimina", role: .destructive, action: deleteAccount)
        Button("Annulla", role: .cancel) {}
    }

    private var deleteMessage: Text {
        Text("Viene rimossa solo la connessione con le sue credenziali: i fumetti già scaricati restano in libreria, quelli mai scaricati spariscono dall'elenco.")
    }

    private func deleteAccount() {
        guard let account = editing else { return }
        ComicEntity.deleteOrphanPlaceholders(ofAccountID: account.stableID, in: context)
        KeychainStore.deletePassword(forAccount: account.stableID)
        RemoteProgressSync.clearSyncKeyOverride(forAccountID: account.stableID)
        context.delete(account)
        try? context.save()
        if let onSaved { onSaved() } else { dismiss() }
        onDeleted?()
    }
}
