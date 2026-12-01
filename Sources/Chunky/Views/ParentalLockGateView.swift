import SwiftUI

struct ParentalLockGateView: View {
    /// What the passcode unlocks: the whole app, or the protected comics for this session
    /// (`ProtectedComics`) — the same screen, two independent locks.
    enum Purpose { case app, protectedComics }

    var purpose: Purpose = .app
    /// Shows "Annulla": a protected comic's gate can be left without unlocking, the app's can't.
    var onCancel: (() -> Void)?
    @ObservedObject private var lock = ParentalLock.shared
    @State private var enteredPasscode = ""
    @State private var showError = false
    @FocusState private var isPasscodeFocused: Bool
    #if os(macOS)
    /// Every Mac window (library, readers, Settings) shows its own lock screen: only the key
    /// one asks for Touch ID on its own, the others wait for their button.
    @Environment(\.controlActiveState) private var controlActiveState
    @State private var didAutoAttemptBiometrics = false
    #endif
    #if os(iOS)
    /// The gate appeared while Chunky wasn't active: the lock fires as the app goes to the
    /// background (screen locked, Home), so the gate is built there. Asking for Touch ID then put
    /// Chunky's prompt over the iPad's own lock screen, where it took the finger meant to unlock
    /// the iPad and left no prompt for the return. It waits for the app to be active instead.
    @State private var isBiometricsDeferred = false
    #endif

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "lock.fill")
                .font(.system(size: 44))
                .foregroundColor(.secondary)
            Text(purpose == .app ? "Chunky è bloccata" : "Fumetto protetto")
                .font(.title3.bold())

            SecureField("Codice", text: $enteredPasscode)
                #if !os(tvOS)
                .textFieldStyle(RoundedBorderTextFieldStyle())
                #endif
                // 220pt reads as a sliver on a 1920pt TV screen, and the field is the one
                // thing on this screen the user has to aim at with the remote.
                #if os(tvOS)
                .frame(maxWidth: 560)
                #else
                .frame(maxWidth: 220)
                #endif
                .focused($isPasscodeFocused)
                .onSubmit(attemptUnlock)
                #if os(iOS) || os(tvOS)
                .keyboardType(.numberPad)
                #endif

            if showError {
                Text("Codice errato")
                    .foregroundColor(.red)
                    .font(.footnote)
            }

            Button("Sblocca", action: attemptUnlock)
                .buttonStyle(.borderedProminent)

            if lock.isBiometricsEnabled {
                Button(action: attemptBiometrics) {
                    #if os(macOS)
                    // Macs have Touch ID only.
                    Label("Usa Touch ID", systemImage: "touchid")
                    #else
                    Label("Usa Face ID / Touch ID", systemImage: "faceid")
                    #endif
                }
            }

            if let onCancel {
                Button("Annulla", action: onCancel)
                    #if !os(tvOS)
                    .keyboardShortcut(.cancelAction)
                    #endif
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            isPasscodeFocused = true
            autoAttemptBiometrics()
        }
        #if os(iOS)
        // Once, not at every activation: the Touch ID prompt itself makes the app inactive, and a
        // cancelled prompt would otherwise ask again as soon as it closes.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            guard isBiometricsDeferred else { return }
            isBiometricsDeferred = false
            isPasscodeFocused = true
            autoAttemptBiometrics()
        }
        #endif
        #if os(macOS)
        // Locked while the app was in the background: no window was key at appear time, so
        // the prompt comes when the user brings this window forward (once per lock screen).
        .onChange(of: controlActiveState) { _, _ in autoAttemptBiometrics() }
        #endif
        // A protected comic's gate under the app's own lock screen (a Mac reader window restored
        // at launch): its prompt would take the single biometrics slot and the app gate's Touch ID
        // would be refused. It waits for the app to be unlocked instead.
        .onChange(of: lock.isLocked) { _, isLocked in
            if !isLocked, purpose == .protectedComics { autoAttemptBiometrics() }
        }
    }

    private func autoAttemptBiometrics() {
        guard purpose == .app || !lock.isLocked else { return }
        #if os(iOS)
        guard UIApplication.shared.applicationState == .active else {
            isBiometricsDeferred = true
            return
        }
        #endif
        #if os(macOS)
        guard controlActiveState == .key, !didAutoAttemptBiometrics else { return }
        didAutoAttemptBiometrics = true
        #endif
        attemptBiometrics()
    }

    private func attemptUnlock() {
        let unlocked = purpose == .app
            ? lock.unlock(withPasscode: enteredPasscode)
            : lock.unlockProtectedComics(withPasscode: enteredPasscode)
        if unlocked {
            enteredPasscode = ""
            showError = false
        } else {
            showError = true
        }
    }

    private func attemptBiometrics() {
        switch purpose {
        case .app: lock.unlockWithBiometrics { _ in }
        case .protectedComics: lock.unlockProtectedComicsWithBiometrics { _ in }
        }
    }
}

#Preview {
    ParentalLockGateView()
}
