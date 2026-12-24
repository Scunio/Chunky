import Foundation

/// An entry in a remote account's browsing hierarchy: either a folder to open or
/// a downloadable comic.
struct RemoteEntry: Identifiable, Hashable {
    let id = UUID()
    let title: String
    let isContainer: Bool
    let url: URL
    /// MIME type declared by the catalog for the download link (OPDS `type`), when it has one.
    var mimeType: String? = nil
    /// A book, not a comic, as far as the server can tell (Kavita's book libraries).
    var isTextBook: Bool = false
}

extension RemoteEntry {
    /// Folders first, then comics, each group by name the way Finder does ("Vol 2" before
    /// "Vol 10"). SMB and WebDAV list in whatever order the server returns, which on a NAS is
    /// often not alphabetical; OPDS-style catalogs keep their own order, which means something.
    static func sortedForBrowsing(_ entries: [RemoteEntry]) -> [RemoteEntry] {
        entries.sorted { lhs, rhs in
            if lhs.isContainer != rhs.isContainer { return lhs.isContainer }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }
}

/// The folder inside an SMB share where an account starts browsing and scanning.
enum SMBStartFolder {
    /// "/Manga\\English/" → "Manga/English"; empty for the share's root.
    static func normalized(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "/")
    }

    /// The account's root URL: `smb://host`, plus the start folder when there is one.
    static func rootURL(host: String, folder: String) -> URL? {
        var components = URLComponents()
        components.scheme = "smb"
        components.host = host
        let path = normalized(folder)
        if !path.isEmpty { components.path = "/" + path }
        return components.url
    }

    /// The start folder stored in an account's root URL.
    static func folder(inRootURL url: URL?) -> String {
        normalized(url?.path ?? "")
    }
}

/// Where the user last was inside an SMB account, so tapping the account again lands there
/// rather than at the top of the share. Kept per device (a NAS folder open on the iPad says
/// nothing about where the iPhone's user is).
enum RemoteBrowserMemory {
    private static func key(_ accountID: UUID) -> String { "remoteBrowserLastURL.\(accountID.uuidString)" }

    static func lastURL(forAccountID id: UUID, defaults: UserDefaults = .standard) -> URL? {
        defaults.string(forKey: key(id)).flatMap(URL.init(string:))
    }

    static func setLastURL(_ url: URL, forAccountID id: UUID, defaults: UserDefaults = .standard) {
        defaults.set(url.absoluteString, forKey: key(id))
    }

    /// The folders to open, in order, to get from `root` to `target` — empty when `target` is
    /// the root itself or isn't below it (the account's start folder changed, another host).
    static func chain(from root: URL, to target: URL) -> [URL] {
        guard root.scheme == target.scheme, root.host == target.host else { return [] }
        let base = root.pathComponents.filter { $0 != "/" }
        let full = target.pathComponents.filter { $0 != "/" }
        guard full.count > base.count, Array(full.prefix(base.count)) == base else { return [] }
        var result: [URL] = []
        var current = root
        for component in full.dropFirst(base.count) {
            current = current.appendingPathComponent(component)
            result.append(current)
        }
        return result
    }
}

/// Picks a file name that carries a comic extension. Catalog titles ("Absolute Wonder Woman v01")
/// usually have none, and the importer decides the format from the extension alone, so a
/// download named after the bare title was rejected as "Unsupported file format: .".
enum RemoteFileName {
    private static let mimeExtensions: [String: String] = [
        "application/x-cbz": "cbz", "application/vnd.comicbook+zip": "cbz", "application/zip": "cbz",
        "application/x-zip-compressed": "cbz",
        "application/x-cbr": "cbr", "application/vnd.comicbook-rar": "cbr", "application/x-rar-compressed": "cbr",
        "application/vnd.rar": "cbr", "application/x-rar": "cbr",
        "application/x-cb7": "cb7", "application/x-7z-compressed": "cb7",
        "application/x-cbt": "cbt", "application/x-tar": "cbt",
        "application/pdf": "pdf", "application/epub+zip": "epub"
    ]

    static func fileExtension(forMimeType mimeType: String?) -> String? {
        guard let mime = mimeType?.split(separator: ";").first?
            .trimmingCharacters(in: .whitespaces).lowercased() else { return nil }
        return mimeExtensions[mime]
    }

    private static func supportedExtension(of name: String) -> String? {
        let ext = (name as NSString).pathExtension.lowercased()
        return remoteComicExtensions.contains(ext) ? ext : nil
    }

    /// `name` unchanged when it already ends in a supported extension; otherwise the first
    /// usable of: the server's own file name (Content-Disposition / URL), the link's MIME type,
    /// the URL's last component.
    static func resolve(name: String, mimeType: String?, url: URL?, responseFileName: String?) -> String {
        let base = (name as NSString).lastPathComponent
        if supportedExtension(of: base) != nil { return base }
        let ext = responseFileName.flatMap(supportedExtension(of:))
            ?? fileExtension(forMimeType: mimeType)
            ?? url.flatMap { supportedExtension(of: $0.lastPathComponent) }
        guard let ext else { return base }
        return base.isEmpty ? "\(UUID().uuidString).\(ext)" : "\(base).\(ext)"
    }
}

/// File extensions recognized as comics when browsing a remote account, shared by every
/// `RemoteBrowsing` implementation (WebDAV, SMB, ...).
let remoteComicExtensions: Set<String> = Set(ComicFormat.supportedExtensions)

/// Wraps the continuation for `downloadFile`, connected to the task's completion handler only
/// after the task is created (the completion handler must be passed when the task is created,
/// before the continuation exists). @unchecked Sendable: it's written exactly once before
/// `task.resume()` and read only by the task's completion handler, which URLSession guarantees
/// to invoke at most once — no actual concurrent access even though the type doesn't prove it to the compiler.
private final class ContinuationHolder: @unchecked Sendable {
    var continuation: CheckedContinuation<URL, Error>?
    /// File name the server suggested for the download (Content-Disposition, else the URL).
    var responseFileName: String?
}

enum RemoteBrowsingError: LocalizedError {
    case invalidResponse
    case parsingFailed
    case unauthorized
    case downloadNotAllowed
    case unreadableChapter

    var errorDescription: String? {
        switch self {
        case .invalidResponse: return AppLocalization.localizedString("Il server non ha risposto correttamente.", comment: "Remote browsing error")
        case .parsingFailed: return AppLocalization.localizedString("Impossibile interpretare la risposta del server.", comment: "Remote browsing error")
        case .unauthorized: return AppLocalization.localizedString("Credenziali non valide.", comment: "Remote browsing error")
        case .downloadNotAllowed: return AppLocalization.localizedString("Il server non permette a questo utente di scaricare i file.", comment: "Remote browsing error")
        case .unreadableChapter: return AppLocalization.localizedString("Questo capitolo è diviso in più file che Chunky non può unire.", comment: "Remote browsing error")
        }
    }
}

protocol RemoteBrowsing {
    /// Lists the contents of a remote folder/collection. `url` is the account's root on the
    /// first call, or the URL of a subfolder returned by a previous entry.
    func listEntries(at url: URL, account: RemoteAccountEntity) async throws -> [RemoteEntry]

    /// Downloads a comic locally, returning the temporary URL of the downloaded file.
    func download(_ entry: RemoteEntry, account: RemoteAccountEntity) async throws -> URL
}

extension RemoteBrowsing {
    func authenticatedRequest(for url: URL, account: RemoteAccountEntity) -> URLRequest {
        var request = URLRequest(url: url)
        if let username = account.username, !username.isEmpty, let password = account.password {
            let credentials = "\(username):\(password)"
            if let data = credentials.data(using: .utf8) {
                request.setValue("Basic \(data.base64EncodedString())", forHTTPHeaderField: "Authorization")
            }
        }
        return request
    }

    /// Downloads the contents of `url` into a temporary file, propagating the account's credentials.
    /// Uses the completion-handler API (not URLSession's async one, available only from iOS15/macOS12)
    /// to stay compatible with the app's minimum target (iOS14/macOS11).
    func downloadFile(from url: URL, account: RemoteAccountEntity, suggestedName: String, mimeType: String? = nil) async throws -> URL {
        try await downloadFile(
            request: authenticatedRequest(for: url, account: account),
            username: account.username,
            password: account.password,
            suggestedName: suggestedName,
            mimeType: mimeType
        )
    }

    /// The same transfer for a client that builds its own request (its own authentication).
    /// `username`/`password` only answer HTTP authentication challenges; `forbidden` is the
    /// error for HTTP 403 when it means something more precise than a failed response.
    func downloadFile(
        request: URLRequest,
        username: String?,
        password: String?,
        suggestedName: String,
        mimeType: String? = nil,
        forbidden: RemoteBrowsingError = .invalidResponse
    ) async throws -> URL {
        let url = request.url
        let holder = ContinuationHolder()

        // Sessione condivisa: timeout, attesa connettività e auth Digest/NTLM
        // via challenge (vedi `RemoteSession`). Credenziali lette qui in modo
        // sincrono: dopo il primo `await` l'account non va più toccato.
        let task = RemoteSession.downloadTask(
            with: request,
            username: username,
            password: password
        ) { location, response, error in
            if let error = error {
                holder.continuation?.resume(throwing: error)
                return
            }
            if let http = response as? HTTPURLResponse, http.statusCode == 401 {
                holder.continuation?.resume(throwing: RemoteBrowsingError.unauthorized)
                return
            }
            if let http = response as? HTTPURLResponse, http.statusCode == 403 {
                holder.continuation?.resume(throwing: forbidden)
                return
            }
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let location = location else {
                holder.continuation?.resume(throwing: RemoteBrowsingError.invalidResponse)
                return
            }
            holder.responseFileName = http.suggestedFilename
            // The file at `location` is deleted right after the completion handler returns:
            // we move it synchronously before resolving the continuation.
            let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            do {
                try FileManager.default.moveItem(at: location, to: destination)
                holder.continuation?.resume(returning: destination)
            } catch {
                holder.continuation?.resume(throwing: error)
            }
        }

        let downloadItem = await MainActor.run { DownloadManager.shared.register(title: suggestedName, task: task) }

        let tempURL: URL
        do {
            tempURL = try await withCheckedThrowingContinuation { continuation in
                holder.continuation = continuation
                task.resume()
            }
        } catch {
            await MainActor.run { DownloadManager.shared.remove(downloadItem) }
            throw error
        }
        await MainActor.run { DownloadManager.shared.remove(downloadItem) }

        defer { try? FileManager.default.removeItem(at: tempURL) }
        let outputDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Chunky-Remote-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let fileName = RemoteFileName.resolve(
            name: suggestedName, mimeType: mimeType, url: url, responseFileName: holder.responseFileName
        )
        let finalDestination = outputDirectory.appendingPathComponent(fileName.isEmpty ? UUID().uuidString : fileName)
        do {
            try FileManager.default.moveItem(at: tempURL, to: finalDestination)
        } catch {
            try? FileManager.default.removeItem(at: outputDirectory)
            throw error
        }
        return finalDestination
    }
}

extension Error {
    /// A plain error/errno number ("Error code 1") means nothing to someone who isn't reading
    /// source code — this maps the network failures users actually hit while adding an account
    /// (wrong host, server down, no Local Network permission) to what to check, instead of
    /// just restating the failure.
    var chunkyFriendlyDescription: String {
        if let posixError = self as? POSIXError {
            switch posixError.code {
            case .EPERM:
                // EPERM dai socket SMB diretti vuol dire solo "il NAS ha detto no"
                // (TN3179): quasi sempre condivisione/utente/password sbagliati o
                // senza diritti, NON la privacy di sistema. Niente tasti né menzioni
                // alle Impostazioni qui: il blocco Rete locale ha già il suo banner
                // dedicato quando il preflight lo conferma, e il deep-link aprirebbe
                // comunque la pagina vuota dell'app (il toggle sta sotto Privacy
                // e sicurezza, non raggiungibile via API). Si punta a Modifica
                // account, l'unica azione davvero utile.
                return AppLocalization.localizedString("Accesso negato dal NAS. Controlla condivisione, nome utente e password (Account → Modifica).", comment: "NAS connection error")
            case .ETIMEDOUT:
                return AppLocalization.localizedString("Il server non ha risposto in tempo. Verifica che sia acceso e sulla stessa rete.", comment: "Network connection error")
            case .ECONNREFUSED:
                return AppLocalization.localizedString("Il server ha rifiutato la connessione. Controlla indirizzo e porta.", comment: "Network connection error")
            case .ENETUNREACH, .EHOSTUNREACH, .ENETDOWN:
                return AppLocalization.localizedString("Impossibile raggiungere il server. Verifica di essere sulla stessa rete Wi-Fi/LAN.", comment: "Network connection error")
            default:
                break
            }
        }
        if let urlError = self as? URLError {
            switch urlError.code {
            case .cannotFindHost, .cannotConnectToHost:
                return AppLocalization.localizedString("Impossibile raggiungere il server. Controlla l'indirizzo e che sia acceso.", comment: "Network connection error")
            case .timedOut:
                return AppLocalization.localizedString("Il server non ha risposto in tempo. Verifica che sia acceso e sulla stessa rete.", comment: "Network connection error")
            case .notConnectedToInternet, .networkConnectionLost:
                return AppLocalization.localizedString("Nessuna connessione di rete. Verifica il Wi-Fi/LAN.", comment: "Network connection error")
            default:
                break
            }
        }
        if let cloud = self as? CloudError { return cloud.localizedDescription }
        return AppLocalization.userFacingError(self)
    }

    /// SOSPETTO blocco privacy "Rete locale", non conferma: EPERM dai socket SMB
    /// diretti è ambiguo (blocco di sistema OPPURE rifiuto del server). Usato solo
    /// per il flag EPERM= nei log diagnostici; la UI non ci costruisce più banner
    /// né tasti (vedi `chunkyFriendlyDescription`).
    var isLocalNetworkDenied: Bool {
        (self as? POSIXError)?.code == .EPERM
    }
}

enum RemoteBrowsingFactory {
    static func makeBrowser(for kind: RemoteAccountKind) -> RemoteBrowsing {
        switch kind {
        case .opds: return OPDSClient()
        case .webdav: return WebDAVClient()
        case .smb: return SMBClient()
        case .komga: return KomgaClient()
        case .jellyfin: return JellyfinClient()
        case .kavita: return KavitaClient()
        case .dropbox: return DropboxClient()
        case .onedrive: return OneDriveClient()
        case .folder: return FolderSource()
        }
    }
}
