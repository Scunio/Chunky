import SwiftUI
import CoreData

struct AddAccountView: View {
    @Environment(\.managedObjectContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    /// Set only when shown inline in tvOS's Account split view (`AccountsView.tvOSDetailContent`),
    /// where there's no sheet/push to dismiss — `save()` calls this instead of `dismiss()` there.
    var onSaved: (() -> Void)?

    @State private var kind: RemoteAccountKind
    @State private var name = ""
    @State private var serverURLString = ""
    @State private var username = ""
    @State private var password = ""
    @State private var validationError: String?
    /// Kavita checks the API key with the server before saving.
    @State private var isSaving = false
    @State private var saveTask: Task<Void, Never>?
    /// Conferma di eliminazione (solo modifica): azione distruttiva sempre con alert.
    @State private var isConfirmingDelete = false

    // SMB-only fields.
    @State private var smbHost = ""
    @State private var smbPort = "445"
    @State private var smbShare = ""
    @State private var smbStartFolder = ""
    @State private var isPickingStartFolder = false
    @State private var smbWorkgroup = ""
    @State private var smbResolvedAddressOverride = ""
    @StateObject private var discovery = SMBDiscoveryService()
    /// Preflight del permesso "Rete locale": se è indeciso fa comparire il
    /// prompt di sistema, se è negato guida al toggle nelle Impostazioni.
    @StateObject private var localNetwork = LocalNetworkPermission()
    @State private var speedTestResult: String?
    @State private var isRunningSpeedTest = false
    // Share discovery ("Sfoglia condivisioni"): lets the user pick a share from what the server
    // actually offers instead of typing its exact name blind.
    @State private var isBrowsingShares = false
    @State private var availableShares: [String] = []
    @State private var shareBrowseError: String?
    #if os(tvOS)
    @State private var isAdvancedExpanded = false
    #endif

    // Automation, available for every account kind (SMB, WebDAV, OPDS).
    @State private var autoScanEnabled = true
    @State private var smartFoldersEnabled = true
    @State private var preCacheDetailsEnabled = true
    @State private var preCacheCoversEnabled = true
    /// Manual pairing key for cross-device progress sync (empty = derived automatically).
    /// Staged here, persisted to UserDefaults on save (keyed by account UUID, no model
    /// migration) — see `RemoteProgressSync`.
    @State private var syncKeyOverride = ""

    /// Account esistente in modifica (`nil` = creazione). Best practice: un solo
    /// form per crea+modifica così validazione, test velocità e gestione Rete
    /// locale restano identici; il `kind` in modifica è bloccato (cambiare tipo
    /// orfanerebbe i campi specifici e va fatto con elimina+ricrea).
    private var editingAccount: RemoteAccountEntity?
    /// Chiamato dopo un'eliminazione riuscita perché il chiamante chiuda anche la
    /// vista sottostante (es. il browser aperto su quell'account): senza, si resta
    /// dentro un oggetto cancellato. La lista si aggiorna da sola via FetchRequest.
    var onDeleted: (() -> Void)?
    private var isEditing: Bool { editingAccount != nil }

    init(initialKind: RemoteAccountKind = .opds, onSaved: (() -> Void)? = nil) {
        _kind = State(initialValue: initialKind)
        self.editingAccount = nil
        self.onSaved = onSaved
    }

    /// Modalità modifica: pre-compila tutti i campi dall'account (password inclusa,
    /// letta dal Keychain). L'oggetto è sullo stesso main context della vista.
    init(editing account: RemoteAccountEntity, onSaved: (() -> Void)? = nil, onDeleted: (() -> Void)? = nil) {
        let kind = account.kind
        _kind = State(initialValue: kind)
        self.editingAccount = account
        self.onSaved = onSaved
        self.onDeleted = onDeleted
        _name = State(initialValue: account.name ?? "")
        _username = State(initialValue: account.username ?? "")
        // A cloud account's secret is a token `CloudAccountView` never shows or writes back.
        _password = State(initialValue: kind.cloudProvider == nil ? account.password ?? "" : "")
        _syncKeyOverride = State(initialValue: account.id.map(RemoteProgressSync.syncKeyOverride(forAccountID:)) ?? "")
        _autoScanEnabled = State(initialValue: account.autoScanEnabled)
        _smartFoldersEnabled = State(initialValue: account.smartFoldersEnabled)
        _preCacheDetailsEnabled = State(initialValue: account.preCacheDetailsEnabled)
        _preCacheCoversEnabled = State(initialValue: account.preCacheCoversEnabled)
        if kind == .smb {
            _serverURLString = State(initialValue: "")
            _smbHost = State(initialValue: account.serverURL?.host ?? "")
            _smbPort = State(initialValue: account.portNumber > 0 ? String(account.portNumber) : "445")
            _smbShare = State(initialValue: account.shareName ?? "")
            _smbStartFolder = State(initialValue: SMBStartFolder.folder(inRootURL: account.serverURL))
            _smbWorkgroup = State(initialValue: account.domainOrWorkgroup ?? "")
            _smbResolvedAddressOverride = State(initialValue: account.resolvedAddressOverride ?? "")
        } else {
            _serverURLString = State(initialValue: account.serverURLString ?? "")
            _smbHost = State(initialValue: "")
            _smbPort = State(initialValue: "445")
            _smbShare = State(initialValue: "")
            _smbWorkgroup = State(initialValue: "")
            _smbResolvedAddressOverride = State(initialValue: "")
        }
    }

    /// Nothing to save without an address (a host for SMB), or for Kavita without its key.
    private var canSave: Bool {
        let required = kind == .smb ? smbHost : serverURLString
        if kind == .kavita, password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        return !required.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSaving
    }

    /// What to type in "URL del server", per kind.
    private var serverURLHint: LocalizedStringKey {
        switch kind {
        case .opds: "L'indirizzo del catalogo OPDS, es. `http://192.168.1.10:8080/opds`"
        case .komga: "L'indirizzo del server Komga, es. `http://192.168.1.10:25600`. Accedi con l'e-mail e la password di Komga."
        case .jellyfin: "L'indirizzo del server Jellyfin, es. `http://192.168.1.10:8096`. Accedi con il tuo utente Jellyfin."
        case .kavita: "L'indirizzo del server Kavita, es. `http://192.168.1.10:5000`. La chiave API si trova in Kavita, nelle impostazioni del tuo utente."
        default: "L'indirizzo del server WebDAV, es. `https://miocloud.example.com/remote.php/dav/files/utente/`"
        }
    }

    @ViewBuilder
    var body: some View {
        if let provider = kind.cloudProvider {
            CloudAccountView(provider: provider, editing: editingAccount, onSaved: onSaved, onDeleted: onDeleted)
        } else {
            addressBody
        }
    }

    @ViewBuilder
    private var addressBody: some View {
        #if os(tvOS)
        mainBody
        #else
        if kind == .folder {
            FolderSourceAddView(editing: editingAccount, onSaved: onSaved, onDeleted: onDeleted)
        } else {
            mainBody
        }
        #endif
    }

    @ViewBuilder
    private var mainBody: some View {
        #if os(tvOS)
        tvOSForm
            .onChange(of: kind) { _, newKind in updateDiscovery(newKind) }
            .onChange(of: scenePhase) { _, newPhase in recheckOnForeground(newPhase) }
            .onAppear { updateDiscovery(kind) }
            .onDisappear { discovery.stop(); localNetwork.stop(); saveTask?.cancel() }
        #else
        NavigationStack {
            formContent
                .navigationTitle(isEditing ? "Modifica account" : "Nuovo account")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    #if os(iOS)
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Annulla") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Salva", action: save)
                            .disabled(!canSave)
                    }
                    #else
                    // Standard sheet placements: Cancel on the left with Esc, Save on the
                    // right as the default button with Return.
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Annulla") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Salva", action: save)
                            .disabled(isSaving)
                    }
                    #endif
                }
        }
        .sheetSized()
        .sheet(isPresented: $isPickingStartFolder) {
            SMBFolderPickerView(connection: formSMBConnection, initialPath: smbStartFolder) { smbStartFolder = $0 }
        }
        .onChange(of: kind) { _, newKind in updateDiscovery(newKind) }
        .onChange(of: scenePhase) { _, newPhase in recheckOnForeground(newPhase) }
        .onAppear { updateDiscovery(kind) }
        .onDisappear { discovery.stop(); localNetwork.stop(); saveTask?.cancel() }
        #endif
    }

    /// The connection described by the form as it is now, for probing the NAS before saving.
    private var formSMBConnection: SMBConnectionInfo {
        let host = smbHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let override = smbResolvedAddressOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let workgroup = smbWorkgroup.trimmingCharacters(in: .whitespacesAndNewlines)
        return SMBConnectionInfo(
            host: override.isEmpty ? host : override,
            port: Int32(smbPort.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 445,
            share: smbShare.trimmingCharacters(in: .whitespacesAndNewlines),
            domain: workgroup.isEmpty ? nil : workgroup,
            username: username.isEmpty ? nil : username,
            password: password.isEmpty ? nil : password
        )
    }

    /// Descriptor built from the live form fields (not the saved account): the sync-key
    /// preview below shows the key that *will* be used on save, including unsaved edits.
    /// Mirrors the resolution rules in `RemoteProgressSyncKey.descriptor(for:)` (override
    /// wins for SMB, https→443 default port); the authoritative key is always recomputed
    /// from the saved entity by `RemoteProgressSync.effectiveSyncKey(for:)`.
    private var formSyncDescriptor: RemoteProgressSyncKey.AccountDescriptor? {
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .smb:
            let trimmedOverride = smbResolvedAddressOverride.trimmingCharacters(in: .whitespacesAndNewlines)
            let host = (trimmedOverride.isEmpty ? smbHost : trimmedOverride)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let share = smbShare.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !host.isEmpty, !share.isEmpty else { return nil }
            return RemoteProgressSyncKey.AccountDescriptor(
                kind: .smb, host: host,
                port: Int32(smbPort.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 445,
                rootPath: share, username: trimmedUser.isEmpty ? nil : trimmedUser
            )
        case .folder, .dropbox, .onedrive:
            return nil
        case .webdav, .opds, .komga, .jellyfin, .kavita:
            // Kavita's user name comes from the server: unknown until the first save.
            if kind == .kavita && trimmedUser.isEmpty { return nil }
            guard let url = kind == .kavita ? KavitaClient.baseURL(from: serverURLString)
                : URL(string: serverURLString.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let host = url.host, !host.isEmpty
            else { return nil }
            let port = Int32(url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80))
            return RemoteProgressSyncKey.AccountDescriptor(
                kind: kind, host: host, port: port,
                rootPath: url.path, username: trimmedUser.isEmpty ? nil : trimmedUser
            )
        }
    }

    /// Effective sync key for the current form content (nil while host/share are still
    /// empty). Same function the engine uses, so preview and behavior can't diverge.
    private var previewSyncKey: String? {
        guard let descriptor = formSyncDescriptor else { return nil }
        return RemoteProgressSyncKey.effectiveAccountSyncKey(descriptor: descriptor, override: syncKeyOverride)
    }

    /// Both underlying flags always move together (see the comment on the "Pre-cache" toggle) —
    /// the model still stores them separately in case a future partial-read implementation makes
    /// them genuinely independent.
    private var precacheBinding: Binding<Bool> {
        Binding(
            get: { preCacheDetailsEnabled && preCacheCoversEnabled },
            set: {
                preCacheDetailsEnabled = $0
                preCacheCoversEnabled = $0
            }
        )
    }

    private func updateDiscovery(_ kind: RemoteAccountKind) {
        if kind == .smb {
            // Entrambi fanno operazioni di rete locale: il primo che parte fa
            // comparire il prompt di sistema se il permesso è ancora indeciso.
            discovery.start()
            localNetwork.check()
        } else {
            discovery.stop()
            localNetwork.stop()
        }
    }

    /// Blocco privacy CONFERMATO: solo il preflight `NWBrowser` con
    /// PolicyDenied (-65570) lo prova. Un EPERM SMB da solo è solo un sospetto
    /// (spesso credenziali/condivisione sbagliate): resta come errore sotto il
    /// campo interessato, mai come banner (TN3179).
    private var isBlockedBySystem: Bool {
        localNetwork.status == .denied
    }

    /// Rivaluta il permesso quando l'app torna in primo piano: se l'utente ha
    /// flippato il toggle nelle Impostazioni di sistema, lo stato cambia solo
    /// rifacendo il check — così non serve alcun bottone "Riprova".
    private func recheckOnForeground(_ phase: ScenePhase) {
        guard phase == .active, kind == .smb, localNetwork.status == .denied else { return }
        localNetwork.stop()
        discovery.start()
        localNetwork.check()
    }

    /// Banner mostrato SOLO a blocco privacy confermato dal preflight
    /// (PolicyDenied). Solo testo con il percorso manuale: il deep-link alle
    /// Impostazioni apre la pagina vuota dell'app (il toggle sta sotto
    /// Privacy e sicurezza, non raggiungibile via API), quindi il bottone
    /// portava in un vicolo cieco. Niente "Riprova": al ritorno in app il
    /// check riparte da solo via `recheckOnForeground`.
    private var localNetworkHelpSection: some View {
        Section(header: Text("Serve l'accesso alla rete locale")) {
            Text("Chunky è bloccato dalle Impostazioni di sistema: senza questo permesso non raggiungiamo il NAS. Non serve reinserire nulla, basta attivarlo e tornare qui.")
                .font(.footnote)
            #if os(tvOS)
            Text("Percorso: Impostazioni → App → Chunky → \"Rete locale\".")
                .font(.footnote)
                .foregroundColor(.secondary)
            #elseif os(iOS)
            Text("Percorso: Impostazioni → Privacy e sicurezza → Rete locale → Chunky.")
                .font(.footnote)
                .foregroundColor(.secondary)
            #elseif os(macOS)
            Text("Percorso: Impostazioni di Sistema → Privacy e sicurezza → Rete locale → Chunky.")
                .font(.footnote)
                .foregroundColor(.secondary)
            #endif
        }
    }

    /// iOS/macOS only — tvOS has its own `tvOSFormContent` (see below).
    #if !os(tvOS)
    @ViewBuilder
    private var credentialsSection: some View {
        Section(
            header: Text(kind == .smb ? "2. Credenziali" : [.komga, .jellyfin, .kavita].contains(kind) ? "Credenziali" : "Credenziali (opzionali)"),
            footer: Group {
                if kind == .smb { Text("Quasi tutti i NAS richiedono nome utente e password: senza, il server nega l'accesso. La password non si può rileggere, ma resta salvata nel portachiavi.") }
            }
        ) {
            if kind == .kavita {
                SecureField("Chiave API", text: $password)
            } else {
                // Komga signs in with an e-mail address.
                TextField(kind == .komga ? "E-mail" : "Nome utente", text: $username)
                    #if os(iOS)
                    .keyboardType(kind == .komga ? .emailAddress : .default)
                    #endif
                    #if os(iOS)
                    .autocapitalization(.none)
                    #endif
                    .disableAutocorrection(true)
                SecureField("Password", text: $password)
            }
        }
    }

    private var formContent: some View {
        Form {
            // No type tabs: the type is picked first, with a button ("+" in the library,
            // "Aggiungi account" in Servers & accounts), and the form asks only for its details.
            // A heading, not a row: as a white row it looked like a button that did nothing.
            Section {
                VStack(spacing: 8) {
                    Image(systemName: kind.systemImage)
                        .font(.system(size: 48))
                        .foregroundStyle(.tint)
                    Text(kind.label)
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)
                    Text(kind.addSubtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 8, trailing: 16))
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
            } footer: {
                if isEditing { Text("Il tipo non si può cambiare in modifica: per passare a un altro tipo elimina e ricrea l'account.") }
            }

            // Errore in alto, non in fondo: dopo un Salva fallito deve vedersi
            // senza scorrere tutto il form.
            if let validationError {
                Section {
                    Text(validationError)
                        .foregroundColor(.red)
                        .font(.footnote)
                }
            }

            Section(header: Text("Nome")) {
                TextField("Nome account", text: $name)
            }

            if kind == .smb {
                if !discovery.servers.isEmpty {
                    Section(header: Text("Trovati in rete")) {
                        ForEach(discovery.servers) { server in
                            Button(action: { applyDiscovered(server) }) {
                                Label(server.name, systemImage: RemoteAccountKind.smb.systemImage)
                            }
                            .foregroundColor(.primary)
                        }
                    }
                }

                if isBlockedBySystem {
                    localNetworkHelpSection
                }

                Section(
                    header: Text("1. Server NAS"),
                    footer: Text("Scegli il NAS se compare sopra, altrimenti scrivi l'indirizzo a mano (es. 192.168.1.10). Alla prima ricerca il sistema chiede l'accesso alla \"Rete locale\": scegli Consenti, altrimenti Chunky non può raggiungere il NAS.")
                ) {
                    TextField("Indirizzo", text: $smbHost)
                        #if os(iOS)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                        #endif
                        .disableAutocorrection(true)
                }

                credentialsSection

                Section(
                    header: Text("3. Condivisione"),
                    footer: Text("Non serve indovinare il nome: premi il pulsante con le credenziali compilate e scegli dall'elenco reale del NAS.")
                ) {
                    TextField("Condivisione", text: $smbShare)
                        #if os(iOS)
                        .autocapitalization(.none)
                        #endif
                        .disableAutocorrection(true)
                    TextField("Cartella iniziale (facoltativa)", text: $smbStartFolder)
                        #if os(iOS)
                        .autocapitalization(.none)
                        #endif
                        .disableAutocorrection(true)
                    Button { isPickingStartFolder = true } label: {
                        Label("Sfoglia cartelle", systemImage: "folder")
                    }
                    .disabled(smbHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || smbShare.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button(action: browseShares) {
                        Label(isBrowsingShares ? "Ricerca in corso..." : "Sfoglia condivisioni", systemImage: "magnifyingglass")
                    }
                        .disabled(isBrowsingShares || smbHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if let shareBrowseError {
                        Text(shareBrowseError)
                            .font(.footnote)
                            .foregroundColor(.red)
                    }
                }

                if !availableShares.isEmpty {
                    Section(header: Text("Condivisioni trovate")) {
                        ForEach(availableShares, id: \.self) { share in
                            Button(action: { smbShare = share }) {
                                Text(share)
                            }
                            .foregroundColor(.primary)
                        }
                    }
                }

            } else {
                Section(
                    header: Text("Server"),
                    footer: Text(serverURLHint)
                ) {
                    TextField("URL del server", text: $serverURLString)
                        #if os(iOS)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                        #endif
                        .disableAutocorrection(true)
                }
            }

            if kind != .smb {
                credentialsSection
            }

            // Dopo le credenziali: "Sfoglia condivisioni" le usa, quindi le
            // Avanzate stanno qui e non prima della condivisione.
            if kind == .smb {
                advancedSMBSection
            }

            Section(
                header: Text("Automazione"),
                footer: Text("Con il precaricamento attivo, ogni nuovo fumetto trovato viene scaricato subito per intero invece di aspettare che tu lo apra: non è possibile leggerne titolo e copertina senza scaricare il file completo, quindi su librerie grandi può consumare parecchia banda.")
            ) {
                Toggle("Scansione automatica", isOn: $autoScanEnabled)
                Toggle("Cartelle Smart", isOn: $smartFoldersEnabled)
                // Un solo controllo, non due: non esiste un modo per scaricare solo i dettagli
                // (ComicInfo.xml) senza anche il resto del file, quindi "dettagli" e
                // "illustrazioni" finiscono per fare esattamente la stessa cosa — vedi
                // RemoteAccountScanner.registerPlaceholder.
                Toggle("Precaricamento di dettagli e copertine", isOn: precacheBinding)
            }

            Section(
                header: Text("Sincronizzazione progressi"),
                footer: Text("Lascia vuoto per la chiave automatica. Se lo stesso share è configurato diversamente sugli altri dispositivi (es. IP su uno, nome .local sull'altro), scrivi qui la stessa parola su tutti e i progressi verranno abbinati. La struttura delle cartelle dentro lo share deve comunque coincidere.")
            ) {
                TextField("Chiave di abbinamento (opzionale)", text: $syncKeyOverride)
                    #if os(iOS)
                    .autocapitalization(.none)
                    #endif
                    .disableAutocorrection(true)
                if let previewSyncKey {
                    Text(previewSyncKey)
                        .font(.footnote.monospaced())
                        .foregroundColor(.secondary)
                        .textSelection(.enabled)
                }
            }

            if isEditing {
                Section {
                    Button("Elimina account", role: .destructive, action: { isConfirmingDelete = true })
                }
            }
        }
        #if os(macOS)
        // Without it the Mac form renders section headers/footers as plain lines glued to the
        // next group, with borderless fields and labels overflowing their column.
        .formStyle(.grouped)
        #endif
        .alert("Eliminare questo account?", isPresented: $isConfirmingDelete) {
            Button("Elimina", role: .destructive, action: deleteEditingAccount)
            Button("Annulla", role: .cancel) {}
        } message: {
            Text("Viene rimossa solo la connessione con le sue credenziali: i fumetti già scaricati restano in libreria, quelli mai scaricati spariscono dall'elenco.")
        }
    }
    #endif

    /// Only reached from `formContent` (iOS/macOS) — tvOS builds its own advanced-fields
    /// rows directly in `tvOSFormContent`. `DisclosureGroup` doesn't exist on tvOS at all
    /// (not just unused there — the type itself fails to compile), hence the `#if`.
    #if !os(tvOS)
    private var advancedSMBSection: some View {
        Section {
            DisclosureGroup("Avanzate") {
                advancedSMBFields
            }
        }
    }
    #endif

    private var advancedSMBFields: some View {
        Group {
            TextField("Porta", text: $smbPort)
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
            TextField("Gruppo di lavoro (opzionale)", text: $smbWorkgroup)
                #if os(iOS)
                .autocapitalization(.none)
                #endif
                .disableAutocorrection(true)
            TextField("Modifica l'indirizzo IP risolto (opzionale)", text: $smbResolvedAddressOverride)
                #if os(iOS)
                .keyboardType(.URL)
                .autocapitalization(.none)
                #endif
                .disableAutocorrection(true)

            Button(isRunningSpeedTest ? "Test in corso..." : "Test di velocità", action: runSpeedTest)
                .disabled(isRunningSpeedTest || smbHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || smbShare.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if let speedTestResult {
                Text(speedTestResult)
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        }
    }

    /// tvOS-only: same fields/logic as `formContent`, but each section is one merged card
    /// (`TVFormSection`/`TVFormRow`) instead of a `Form`'s separate floating pills per row —
    /// `.listStyle(.grouped)` was tried first and confirmed (on-device and in the Simulator)
    /// to NOT produce that on tvOS, so this is a hand-rolled plain `VStack`, no `List`/`Form`.
    #if os(tvOS)
    private var tvOSFormContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            // Read-only: every entry point (Account list rows "OPDS"/"WebDAV"/"SMB", or editing an
            // existing account, where the kind is locked) already decides the type — a picker
            // here was a redundant extra stop on the way down the form.
            TVFormFieldRow(label: "Tipo") {
                Label(kind.label, systemImage: kind.systemImage)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
                    .foregroundColor(.secondary)
                    .accessibilityValue(Text(kind.label))
            }

            if let validationError {
                Text(validationError)
                    .foregroundColor(.red)
                    .font(.callout)
            }

            TVFormFieldRow(label: "Nome") { TextField("es. Il mio NAS", text: $name) }

            if kind == .smb {
                if !discovery.servers.isEmpty {
                    TVFormSectionLabel(title: "Trovati in rete")
                    ForEach(discovery.servers) { server in
                        Button(action: { applyDiscovered(server) }) {
                            Label(server.name, systemImage: RemoteAccountKind.smb.systemImage)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 24)
                                .padding(.vertical, 14)
                        }
                        .buttonStyle(.card)
                    }
                }

                if isBlockedBySystem {
                    Text("Serve l'accesso alla rete locale: Impostazioni → App → Chunky → \"Rete locale\". Torna qui dopo averlo attivato.")
                        .font(.callout)
                        .foregroundColor(.red)
                }

                TVFormFieldRow(label: "1. Indirizzo") { TextField("es. 192.168.1.10", text: $smbHost).disableAutocorrection(true) }
                TVFormFieldRow(label: "2. Condivisione") { TextField("es. Video", text: $smbShare).disableAutocorrection(true) }
                TVFormFieldRow(label: "Cartella iniziale") { TextField("es. Manga/Italiano", text: $smbStartFolder).disableAutocorrection(true) }
                Button { isPickingStartFolder = true } label: {
                    Text("Sfoglia cartelle")
                        .padding(.horizontal, 24)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.card)
                .disabled(smbHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || smbShare.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Text("Seleziona il NAS in \"Trovati in rete\" se compare, altrimenti scrivi l'indirizzo a mano. Poi premi \"Sfoglia condivisioni\" e scegli dall'elenco reale del NAS.")
                    .font(.callout)
                    .foregroundColor(.secondary)

                Button(action: browseShares) {
                    Text(isBrowsingShares ? "Ricerca in corso..." : "Sfoglia condivisioni")
                        .padding(.horizontal, 24)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.card)
                    .disabled(isBrowsingShares || smbHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let shareBrowseError {
                    Text(shareBrowseError)
                        .font(.callout)
                        .foregroundColor(.red)
                }
                if !availableShares.isEmpty {
                    TVFormSectionLabel(title: "Condivisioni trovate")
                    ForEach(availableShares, id: \.self) { share in
                        Button(action: { smbShare = share }) {
                            Text(share)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 24)
                                .padding(.vertical, 14)
                        }
                        .buttonStyle(.card)
                    }
                }

                TVFormDisclosureRow(title: "Avanzate", isExpanded: $isAdvancedExpanded)
                if isAdvancedExpanded {
                    TVFormFieldRow(label: "Porta") { TextField("445", text: $smbPort) }
                    TVFormFieldRow(label: "Gruppo di lavoro") { TextField("opzionale", text: $smbWorkgroup).disableAutocorrection(true) }
                    TVFormFieldRow(label: "Indirizzo del server") { TextField("Indirizzo IP risolto (opzionale)", text: $smbResolvedAddressOverride).disableAutocorrection(true) }
                    Button(action: runSpeedTest) {
                        Text(isRunningSpeedTest ? "Test in corso..." : "Test di velocità")
                            .padding(.horizontal, 24)
                            .padding(.vertical, 14)
                    }
                    .buttonStyle(.card)
                    .disabled(isRunningSpeedTest || smbHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || smbShare.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if let speedTestResult {
                        Text(speedTestResult)
                            .font(.callout)
                            .foregroundColor(.secondary)
                    }
                }
            } else {
                TVFormFieldRow(label: "URL del server") {
                    TextField(kind == .opds ? "es. http://192.168.1.10:8080/opds" : kind == .komga ? "es. http://192.168.1.10:25600" : kind == .jellyfin ? "es. http://192.168.1.10:8096" : kind == .kavita ? "es. http://192.168.1.10:5000" : "es. https://miocloud.example.com/…", text: $serverURLString)
                        .disableAutocorrection(true)
                }
                Text(serverURLHint)
                    .font(.callout)
                    .foregroundColor(.secondary)
            }

            TVFormSectionLabel(title: kind == .smb ? "3. Credenziali" : [.komga, .jellyfin, .kavita].contains(kind) ? "Credenziali" : "Credenziali (opzionali)")
            if kind == .kavita {
                TVFormFieldRow(label: "Chiave API") { SecureField("Chiave API", text: $password) }
            } else {
                TVFormFieldRow(label: "Nome utente") { TextField("opzionale", text: $username).disableAutocorrection(true) }
                TVFormFieldRow(label: "Password") { SecureField("opzionale", text: $password) }
            }
            if kind == .smb {
                Text("Quasi tutti i NAS richiedono nome utente e password: senza, il server nega l'accesso. La password non si può rileggere, ma resta salvata nel portachiavi.")
                    .font(.callout)
                    .foregroundColor(.secondary)
            }

            TVFormSectionLabel(title: "Automazione")
            TVFormToggleRow(label: "Scansione automatica", isOn: $autoScanEnabled)
            TVFormToggleRow(label: "Cartelle Smart", isOn: $smartFoldersEnabled)
            TVFormToggleRow(label: "Precaricamento di dettagli e copertine", isOn: precacheBinding)
            Text("Con il precaricamento attivo, ogni nuovo fumetto trovato viene scaricato subito per intero invece di aspettare che tu lo apra: non è possibile leggerne titolo e copertina senza scaricare il file completo, quindi su librerie grandi può consumare parecchia banda.")
                .font(.callout)
                .foregroundColor(.secondary)

            TVFormSectionLabel(title: "Sincronizzazione progressi")
            TVFormFieldRow(label: "Chiave") { TextField("opzionale", text: $syncKeyOverride).disableAutocorrection(true) }
            if let previewSyncKey {
                Text(previewSyncKey)
                    .font(.callout)
                    .foregroundColor(.secondary)
            }
            Text("Lascia vuoto per la chiave automatica. Se lo stesso share è configurato diversamente sugli altri dispositivi (es. IP su uno, nome .local sull'altro), scrivi qui la stessa parola su tutti e i progressi verranno abbinati.")
                .font(.callout)
                .foregroundColor(.secondary)

            // Repeated here: the one at the top of the form is a whole screen of fields away
            // from "Salva", so a failed save looked like a dead button.
            if let validationError {
                Label(validationError, systemImage: "exclamationmark.triangle.fill")
                    .foregroundColor(.red)
                    .font(.callout)
                    .padding(.top, 12)
            }

            TVFormPrimaryButton(title: "Salva", action: save)
                .disabled(isSaving)
                .padding(.top, 12)

            if isEditing {
                Button("Elimina account", action: { isConfirmingDelete = true })
                    .buttonStyle(.card)
                    .foregroundColor(.red)
            }
        }
    }
    #endif

    /// Pushed from `AccountsView`'s tvOS account list (`NavigationLink`), not shown as its own
    /// sheet — no "Annulla" needed (Menu/back is the equivalent), just the form and "Salva" at
    /// the bottom. No `NavigationStack` of its own: it's pushed inside the one `AccountsView`
    /// already provides, and nesting a second `NavigationStack` inside that one would break
    /// push/pop instead of extending it.
    #if os(tvOS)
    private var tvOSForm: some View {
        ScrollViewReader { proxy in
        ScrollView {
            // Title lives in the layout, not `.navigationTitle` — same fix as
            // `ColorThemeView`/`ParentalLockSettingsView`: on tvOS that overlays a fixed
            // screen position instead of a sticky header, so it scrolls right through when
            // the form is this long. "Salva" moved into the form itself (see
            // `TVFormPrimaryButton` at the bottom), matching Infuse's bottom-of-form
            // primary action instead of a small top-corner toolbar button.
            VStack(alignment: .leading, spacing: 24) {
                Text(isEditing ? "Modifica account" : "Nuovo account")
                    .font(.largeTitle.bold())
                    .id("addAccountTop")
                tvOSFormContent
            }
            .padding(.top, 24)
            .padding(.bottom, 80)
        }
        .tvOSListFocusFix()
        .onExitCommand {
            proxy.scrollTo("addAccountTop", anchor: .top)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { dismiss() }
        }
        .alert("Eliminare questo account?", isPresented: $isConfirmingDelete) {
            Button("Elimina", role: .destructive, action: deleteEditingAccount)
            Button("Annulla", role: .cancel) {}
        } message: {
            Text("Viene rimossa solo la connessione con le sue credenziali: i fumetti già scaricati restano in libreria, quelli mai scaricati spariscono dall'elenco.")
        }
        .fullScreenCover(isPresented: $isPickingStartFolder) {
            SMBFolderPickerView(connection: formSMBConnection, initialPath: smbStartFolder) { smbStartFolder = $0 }
        }
        .navigationTitle("")
        // Same missing-affordance fix as `DownloadsView`: the nav bar stays visible (empty
        // title) so the tab bar can come back after popping, but Menu would otherwise exit the
        // whole app instead of popping back to the Account list.
        }
    }
    #endif

    /// Elimina l'account in modifica: solo la riga di configurazione più la password
    /// nel Keychain. Nel modello non esiste alcuna relazione tra account e fumetti,
    /// quindi libreria e file scaricati restano intatti.
    private func deleteEditingAccount() {
        guard let existing = editingAccount else { return }
        ComicEntity.deleteOrphanPlaceholders(ofAccountID: existing.stableID, in: context)
        KeychainStore.deletePassword(forAccount: existing.stableID)
        if let id = existing.id { FolderSource.removeBookmark(accountID: id) }
        RemoteProgressSync.clearSyncKeyOverride(forAccountID: existing.stableID)
        context.delete(existing)
        try? context.save()
        // Prima chiude Modifica, poi il chiamante chiude l'eventuale browser sopra
        // l'account cancellato (doppio dismiss standard: sheet e poi push).
        if let onSaved { onSaved() } else { dismiss() }
        onDeleted?()
    }

    private func save() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)

        // In modifica il kind è bloccato: usa quello dell'account esistente anche
        // se lo @State fosse rimasto su un altro valore.
        let effectiveKind = isEditing ? (editingAccount?.kind ?? kind) : kind
        // Last check before creating, for both save paths: an account may have arrived since the
        // form was opened, or the kind may have changed in it. Editing is never gated.
        if !isEditing, !ServerLimitPolicy.canAdd(effectiveKind, in: context) {
            validationError = AppLocalization.localizedString(
                "Con Chunky gratuito puoi collegare un solo server. Per aggiungerne altri serve Chunky Pro, nelle Impostazioni.",
                comment: "Free server limit reached"
            )
            return
        }
        if effectiveKind == .smb {
            saveSMB(trimmedName: trimmedName)
            return
        }

        let trimmedURL = serverURLString.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmedURL.isEmpty, let url = URL(string: trimmedURL), url.scheme != nil else {
            validationError = AppLocalization.localizedString("Inserisci un URL valido, comprensivo di http:// o https://", comment: "Invalid account URL")
            return
        }

        if effectiveKind == .kavita {
            saveKavita(trimmedName: trimmedName)
        } else {
            store(trimmedName: trimmedName, host: url.host, serverURLString: trimmedURL, username: username, password: password)
        }
    }

    /// The server checks the key and says whose it is: the user name is stored with the account,
    /// so a device that receives it through iCloud knows it must ask for the key.
    private func saveKavita(trimmedName: String) {
        guard let base = KavitaClient.baseURL(from: serverURLString) else {
            validationError = AppLocalization.localizedString("Inserisci un URL valido, comprensivo di http:// o https://", comment: "Invalid account URL")
            return
        }
        let key = password.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            validationError = AppLocalization.localizedString("Inserisci la chiave API.", comment: "Missing Kavita API key")
            return
        }
        guard !isSaving else { return }
        isSaving = true
        validationError = nil
        saveTask = Task { @MainActor in
            defer { isSaving = false }
            do {
                let user = try await KavitaClient().signIn(KavitaClient.Connection(base: base, apiKey: key))
                // The form was closed while waiting: nothing to save.
                guard !Task.isCancelled else { return }
                store(trimmedName: trimmedName, host: base.host, serverURLString: base.absoluteString, username: user.username, password: key)
            } catch {
                validationError = error.chunkyFriendlyDescription
            }
        }
    }

    /// Creates or updates the account of every kind but SMB.
    private func store(trimmedName: String, host: String?, serverURLString: String, username: String, password: String) {
        if let existing = editingAccount {
            existing.name = trimmedName.isEmpty ? (host ?? "Account") : trimmedName
            existing.serverURLString = serverURLString
            existing.username = username.isEmpty ? nil : username
            existing.password = password.isEmpty ? nil : password
            existing.autoScanEnabled = autoScanEnabled
            existing.smartFoldersEnabled = smartFoldersEnabled
            existing.preCacheDetailsEnabled = preCacheDetailsEnabled
            existing.preCacheCoversEnabled = preCacheCoversEnabled
            // La configurazione è cambiata: il vecchio errore non è più valido,
            // la prossima scansione riprova da zero.
            existing.lastScanError = nil
            RemoteProgressSync.setSyncKeyOverride(syncKeyOverride, forAccountID: existing.stableID)
            // Saved here: an empty password is now this device's deliberate choice.
            RemoteAccountEntity.markConfiguredOnThisDevice(existing.stableID)
            try? context.save()
            if let onSaved { onSaved() } else { dismiss() }
            return
        }

        let created = RemoteAccountEntity.create(
            kind: kind,
            name: trimmedName.isEmpty ? host ?? "Account" : trimmedName,
            serverURLString: serverURLString,
            username: username.isEmpty ? nil : username,
            password: password.isEmpty ? nil : password,
            autoScanEnabled: autoScanEnabled,
            smartFoldersEnabled: smartFoldersEnabled,
            preCacheDetailsEnabled: preCacheDetailsEnabled,
            preCacheCoversEnabled: preCacheCoversEnabled,
            in: context
        )
        RemoteProgressSync.setSyncKeyOverride(syncKeyOverride, forAccountID: created.stableID)
        try? context.save()
        if let onSaved { onSaved() } else { dismiss() }
    }

    private func applyDiscovered(_ server: DiscoveredSMBServer) {
        smbHost = server.host
        if name.isEmpty { name = server.name }
    }

    /// Builds an `SMBConnectionInfo` straight from the form fields and probes it directly —
    /// no `RemoteAccountEntity`/Core Data/Keychain round-trip needed for what's just a stateless
    /// network check, and no scratch managed-object context to get the threading contract wrong on.
    private func runSpeedTest() {
        speedTestResult = nil

        let trimmedHost = smbHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedShare = smbShare.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedWorkgroup = smbWorkgroup.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedOverride = smbResolvedAddressOverride.trimmingCharacters(in: .whitespacesAndNewlines)

        // Same validation as saveSMB(): a speed test against a silently-defaulted port would
        // report success/failure for the wrong port and mislead whoever reads the result before
        // saving.
        guard let port = Int32(smbPort.trimmingCharacters(in: .whitespacesAndNewlines)), port > 0 else {
            speedTestResult = AppLocalization.localizedString("Porta non valida.", comment: "Invalid SMB port")
            return
        }

        isRunningSpeedTest = true
        let connection = SMBConnectionInfo(
            host: trimmedOverride.isEmpty ? trimmedHost : trimmedOverride,
            port: port,
            share: trimmedShare,
            domain: trimmedWorkgroup.isEmpty ? nil : trimmedWorkgroup,
            username: username.isEmpty ? nil : username,
            password: password.isEmpty ? nil : password
        )

        Task {
            do {
                let result = try await SMBClient().measureThroughput(for: connection)
                await MainActor.run {
                    if let megabytesPerSecond = result.megabytesPerSecond {
                        speedTestResult = AppLocalization.format(
                            "Connesso in %.0f ms · ~%.1f MB/s",
                            comment: "SMB connection speed test result",
                            arguments: [result.connectLatency * 1000, megabytesPerSecond]
                        )
                    } else {
                        speedTestResult = AppLocalization.format(
                            "Connesso in %.0f ms (nessun fumetto trovato per misurare il download)",
                            comment: "SMB connection succeeded but no comic was available for a speed test",
                            arguments: [result.connectLatency * 1000]
                        )
                    }
                    isRunningSpeedTest = false
                }
            } catch {
                await MainActor.run {
                    speedTestResult = AppLocalization.format(
                        "Connessione non riuscita: %@",
                        comment: "SMB connection speed test failed",
                        arguments: [error.chunkyFriendlyDescription as NSString]
                    )
                    DiagnosticLog.log("SMB speed test host=\(trimmedHost) EPERM=\(error.isLocalNetworkDenied) preflight=\(localNetwork.status) err=\(error.localizedDescription)")
                    isRunningSpeedTest = false
                }
            }
        }
    }

    /// Connects with just host/port/credentials (no share yet) and lists what the server
    /// offers, so "Condivisione" can be picked from real results instead of typed blind.
    private func browseShares() {
        shareBrowseError = nil
        availableShares = []

        let trimmedHost = smbHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else { return }
        let trimmedWorkgroup = smbWorkgroup.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedOverride = smbResolvedAddressOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = Int32(smbPort.trimmingCharacters(in: .whitespacesAndNewlines)), port > 0 else {
            shareBrowseError = AppLocalization.localizedString("Porta non valida.", comment: "Invalid SMB port")
            return
        }

        isBrowsingShares = true
        Task {
            do {
                let shares = try await SMBClient().listShares(
                    host: trimmedOverride.isEmpty ? trimmedHost : trimmedOverride,
                    port: port,
                    domain: trimmedWorkgroup.isEmpty ? nil : trimmedWorkgroup,
                    username: username.isEmpty ? nil : username,
                    password: password.isEmpty ? nil : password
                )
                await MainActor.run {
                    availableShares = shares.map(\.name)
                    isBrowsingShares = false
                    if availableShares.isEmpty {
                        shareBrowseError = AppLocalization.localizedString("Nessuna condivisione trovata.", comment: "No SMB shares found")
                    }
                }
            } catch {
                await MainActor.run {
                    shareBrowseError = AppLocalization.format(
                        "Impossibile elencare le condivisioni: %@",
                        comment: "Failed to list SMB shares",
                        arguments: [error.chunkyFriendlyDescription as NSString]
                    )
                    DiagnosticLog.log("SMB browse host=\(trimmedHost) EPERM=\(error.isLocalNetworkDenied) preflight=\(localNetwork.status) err=\(error.localizedDescription)")
                    isBrowsingShares = false
                }
            }
        }
    }

    private func saveSMB(trimmedName: String) {
        let trimmedHost = smbHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedShare = smbShare.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmedHost.isEmpty else {
            validationError = AppLocalization.localizedString("Inserisci l'indirizzo del NAS.", comment: "Missing NAS address")
            return
        }
        guard !trimmedShare.isEmpty else {
            validationError = AppLocalization.localizedString("Inserisci il nome della condivisione.", comment: "Missing SMB share name")
            return
        }
        guard let port = Int32(smbPort.trimmingCharacters(in: .whitespacesAndNewlines)), port > 0 else {
            validationError = AppLocalization.localizedString("La porta deve essere un numero valido.", comment: "Invalid SMB port")
            return
        }

        guard let url = SMBStartFolder.rootURL(host: trimmedHost, folder: smbStartFolder) else {
            validationError = AppLocalization.localizedString("Inserisci un indirizzo valido.", comment: "Invalid server address")
            return
        }

        let trimmedWorkgroup = smbWorkgroup.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedOverride = smbResolvedAddressOverride.trimmingCharacters(in: .whitespacesAndNewlines)

        if let existing = editingAccount {
            existing.name = trimmedName.isEmpty ? trimmedHost : trimmedName
            existing.serverURLString = url.absoluteString
            existing.username = username.isEmpty ? nil : username
            if password.isEmpty {
                KeychainStore.deletePassword(forAccount: existing.stableID)
            } else {
                let report = KeychainStore.savePassword(password, forAccount: existing.stableID)
                if !report.ok {
                    AppLog.log("Salva Modifica: password non salvata (scrittura \(report.writeStatus), lettura \(report.readStatus))")
                    validationError = AppLocalization.format(
                        "Password non salvata (scrittura %d, lettura %d).",
                        comment: "Keychain password save failed",
                        arguments: [Int(report.writeStatus), Int(report.readStatus)]
                    )
                    return
                }
            }
            existing.portNumber = port
            existing.shareName = trimmedShare
            existing.domainOrWorkgroup = trimmedWorkgroup.isEmpty ? nil : trimmedWorkgroup
            existing.resolvedAddressOverride = trimmedOverride.isEmpty ? nil : trimmedOverride
            existing.autoScanEnabled = autoScanEnabled
            existing.smartFoldersEnabled = smartFoldersEnabled
            existing.preCacheDetailsEnabled = preCacheDetailsEnabled
            existing.preCacheCoversEnabled = preCacheCoversEnabled
            existing.lastScanError = nil
            RemoteProgressSync.setSyncKeyOverride(syncKeyOverride, forAccountID: existing.stableID)
            // Saved here: an empty password is now this device's deliberate choice.
            RemoteAccountEntity.markConfiguredOnThisDevice(existing.stableID)
            do {
                try context.save()
            } catch {
                AppLog.log("Salva Modifica: salvataggio dell'account fallito: \(error.localizedDescription)")
            }
            if let onSaved { onSaved() } else { dismiss() }
            return
        }

        let created = RemoteAccountEntity.create(
            kind: .smb,
            name: trimmedName.isEmpty ? trimmedHost : trimmedName,
            serverURLString: url.absoluteString,
            username: username.isEmpty ? nil : username,
            password: password.isEmpty ? nil : password,
            portNumber: port,
            shareName: trimmedShare,
            domainOrWorkgroup: trimmedWorkgroup.isEmpty ? nil : trimmedWorkgroup,
            resolvedAddressOverride: trimmedOverride.isEmpty ? nil : trimmedOverride,
            autoScanEnabled: autoScanEnabled,
            smartFoldersEnabled: smartFoldersEnabled,
            preCacheDetailsEnabled: preCacheDetailsEnabled,
            preCacheCoversEnabled: preCacheCoversEnabled,
            in: context
        )
        if !password.isEmpty {
            let report = KeychainStore.savePassword(password, forAccount: created.stableID)
            if !report.ok {
                DiagnosticLog.log("Keychain: salvataggio fallito in Creazione id=\(created.stableID.uuidString) (scrittura \(report.writeStatus), lettura \(report.readStatus))")
                validationError = AppLocalization.format(
                    "Password non salvata (scrittura %d, lettura %d).",
                    comment: "Keychain password save failed",
                    arguments: [Int(report.writeStatus), Int(report.readStatus)]
                )
                context.delete(created)
                try? context.save()
                return
            }
        }
        RemoteProgressSync.setSyncKeyOverride(syncKeyOverride, forAccountID: created.stableID)
        try? context.save()
        if let onSaved { onSaved() } else { dismiss() }
    }
}

#Preview {
    // Wrapped in its own `NavigationStack` here only for the preview: in the real app tvOS
    // pushes this from `AccountsView`'s own stack (see `tvOSForm`'s doc comment) — a bare
    // preview needs *some* stack ancestor for the "Tipo" Picker's push to work.
    let controller = PersistenceController(inMemory: true)
    return NavigationStack {
        AddAccountView(initialKind: .smb)
    }
    .environment(\.managedObjectContext, controller.container.viewContext)
}
