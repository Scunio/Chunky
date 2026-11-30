import CoreData
import Foundation
import Testing
// Niente `@testable import Chunky`: i test compilano i sorgenti direttamente
// nello stesso modulo (vedi template `ChunkyUnitTest` in project.yml).

/// One passcode, two independent locks: the whole app and the protected comics.
///
/// The passcode lives in an in-memory store, not the Keychain: swapping the global
/// `KeychainStore.backend` would race the suites that already do (`KeychainStoreTests`...).
/// On the main actor: `ProtectedComics.isUnlocked` is main-thread state.
@Suite("Codice e fumetti protetti", .serialized)
@MainActor
struct ParentalLockTests {
    private final class InMemoryPasscodeStore: PasscodeStoring {
        var passcode: String?
        func read() -> String? { passcode }
        func save(_ passcode: String) -> Bool {
            self.passcode = passcode
            return true
        }
        func delete() { passcode = nil }
    }

    private func freshDefaults() -> UserDefaults {
        let suite = "ParentalLockTests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return .standard }
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func makeLock() -> (ParentalLock, ProtectedComics) {
        let defaults = freshDefaults()
        let protection = ProtectedComics(defaults: defaults)
        let lock = ParentalLock(
            defaults: defaults,
            passcodeStore: InMemoryPasscodeStore(),
            protectedComics: protection,
            performsUITestReset: false
        )
        return (lock, protection)
    }

    @Test("Il codice esiste anche con il blocco dell'app spento")
    func hasPasscodeWithoutAppLock() {
        let (lock, _) = makeLock()

        #expect(lock.setPasscode("1234"))

        #expect(lock.hasPasscode)
        #expect(!lock.isEnabled)
        #expect(!lock.isLocked)
    }

    @Test("Uscendo dall'app i fumetti protetti si ribloccano anche con il blocco dell'app spento")
    func lockIfNeededRelocksProtectedWithAppLockOff() {
        let (lock, protection) = makeLock()
        lock.setPasscode("1234")
        #expect(lock.unlockProtectedComics(withPasscode: "1234"))
        #expect(protection.isUnlocked)

        lock.lockIfNeeded()

        #expect(!protection.isUnlocked)
        #expect(!lock.isLocked)
    }

    @Test("Rimuovere il codice svuota i fumetti protetti")
    func removePasscodeClearsProtectedSet() throws {
        let (lock, protection) = makeLock()
        lock.setPasscode("1234")
        let context = try TestStore.makeMainQueueContext()
        let comic = ComicEntity.create(title: "ProtettoSenzaCodice", relativePath: "ProtettoSenzaCodice.cbz", format: .cbz, in: context)
        try context.save()
        protection.setProtected([comic], true)
        #expect(protection.protectedCount == 1)

        lock.removePasscode()

        #expect(!lock.hasPasscode)
        #expect(protection.protectedCount == 0)
        #expect(!protection.isProtected(comic))
    }

    @Test("I fumetti protetti si sbloccano solo con il codice giusto")
    func protectedUnlockNeedsRightPasscode() {
        let (lock, protection) = makeLock()
        lock.setPasscode("1234")

        #expect(!lock.unlockProtectedComics(withPasscode: "0000"))
        #expect(!protection.isUnlocked)
        #expect(lock.unlockProtectedComics(withPasscode: "1234"))
        #expect(protection.isUnlocked)
    }

    @Test("Sbloccare l'app non sblocca i fumetti protetti")
    func appUnlockDoesNotUnlockProtected() {
        let (lock, protection) = makeLock()
        lock.setPasscode("1234")
        lock.isEnabled = true
        lock.lockIfNeeded()
        #expect(lock.isLocked)

        #expect(lock.unlock(withPasscode: "1234"))

        #expect(!lock.isLocked)
        #expect(!protection.isUnlocked)
    }
}
