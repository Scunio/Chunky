import Foundation
import Testing
@testable import Chunky

/// Reported by a tester with comics on a NAS: subfolders not sorted by name, the account always
/// reopening at the top of the share, and no way to start from a subfolder.
@Suite("Navigazione account remoti")
struct RemoteBrowsingNavigationTests {
    private func entry(_ title: String, folder: Bool) -> RemoteEntry {
        RemoteEntry(title: title, isContainer: folder, url: URL(fileURLWithPath: "/nas/\(title)"))
    }

    @Test("Cartelle prima dei fumetti, ciascun gruppo in ordine naturale")
    func sortsFoldersFirstThenNaturally() {
        let sorted = RemoteEntry.sortedForBrowsing([
            entry("b.cbz", folder: false),
            entry("Vol 10", folder: true),
            entry("a.cbz", folder: false),
            entry("Vol 2", folder: true),
            entry("alpha", folder: true)
        ])
        #expect(sorted.map(\.title) == ["alpha", "Vol 2", "Vol 10", "a.cbz", "b.cbz"])
    }

    @Test("Cartella iniziale: normalizza separatori e spazi", arguments: [
        ("Manga/English", "Manga/English"),
        ("/Manga/English/", "Manga/English"),
        ("\\Manga\\English", "Manga/English"),
        ("  Manga // English ", "Manga/English"),
        ("", ""),
        ("/", "")
    ])
    func normalizesStartFolder(raw: String, expected: String) {
        #expect(SMBStartFolder.normalized(raw) == expected)
    }

    @Test("L'URL radice porta la cartella iniziale e la si rilegge")
    func rootURLRoundTrip() {
        let url = SMBStartFolder.rootURL(host: "192.168.1.10", folder: "Manga/Sci Fi")
        #expect(url?.host == "192.168.1.10")
        #expect(SMBStartFolder.folder(inRootURL: url) == "Manga/Sci Fi")
        #expect(SMBStartFolder.folder(inRootURL: SMBStartFolder.rootURL(host: "nas", folder: "")) == "")
    }

    @Test("Catena di cartelle dalla radice all'ultima visitata")
    func chainToLastVisited() {
        let root = URL(string: "smb://nas")!
        let last = URL(string: "smb://nas/Manga/English/Series%20A")!
        let chain = RemoteBrowserMemory.chain(from: root, to: last)
        #expect(chain.map(\.lastPathComponent) == ["Manga", "English", "Series A"])
        #expect(chain.last?.path == "/Manga/English/Series A")
    }

    @Test("Con cartella iniziale la catena parte da lì; fuori dalla radice è vuota")
    func chainRespectsRoot() {
        let root = URL(string: "smb://nas/Manga")!
        #expect(RemoteBrowserMemory.chain(from: root, to: URL(string: "smb://nas/Manga/English")!).count == 1)
        #expect(RemoteBrowserMemory.chain(from: root, to: root).isEmpty)
        #expect(RemoteBrowserMemory.chain(from: root, to: URL(string: "smb://nas/Altro/X")!).isEmpty)
        #expect(RemoteBrowserMemory.chain(from: root, to: URL(string: "smb://other/Manga/X")!).isEmpty)
    }

    @Test("L'ultima posizione si ricorda per account")
    func remembersPerAccount() {
        guard let defaults = UserDefaults(suiteName: "RemoteBrowserMemoryTests-\(UUID().uuidString)") else {
            Issue.record("UserDefaults di prova non creato")
            return
        }
        let a = UUID(), b = UUID()
        let url = URL(string: "smb://nas/Manga")!
        RemoteBrowserMemory.setLastURL(url, forAccountID: a, defaults: defaults)
        #expect(RemoteBrowserMemory.lastURL(forAccountID: a, defaults: defaults) == url)
        #expect(RemoteBrowserMemory.lastURL(forAccountID: b, defaults: defaults) == nil)
    }
}
