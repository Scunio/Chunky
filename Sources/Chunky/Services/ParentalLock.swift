import Foundation
// Not just unusable on tvOS device builds (`unlockWithBiometrics` already no-ops there):
// the module itself doesn't exist for tvOS on a physical device (only appears to resolve
// on the Simulator SDK), so even the bare `import` fails to link when archiving for device.
#if !os(tvOS)
import LocalAuthentication
#endif
import Combine

/// Where the passcode lives. Injected so `ParentalLock` can be tested without the real Keychain:
/// swapping the global `KeychainStore.backend` would race the suites that already do so.
protocol PasscodeStoring {
    func read() -> String?
    func save(_ passcode: String) -> Bool
    func delete()
}

/// The real store: a normal (non-synchronizable) Keychain item, so the passcode stays on this device.
struct KeychainPasscodeStore: PasscodeStoring {
    /// Fixed, stable UUID used as the "account" in the shared Keychain: the passcode isn't
    /// tied to a comic or a remote account, so there's no need to generate a new one each time.
    private var passcodeUUID: UUID {
        // Constant literal, valid by construction. A `?? UUID()` here would be worse:
        // it would silently make the passcode unrecoverable instead of failing right away.
        // swiftlint:disable:next force_unwrapping
        UUID(uuidString: "5D6A9B7E-0000-4000-8000-000000000001")!
    }

    func read() -> String? { KeychainStore.password(forAccount: passcodeUUID) }
    func save(_ passcode: String) -> Bool { KeychainStore.savePassword(passcode, forAccount: passcodeUUID).ok }
    func delete() { KeychainStore.deletePassword(forAccount: passcodeUUID) }
}

/// Manages the passcode, stored only in the Keychain. It serves two independent locks: the whole
/// app (`isEnabled`, `isLocked`) and the protected comics (`ProtectedComics.isUnlocked`) — one
/// passcode per device, two switches. Unlock is also available via Face ID/Touch ID if enabled.
final class ParentalLock: ObservableObject {
    static let shared = ParentalLock()

    @Published private(set) var isLocked: Bool

    private let defaults: UserDefaults
    private let passcodeStore: PasscodeStoring
    private let protectedComics: ProtectedComics
    /// Main thread only (set before the evaluation, cleared in its main-queue callback).
    private var isEvaluatingBiometrics = false
    private let enabledKey = "parentalLock.enabled"
    private let biometricsKey = "parentalLock.biometricsEnabled"

    var isEnabled: Bool {
        get { defaults.bool(forKey: enabledKey) }
        // Not `@Published`: without this the settings toggles bound to it didn't redraw.
        set {
            defaults.set(newValue, forKey: enabledKey)
            objectWillChange.send()
        }
    }

    var isBiometricsEnabled: Bool {
        get { defaults.bool(forKey: biometricsKey) }
        set { defaults.set(newValue, forKey: biometricsKey) }
    }

    /// Also true with the app lock off: the passcode may exist only for the protected comics.
    var hasPasscode: Bool {
        passcodeStore.read() != nil
    }

    init(
        defaults: UserDefaults = .standard,
        passcodeStore: PasscodeStoring = KeychainPasscodeStore(),
        protectedComics: ProtectedComics = .shared,
        performsUITestReset: Bool = true
    ) {
        self.defaults = defaults
        self.passcodeStore = passcodeStore
        self.protectedComics = protectedComics
        isLocked = false
        if performsUITestReset, UITestReset.isRequested {
            UITestReset.performIfRequested()
            removePasscode()
        }
        // If the lock is configured, the app must ask for the passcode even on the first
        // "cold" launch (e.g. after a force-quit): otherwise closing the app from the
        // multitasking switcher would be enough to bypass the lock entirely.
        isLocked = isEnabled && hasPasscode
    }

    /// To be called when the app leaves (see `ChunkyApp`, "Quando lascio Chunky"): protected
    /// comics always lock again, the whole app only if its lock is on.
    func lockIfNeeded() {
        protectedComics.lock()
        guard isEnabled, hasPasscode else { return }
        isLocked = true
    }

    @discardableResult
    func setPasscode(_ passcode: String) -> Bool {
        let saved = passcodeStore.save(passcode)
        objectWillChange.send()
        return saved
    }

    /// Also empties the protected comics: a protected comic without a passcode could never be
    /// opened again (the settings warn how many become visible before asking for the passcode).
    func removePasscode() {
        passcodeStore.delete()
        isEnabled = false
        protectedComics.removeAll()
        objectWillChange.send()
    }

    /// Checks a passcode without changing the lock state (e.g. to confirm removing it).
    func verifyPasscode(_ passcode: String) -> Bool {
        guard let stored = passcodeStore.read() else { return false }
        return stored == passcode
    }

    @discardableResult
    func unlock(withPasscode passcode: String) -> Bool {
        guard verifyPasscode(passcode) else { return false }
        isLocked = false
        return true
    }

    /// Opens the protected comics for this session. Independent of the app lock: unlocking
    /// Chunky doesn't reveal them, and opening them doesn't unlock Chunky.
    @discardableResult
    func unlockProtectedComics(withPasscode passcode: String) -> Bool {
        guard verifyPasscode(passcode) else { return false }
        protectedComics.markUnlocked()
        return true
    }

    func unlockProtectedComicsWithBiometrics(completion: @escaping (Bool) -> Void) {
        let reason = AppLocalization.localizedString("Sblocca i fumetti protetti", comment: "Face ID / Touch ID prompt reason")
        evaluateBiometrics(reason: reason) { [weak self] success in
            if success { self?.protectedComics.markUnlocked() }
            completion(success)
        }
    }

    func unlockWithBiometrics(completion: @escaping (Bool) -> Void) {
        let reason = AppLocalization.localizedString("Sblocca Chunky", comment: "Face ID / Touch ID prompt reason")
        evaluateBiometrics(reason: reason) { [weak self] success in
            if success { self?.isLocked = false }
            completion(success)
        }
    }

    /// `completion` runs on the main queue.
    private func evaluateBiometrics(reason: String, completion: @escaping (Bool) -> Void) {
        // No Face ID/Touch ID (or any LAContext biometrics API) on tvOS: the toggle for
        // `isBiometricsEnabled` is hidden there (`ParentalLockSettingsView`), so this is
        // unreachable in practice, but still needs a body that compiles.
        #if os(tvOS)
        completion(false)
        #else
        // One prompt at a time: on the Mac every window shows its own lock screen, and each
        // used to start its own Touch ID evaluation, stacking several system prompts.
        guard !isEvaluatingBiometrics else {
            completion(false)
            return
        }
        let context = LAContext()
        var error: NSError?
        guard isBiometricsEnabled, context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            completion(false)
            return
        }
        isEvaluatingBiometrics = true
        context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) { [weak self] success, _ in
            DispatchQueue.main.async {
                self?.isEvaluatingBiometrics = false
                completion(success)
            }
        }
        #endif
    }
}
