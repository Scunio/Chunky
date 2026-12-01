import Foundation

/// A folder on this device as a comic source (a USB drive, an SD card, any folder in Files):
/// browsed like a server, and its comics read **where they are** — never copied into the
/// library. Progress, bookmarks and covers live in the library as for any other source.
///
/// Built on the remote-account machinery: the account is a `RemoteAccountEntity` of kind
/// `.folder`, its comics are remote comics (device-only rows, never in CloudKit). A comic's
/// `sourceRelativePath` is `chunky-folder://<account id>/<path inside the folder>`, so it stays
/// the same however the system mounts the drive next time.
///
/// The folder's security-scoped bookmark is kept on this device only (UserDefaults): it means
/// nothing on another device, where the account shows as not available.
///
/// A drive that's been unplugged makes its comics look missing: the library rebuild turns them
/// back into placeholders (as for any remote comic) — nothing is deleted, progress included —
/// and they open again once the drive is back.
struct FolderSource: RemoteBrowsing {
    static let scheme = "chunky-folder"

    enum FolderError: LocalizedError {
        case unavailable

        var errorDescription: String? {
            AppLocalization.localizedString(
                "La cartella non è raggiungibile: collega la chiavetta o la scheda e riprova.",
                comment: "Folder source not available"
            )
        }
    }

    // MARK: - Browsing

    func listEntries(at url: URL, account: RemoteAccountEntity) async throws -> [RemoteEntry] {
        guard let accountID = account.id, let root = Self.rootURL(accountID: accountID) else { throw FolderError.unavailable }
        let relative = url.scheme == Self.scheme ? Self.relativePath(of: url) : ""
        let folder = relative.isEmpty ? root : root.appendingPathComponent(relative, isDirectory: true)
        return try await Task.detached(priority: .userInitiated) {
            let contents = try FileManager.default.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
            let entries: [RemoteEntry] = contents.compactMap { item in
                let isFolder = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                let name = item.lastPathComponent
                let path = relative.isEmpty ? name : relative + "/" + name
                if isFolder {
                    return RemoteEntry(title: name, isContainer: true, url: Self.sourceURL(accountID: accountID, path: path))
                }
                guard ComicFormat(fileExtension: item.pathExtension) != nil else { return nil }
                return RemoteEntry(title: name, isContainer: false, url: Self.sourceURL(accountID: accountID, path: path))
            }
            return entries.sorted {
                if $0.isContainer != $1.isContainer { return $0.isContainer }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
        }.value
    }

    /// Never called for reading (comics open in place, see `ComicDownloadService`); kept for
    /// the protocol, returning the file itself.
    func download(_ entry: RemoteEntry, account: RemoteAccountEntity) async throws -> URL {
        guard let url = Self.fileURL(forSource: entry.url.absoluteString) else { throw FolderError.unavailable }
        return url
    }

    // MARK: - Source URLs

    static func sourceURL(accountID: UUID, path: String) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = accountID.uuidString.lowercased()
        components.path = "/" + path
        return components.url ?? URL(fileURLWithPath: "/")
    }

    /// The account's root, as stored in `serverURLString`.
    static func rootSourceURL(accountID: UUID) -> URL { sourceURL(accountID: accountID, path: "") }

    static func isFolderSource(_ string: String?) -> Bool {
        string?.hasPrefix(scheme + "://") ?? false
    }

    static func relativePath(of url: URL) -> String {
        let path = url.path
        return path.hasPrefix("/") ? String(path.dropFirst()) : path
    }

    /// The file a `chunky-folder://` source points to, nil when its folder isn't reachable on
    /// this device (drive unplugged, or the account was added on another device).
    static func fileURL(forSource source: String) -> URL? {
        guard isFolderSource(source), let url = URL(string: source),
              let host = url.host, let accountID = UUID(uuidString: host),
              let root = rootURL(accountID: accountID) else { return nil }
        let relative = relativePath(of: url)
        let file = relative.isEmpty ? root : root.appendingPathComponent(relative)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    // MARK: - Bookmarks (this device only)

    private static func bookmarkKey(_ accountID: UUID) -> String { "folderSourceBookmark_" + accountID.uuidString }

    /// Roots resolved this session, with their security scope open for as long as the app runs
    /// (the reader reads pages from them at any time).
    private static let lock = NSLock()
    nonisolated(unsafe) private static var resolvedRoots: [UUID: URL] = [:]

    /// Remembers the folder the user picked. `url` comes from the system picker, still inside
    /// its security scope.
    static func saveBookmark(for url: URL, accountID: UUID, defaults: UserDefaults = .standard) throws {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        #if os(macOS)
        let data = try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                        includingResourceValuesForKeys: nil, relativeTo: nil)
        #else
        let data = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        #endif
        defaults.set(data, forKey: bookmarkKey(accountID))
        lock.lock()
        resolvedRoots[accountID] = nil
        lock.unlock()
    }

    static func hasBookmark(accountID: UUID, defaults: UserDefaults = .standard) -> Bool {
        defaults.data(forKey: bookmarkKey(accountID)) != nil
    }

    static func removeBookmark(accountID: UUID, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: bookmarkKey(accountID))
        lock.lock()
        if let root = resolvedRoots.removeValue(forKey: accountID) { root.stopAccessingSecurityScopedResource() }
        lock.unlock()
    }

    /// The folder on this device, nil when there's no bookmark or the drive isn't mounted.
    static func rootURL(accountID: UUID, defaults: UserDefaults = .standard) -> URL? {
        lock.lock()
        defer { lock.unlock() }
        if let root = resolvedRoots[accountID] {
            if FileManager.default.fileExists(atPath: root.path) { return root }
            // Unplugged: resolve again next time, the drive may come back elsewhere.
            root.stopAccessingSecurityScopedResource()
            resolvedRoots[accountID] = nil
        }
        guard let data = defaults.data(forKey: bookmarkKey(accountID)) else { return nil }
        var isStale = false
        #if os(macOS)
        let options: URL.BookmarkResolutionOptions = [.withSecurityScope, .withoutUI]
        #else
        let options: URL.BookmarkResolutionOptions = [.withoutUI]
        #endif
        guard let url = try? URL(resolvingBookmarkData: data, options: options, relativeTo: nil, bookmarkDataIsStale: &isStale) else {
            return nil
        }
        _ = url.startAccessingSecurityScopedResource()
        guard FileManager.default.fileExists(atPath: url.path) else {
            url.stopAccessingSecurityScopedResource()
            return nil
        }
        if isStale {
            #if os(macOS)
            let fresh = try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                              includingResourceValuesForKeys: nil, relativeTo: nil)
            #else
            let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            #endif
            if let fresh { defaults.set(fresh, forKey: bookmarkKey(accountID)) }
        }
        resolvedRoots[accountID] = url
        return url
    }
}
