import Foundation
import CoreData

extension LibraryViewModel {
    /// Collapses records that point to the same file. There are two sources for these: overlapping
    /// scans (now serialized, but duplicates already created remain) and the two devices —
    /// iPad and Mac each create their own `ComicEntity` for the same file in the iCloud
    /// container, and CloudKit syncs both records.
    ///
    /// NEVER touches the files: there's only one file, and it's the one the duplicate records share.
    ///
    /// Convergenza deterministica, non finestra temporale: il superstite è scelto con
    /// `ComicEntity.precedesAsSurvivor` (identico su ogni device) e il progresso con last-writer-wins su
    /// `dateLastOpened` (vedi `absorbLoser`) — a parità di orologio vince la pagina più avanzata, così
    /// due device convergono allo stesso valore anche con gli orologi sfasati. Fondere subito è
    /// sicuro proprio perché il merge è LWW: un progresso più fresco che arriva dopo dal mirror
    /// vince comunque al giro successivo, invece di restare schiacciato da un `max()`.
    ///
    /// Backstop contro i duplicati da mirror: senza vincolo di unicità (vietato da CloudKit,
    /// errore 134060) due device possono registrare lo stesso file prima di vedersi via sync.
    /// La dedup li collassa con convergenza deterministica (vedi sotto).
    ///
    /// `awaitRemoteProgress` (solo dal passo dedicato, mai da import/rebuild/test) attende in
    /// modo limitato il sync esplicito prima di fondere, così il merge vede il progresso
    /// fresco in volo invece di fotografare il vecchio. Sempre fuori dal main thread.
    @discardableResult
    func deduplicateComics(in context: NSManagedObjectContext, awaitRemoteProgress: Bool = false) -> Int {
        var paths: [String] = []
        context.performAndWait {
            paths = duplicateRelativePaths(in: context) ?? []
        }
        guard !paths.isEmpty else { return 0 }
        if awaitRemoteProgress, !Thread.isMainThread {
            Self.waitForRemoteProgress(in: context)
        }
        var collapsed = 0
        context.performAndWait {
            guard !paths.isEmpty else { return }

            let request = ComicEntity.fetchRequest()
            // Remote-account comics never take part: their `relativePath` is only unique on
            // this device, so an iCloud comic synced from another device can share it — and
            // merging the two would delete one of them (and its progress).
            request.predicate = NSPredicate(format: "relativePath IN %@ AND sourceAccountID == nil", paths)
            // The scanning context lives as long as the app and may already have these objects in
            // memory from a previous pass: without forcing a refresh, the merge would read the
            // old values and throw away reading progress that arrived from CloudKit in the meantime.
            request.shouldRefreshRefetchedObjects = true
            guard let comics = try? context.fetch(request) else { return }

            // Grouped by folder too: a comic kept on this device and an iCloud one may share a name
            // and be two different files — merging them would delete one comic outright.
            let groups = Dictionary(grouping: comics) { DuplicateKey(path: $0.relativePath ?? "", storedOnDevice: $0.isStoredOnDevice) }
            for (key, group) in groups where group.count > 1 {
                let path = key.path
                // Niente grazia temporale sui letti di recente: era un livelock — ogni fetch del
                // sync esplicito scrive un `dateLastOpened` fresco su ogni duplicato, quindi il
                // gruppo risultava "recente" per sempre e non si fondeva mai. La freschezza è già
                // garantita da `waitForRemoteProgress` qui sopra, e il merge LWW sotto rende sicura
                // la fusione immediata (il più fresco vince comunque, anche se arriva dopo).
                let ordered = group.sorted(by: ComicEntity.precedesAsSurvivor)
                guard let survivor = ordered.first else { continue }
                for loser in ordered.dropFirst() {
                    let survivorBefore = survivor.lastReadPage
                    let loserPage = loser.lastReadPage
                    survivor.absorbLoser(loser, protection: protection)
                    if survivor.lastReadPage != survivorBefore {
                        DiagnosticLog.log("Deduplica: \"\(path)\" pagina \(survivorBefore + 1)->\(survivor.lastReadPage + 1) ereditata dal record scartato (aveva \(loserPage + 1))")
                    }
                    let identifier = loser.objectID.uriRepresentation().absoluteString
                    context.delete(loser)
                    collapsed += 1
                    ComicTextIndex.deleteIndex(forComicIdentifier: identifier)
                }
                // No per-group line: a fresh device merged 87 of them in one go. The total below
                // is enough; a page inherited from a duplicate (data that changes) still logs above.
            }

            if collapsed > 0 { try? context.save() }
        }
        if collapsed > 0 {
            DiagnosticLog.log("Deduplica libreria: rimossi \(collapsed) record duplicati")
        }
        return collapsed
    }

    /// Attesa limitata del sync esplicito prima di fondere: il merge deve vedere il
    /// progresso fresco in volo, altrimenti lo fotografa vecchio e il save del dedup —
    /// più recente — lo riesporta via mirror sopra il fresco (last-writer-wins).
    /// Scade sempre: alla scadenza si procede comunque e il fetch in corso guarisce dopo.
    private static let dedupRemoteFetchTimeout: TimeInterval = 12

    private static func waitForRemoteProgress(in context: NSManagedObjectContext) {
        let done = DispatchGroup()
        done.enter()
        RemoteProgressSync.fetchAndApply(in: context, force: true) { _ in done.leave() }
        if done.wait(timeout: .now() + dedupRemoteFetchTimeout) == .timedOut {
            DiagnosticLog.log("Deduplica: fetch progressi oltre i \(Int(dedupRemoteFetchTimeout))s, procedo comunque")
        }
    }

    static let seriesDerivationVersionKey = "seriesDerivationVersion"
    /// Bumped when `deriveSeriesName` learns new patterns (2: "N - Title", "Part N"; 3: "c01", "01.", "00A -", "v1 Title").
    static let seriesDerivationVersion = 3

    /// Recomputes the series for comics that still lack one. `seriesName` is written only once,
    /// at import time: without this pass, improving series-name inference wouldn't change
    /// anything for comics already in the library, which would remain in "Other comics".
    ///
    /// Only touches records with an empty series: anyone who picked a group by hand (see
    /// `applyGroup` in `LibraryView`) has a populated `seriesName` and must not be overwritten —
    /// whereas anyone who left it "automatic" has exactly `nil`, and that's what gets recomputed here.
    ///
    /// Once per improvement of the inference (`seriesDerivationVersion`), comics whose series is
    /// exactly what the previous inference produced are recomputed too: "Saga 1 - Chapter One"
    /// was filed under "Saga 1 - Chapter One" and would stay alone there. A name the user picked
    /// doesn't match that by construction (or did they pick the same, in which case it's what
    /// the inference gave them).
    @discardableResult
    func backfillSeriesNames(in context: NSManagedObjectContext, defaults: UserDefaults = .standard) -> Int {
        var filled = 0
        let rederive = defaults.integer(forKey: Self.seriesDerivationVersionKey) < Self.seriesDerivationVersion
        context.performAndWait {
            let request = ComicEntity.fetchRequest()
            if !rederive {
                request.predicate = NSPredicate(format: "seriesName == nil OR seriesName == %@", "")
            }
            guard let comics = try? context.fetch(request), !comics.isEmpty else { return }

            for comic in comics {
                let fallback = comic.title ?? ((comic.relativePath ?? "") as NSString).deletingPathExtension
                if let current = comic.seriesName, !current.isEmpty {
                    guard current == Self.legacyDerivedSeriesName(fromFallbackTitle: fallback),
                          let series = Self.deriveSeriesName(fromFallbackTitle: fallback),
                          series != current else { continue }
                    comic.seriesName = series
                    filled += 1
                    continue
                }
                guard let series = Self.deriveSeriesName(fromFallbackTitle: fallback) else { continue }
                comic.seriesName = series
                filled += 1
            }

            filled += assignSeriesByCommonWords(in: context)
            if filled > 0 { try? context.save() }
        }
        if rederive { defaults.set(Self.seriesDerivationVersion, forKey: Self.seriesDerivationVersionKey) }
        if filled > 0 {
            DiagnosticLog.log("Serie dedotta per \(filled) fumetti che ne erano privi")
        }
        return filled
    }

    /// What the file name alone can't give: comics still without a series are joined by the words
    /// their titles share at the start (see `SeriesClustering`), or to an existing series their
    /// title starts with. To be called from inside `context.performAndWait`.
    private func assignSeriesByCommonWords(in context: NSManagedObjectContext) -> Int {
        let request = ComicEntity.fetchRequest()
        request.predicate = NSPredicate(format: "seriesName == nil OR seriesName == %@", "")
        guard let pending = try? context.fetch(request), !pending.isEmpty else { return 0 }

        let namesRequest = NSFetchRequest<NSDictionary>(entityName: "ComicEntity")
        namesRequest.resultType = .dictionaryResultType
        namesRequest.propertiesToFetch = ["seriesName"]
        namesRequest.returnsDistinctResults = true
        namesRequest.predicate = NSPredicate(format: "seriesName != nil AND seriesName != %@", "")
        let existing = ((try? context.fetch(namesRequest)) ?? []).compactMap { $0["seriesName"] as? String }

        let titles = pending.map { $0.title ?? (($0.relativePath ?? "") as NSString).deletingPathExtension }
        let assigned = SeriesClustering.series(forTitles: titles, existingSeries: existing)
        for (index, series) in assigned { pending[index].seriesName = series }
        return assigned.count
    }

    /// Only the paths with more than one record, read as dictionaries: loading all the
    /// `ComicEntity` objects would mean pulling the covers of the entire library into memory on every pass.
    private func duplicateRelativePaths(in context: NSManagedObjectContext) -> [String]? {
        let request = NSFetchRequest<NSDictionary>(entityName: "ComicEntity")
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["relativePath", "storedOnDevice"]
        // Same exclusion as `deduplicateComics`: remote-account records are never duplicates.
        request.predicate = NSPredicate(format: "sourceAccountID == nil")
        guard let rows = try? context.fetch(request) else { return nil }

        var counts: [DuplicateKey: Int] = [:]
        for row in rows {
            guard let path = row["relativePath"] as? String, !path.isEmpty else { continue }
            let onDevice = (row["storedOnDevice"] as? NSNumber)?.boolValue == true
            counts[DuplicateKey(path: path, storedOnDevice: onDevice), default: 0] += 1
        }
        return Array(Set(counts.filter { $0.value > 1 }.map(\.key.path)))
    }
}

/// A file is identified by its name *and* its folder: the device's or the shared library's.
private struct DuplicateKey: Hashable {
    let path: String
    let storedOnDevice: Bool
}
