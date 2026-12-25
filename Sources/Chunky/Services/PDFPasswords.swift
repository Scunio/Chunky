import CryptoKit
import Foundation

/// The passwords typed for protected PDFs, kept in the keychain. A file is recognised by its
/// content (size, start and end), so it keeps its password when renamed, moved or copied.
enum PDFPasswords {
    static func opens(_ url: URL, with password: String) -> Bool {
        #if os(tvOS)
        return (try? CGPDFPageProvider(fileURL: url, password: password)) != nil
        #else
        return (try? PDFPageProvider(fileURL: url, password: password)) != nil
        #endif
    }

    static func password(for url: URL) -> String? {
        account(for: url).flatMap(KeychainStore.password(forAccount:))
    }

    /// `false` when the keychain refused it.
    static func save(_ password: String, for url: URL) -> Bool {
        guard let account = account(for: url) else { return false }
        return KeychainStore.savePassword(password, forAccount: account).ok
    }

    static func account(for url: URL) -> UUID? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let size = try? file.seekToEnd(), (try? file.seek(toOffset: 0)) != nil else { return nil }
        var hash = SHA256()
        hash.update(data: Data("pdf \(size)".utf8))
        hash.update(data: (try? file.read(upToCount: 4096)) ?? Data())
        guard (try? file.seek(toOffset: size > 4096 ? size - 4096 : 0)) != nil else { return nil }
        hash.update(data: (try? file.read(upToCount: 4096)) ?? Data())
        let bytes = Array(hash.finalize())
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}
