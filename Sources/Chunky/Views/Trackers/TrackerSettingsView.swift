#if !os(tvOS)
import SwiftUI

/// The online list account: connect, sign in again, disconnect.
struct TrackerSettingsView: View {
    @ObservedObject private var sync = TrackerSync.shared
    @State private var isWorking = false
    @State private var failed = false
    @State private var session = OAuthSession()

    var body: some View {
        Form {
            Section {
                accountRows
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if failed {
                        Text("Accesso non riuscito. Riprova.").bold()
                    }
                    Text("Quando finisci un fumetto di una serie collegata, Chunky aggiorna i tuoi progressi. Collega una serie da \"Info fumetto\" o dal menu della serie.")
                }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .navigationTitle("AniList")
        .onAppear { sync.refreshAccount() }
    }

    @ViewBuilder
    private var accountRows: some View {
        switch sync.account {
        case .signedOut:
            Button("Collega AniList") { signIn() }
                .disabled(isWorking)
        case .signedIn(let userName):
            connected(userName)
            Button("Disconnetti", role: .destructive) { sync.disconnect() }
        case .expired(let userName):
            connected(userName)
            Text("L'accesso è scaduto.")
            Button("Accedi di nuovo") { signIn() }
                .disabled(isWorking)
            Button("Disconnetti", role: .destructive) { sync.disconnect() }
        }
    }

    @ViewBuilder
    private func connected(_ userName: String?) -> some View {
        if let userName {
            Label("Collegato come \(userName)", systemImage: "person.crop.circle")
        }
    }

    private func signIn() {
        guard let clientID = TrackerConfiguration.aniListClientID,
              let request = AniListTracker.signInRequest(clientID: clientID),
              let tracker = sync.tracker as? AniListTracker else { return }
        isWorking = true
        failed = false
        Task {
            defer { isWorking = false }
            do {
                let parameters = try await session.authorize(request)
                failed = !sync.signIn(try await tracker.token(fromCallback: parameters))
            } catch OAuthError.cancelled {
                // Closed on purpose: nothing to say.
            } catch {
                // Never the callback itself: it holds the token.
                AppLog.log("Tracker: sign-in failed (\(type(of: error)))")
                failed = true
            }
        }
    }
}

/// The settings, or the purchase screen without Pro.
struct TrackerSettingsGate: View {
    @ObservedObject private var pro = ProStore.shared

    var body: some View {
        if pro.isPro {
            TrackerSettingsView()
        } else {
            ProView()
        }
    }
}

/// The Settings row that opens them.
struct TrackerSettingsLabel: View {
    @ObservedObject private var pro = ProStore.shared

    var body: some View {
        HStack {
            Label("Liste di lettura online", systemImage: "checklist")
            if !pro.isPro {
                Spacer()
                ProBadge()
            }
        }
    }
}
#endif
