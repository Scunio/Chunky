import SwiftUI
import StoreKit

/// The one purchase screen: pushed from Settings on every platform, so it closes and locks with
/// the screen that holds it.
struct ProView: View {
    static let privacyURL = "https://scunio.com/privacy"

    @ObservedObject private var store: ProStore
    @Environment(\.purchase) private var purchase
    #if os(iOS)
    @Environment(\.dismiss) private var dismiss
    #endif
    @State private var notice: ProViewState.Notice?
    @State private var isWorking = false

    init(store: ProStore? = nil) {
        _store = ObservedObject(wrappedValue: store ?? .shared)
    }

    private var state: ProViewState {
        .make(status: store.status, offer: store.offerPhase, notice: notice)
    }

    var body: some View {
        screen
            .task {
                await store.refresh()
                #if DEBUG
                await store.simulatePurchaseIfRequested()
                #endif
                await store.loadOffer()
            }
            #if os(iOS)
            // The lock screen doesn't cover sheets: leave, like the other screens do.
            .onReceive(ParentalLock.shared.$isLocked.removeDuplicates().filter { $0 }) { _ in dismiss() }
            #endif
    }

    @ViewBuilder
    private var screen: some View {
        #if os(tvOS)
        TVPanel(title: "Chunky Pro") { EmptyView() } content: { form }
        #elseif os(iOS)
        ProPaywallView(state: state, isWorking: isWorking, buy: buy, restore: restore,
                       retry: { Task { await store.loadOffer() } })
        #else
        form.navigationTitle("Chunky Pro")
        #endif
    }

    private var form: some View {
        Form {
            Section(header: Text("Cosa sblocca")) {
                ForEach(ProFeature.available(on: .current)) { feature in
                    ProFeatureRow(feature: feature)
                }
            }
            Section {
                statusRows
            } footer: {
                footer
            }
            Section {
                Button("Ripristina acquisti") { restore() }
                    .disabled(isWorking)
                    .accessibilityIdentifier("pro.restore")
            }
            Section {
                privacyRow
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
    }

    @ViewBuilder
    private var statusRows: some View {
        switch state {
        case .loading:
            HStack(spacing: 12) {
                ProgressView()
                Text("Caricamento…")
            }
        case .unavailable:
            Text("L'acquisto non è disponibile in questo momento.")
            Button("Riprova") {
                Task { await store.loadOffer() }
            }
        case .offer(let price, _, _):
            Button {
                buy()
            } label: {
                Text("Sblocca Chunky Pro · \(price)")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .disabled(isWorking)
            .accessibilityIdentifier("pro.buy")
        case .alreadyPro:
            Label("Hai già Chunky Pro", systemImage: "checkmark.seal.fill")
        case .included:
            Label("Pro incluso: grazie, usavi già Chunky", systemImage: "heart.fill")
        }
    }

    @ViewBuilder
    private var footer: some View {
        if case .offer(_, let familyShareable, let notice) = state {
            VStack(alignment: .leading, spacing: 4) {
                if let notice {
                    text(for: notice).bold()
                }
                Text("Un solo acquisto, senza abbonamento.")
                if familyShareable {
                    Text("Include \"In famiglia\": vale anche per i tuoi familiari.")
                }
            }
        }
    }

    private func text(for notice: ProViewState.Notice) -> Text {
        switch notice {
        case .pendingApproval: Text("In attesa di approvazione: Pro si attiva appena l'acquisto viene confermato.")
        case .cancelled: Text("Acquisto annullato.")
        case .failed: Text("Qualcosa non ha funzionato. Riprova.")
        case .nothingToRestore: Text("Nessun acquisto da ripristinare.")
        }
    }

    @ViewBuilder
    private var privacyRow: some View {
        #if os(tvOS)
        // No browser on Apple TV: the address to read elsewhere.
        Text("Informativa sulla privacy: \(Self.privacyURL)")
            .font(.footnote)
            .foregroundStyle(.secondary)
        #else
        if let url = URL(string: Self.privacyURL) {
            Link("Informativa sulla privacy", destination: url)
        }
        #endif
    }

    private func buy() {
        guard case .ready(let offer) = store.offerPhase, let product = offer.product else { return }
        isWorking = true
        notice = nil
        Task {
            defer { isWorking = false }
            do {
                switch try await purchase(product) {
                case .success(let result):
                    let backend = StoreKitProBackend(productID: ProStore.productID)
                    if let transaction = backend.transaction(from: result) {
                        await store.handle(transaction)
                    } else {
                        notice = .failed
                    }
                case .pending:
                    notice = .pendingApproval
                case .userCancelled:
                    notice = .cancelled
                @unknown default:
                    notice = .failed
                }
            } catch StoreKitError.userCancelled {
                notice = .cancelled
            } catch {
                AppLog.log("Pro: purchase failed: \(error)")
                notice = .failed
            }
        }
    }

    private func restore() {
        isWorking = true
        notice = nil
        Task {
            defer { isWorking = false }
            switch await store.restore() {
            case .restored, .cancelled: break
            case .nothingFound: notice = .nothingToRestore
            case .failed: notice = .failed
            }
        }
    }
}

struct ProFeatureRow: View {
    let feature: ProFeature

    /// Only the drives this build can sign in to.
    private static var cloudTitle: LocalizedStringKey {
        let providers = CloudConfiguration.current.providers
        return providers.count == 1 ? LocalizedStringKey(providers[0].name) : "Dropbox e OneDrive"
    }

    var content: (title: LocalizedStringKey, subtitle: LocalizedStringKey, image: String) {
        switch feature {
        case .unlimitedServers: ("Server illimitati", "Collega tutti i server che vuoi.", "server.rack")
        case .imageQuality: ("Qualità immagine", "Upscaling, tinta e contrasto automatici.", "wand.and.stars")
        case .statistics: ("Statistiche di lettura", "Le serie di giorni, le pagine lette e il tempo.", "flame")
        case .widgets: ("Altri widget", "Più widget per la schermata Home.", "square.grid.2x2")
        case .appIcons: ("Icone dell'app", "Scegli l'icona che preferisci.", "app.badge")
        case .trackers: ("Liste di lettura online", "Aggiorna da sé i tuoi progressi.", "checklist")
        case .cloudAccounts: (Self.cloudTitle, "La tua libreria direttamente dal cloud.", "cloud")
        case .textEPUB: ("EPUB di testo", "Leggi anche i libri, non solo i fumetti.", "textformat")
        }
    }

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(content.title)
                Text(content.subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: content.image)
        }
    }
}

/// The Settings row that opens the screen.
struct ProSettingsLabel: View {
    var body: some View {
        HStack {
            Label("Chunky Pro", systemImage: "star.circle")
            Spacer()
            ProBadge()
        }
    }
}
