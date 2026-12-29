import Foundation
import Metadata
import Observability
import Persistence

// MARK: - ScanCoordinator

/// Orchestrates a single scan pass over a set of library roots.
///
/// - Parallelism is capped at `min(ProcessInfo.activeProcessorCount, 4)`.
/// - Cooperatively cancellable: cancelling the owning `Task` stops gracefully.
actor ScanCoordinator {
    // MARK: - Dependencies

    // `ScanCoordinator+Import.swift`, `ScanCoordinator+CueMarkers.swift` and
    // `ScanCoordinator+TagMap.swift` use some of these, so those are internal
    // rather than private.
    let database: Database
    let trackRepo: TrackRepository
    let artistRepo: ArtistRepository
    let albumRepo: AlbumRepository
    let lyricsRepo: LyricsRepository
    let coverArtCache: CoverArtCache
    private let libraryRootRepo: LibraryRootRepository
    private let changeDetector: ChangeDetector
    let tagReader: TagReader
    private let settingsRepo: SettingsRepository
    private let relinker: TrackRelinker
    let log = AppLogger.make(.library)

    // MARK: - Init

    init(database: Database) {
        self.database = database
        self.trackRepo = TrackRepository(database: database)
        self.artistRepo = ArtistRepository(database: database)
        self.albumRepo = AlbumRepository(database: database)
        self.lyricsRepo = LyricsRepository(database: database)
        self.coverArtCache = CoverArtCache.make(database: database)
        self.libraryRootRepo = LibraryRootRepository(database: database)
        self.changeDetector = ChangeDetector()
        self.tagReader = TagReader()
        self.settingsRepo = SettingsRepository(database: database)
        self.relinker = TrackRelinker(trackRepo: self.trackRepo)
    }

    // MARK: - Scan

    /// Performs a scan over `roots` and emits progress via `yield`.
    ///
    /// - Parameters:
    ///   - roots: Resolved root URLs to scan.
    ///   - mode:  `.quick` checks mtime/size; `.full` re-reads every file.
    ///   - yield: Closure to send progress events back to the caller.
    func scan(
        roots: [(url: URL, rootID: Int64)],
        mode: ScanMode,
        yield emit: @escaping @Sendable (ScanProgress) -> Void
    ) async {
        let start = ContinuousClock.now
        var counts = ScanCounts()

        emit(.started(rootCount: roots.count))
        self.log.debug("scan.start", ["roots": roots.count, "mode": "\(mode)"])

        guard await self.seedChangeDetector(roots: roots, start: start, emit: emit) else { return }

        let supported = TagReader.supportedExtensions
        let concurrency = min(ProcessInfo.processInfo.activeProcessorCount, 4)

        let iCloudDownload = await self.readICloudDownloadSetting()
        let settings = WalkSettings(supported: supported, concurrency: concurrency, iCloudDownload: iCloudDownload)

        // The hidden tracks a new file may be re-linked to are read once (#647).
        await self.relinker.beginScan()
        let results = await self.walkAndImport(roots: roots, mode: mode, settings: settings, emit: emit)
        await self.relinker.endScan()

        self.log.debug("scan.walk.end", ["results": results.count])
        guard !Task.isCancelled else { return }

        for result in results {
            counts.add(result)
        }

        counts.removed = await self.disableRemovedTracks(emit: emit)
        await self.pruneOrphanAlbums()
        await self.attachCueMarkers(roots: roots)

        let elapsed = ContinuousClock.now - start
        self.log.debug("scan.end", [
            "inserted": counts.inserted, "updated": counts.updated, "removed": counts.removed,
            "skipped": counts.skipped, "errors": counts.errors,
        ])
        emit(.finished(ScanProgress.Summary(
            inserted: counts.inserted,
            updated: counts.updated,
            removed: counts.removed,
            skipped: counts.skipped,
            errors: counts.errors,
            duration: elapsed
        )))
    }

    // MARK: - Scan phases

    /// Seeds the change detector with the enabled tracks under `roots`.
    ///
    /// Uses a lightweight SQL projection (`fetchEnabledSeedInfo`) and memoizes
    /// parent-directory `realpath(3)` calls so 10,000 tracks in 500 folders
    /// issue ~500 syscalls instead of 10,000.
    ///
    /// - Returns: `false` when the library could not be read; the error and
    ///   the finished events are already emitted and the scan must stop.
    func seedChangeDetector(
        roots: [(url: URL, rootID: Int64)],
        start: ContinuousClock.Instant,
        emit: @Sendable (ScanProgress) -> Void
    ) async -> Bool {
        let seedRows: [TrackRepository.SeedInfo]
        do {
            seedRows = try await self.trackRepo.fetchEnabledSeedInfo()
        } catch {
            self.log.error("scan.seed_failed", ["error": String(reflecting: error)])
            emit(.error(url: nil, error: error))
            emit(.finished(ScanProgress.Summary(
                inserted: 0,
                updated: 0,
                removed: 0,
                skipped: 0,
                errors: 1,
                duration: ContinuousClock.now - start
            )))
            return false
        }

        let rootPaths: [String] = roots.compactMap { Self.canonicalPath($0.url.path) }
        let rootPathSet = Set(rootPaths)
        // Parent directories of roots, so a single-file root (#646) is still matched
        // when its enclosing folder is not itself inside any root.
        let rootParentDirs: Set<String> = Set(rootPaths.compactMap { root in
            guard let slash = root.lastIndex(of: "/"), slash != root.startIndex else { return nil }
            return String(root[..<slash])
        })

        enum ParentMatch {
            case inside
            case checkFile(canonicalParent: String)
            case outside
        }

        // Fast single-root prefix cache: for each directory parent, store whether
        // children are unconditionally inside, unconditionally outside, or need a
        // single-file-root check. A 1-entry MRU byte buffer catches consecutive
        // rows in the same folder with zero String allocations or Dictionary lookups.
        var parentCache: [String: ParentMatch] = [:]
        parentCache.reserveCapacity(512)
        var lastParentBytes: [UInt8] = []
        lastParentBytes.reserveCapacity(128)
        var lastParentMatch: ParentMatch = .outside
        var knownFiles: [ChangeDetector.KnownFile] = []
        knownFiles.reserveCapacity(seedRows.count)

        for row in seedRows {
            let urlStr = row.fileURL
            let inside: Bool
            if urlStr.hasPrefix("file:///") && !urlStr.utf8.contains(0x25) {
                let rawParent = urlStr.utf8.withContiguousStorageIfAvailable { buf -> (start: Int, end: Int)? in
                    guard let base = buf.baseAddress else { return nil }
                    let start = 7 // index of leading '/' after "file://"
                    var slash = buf.count - 1
                    while slash > start {
                        if base[slash] == 0x2F { return (start, slash) }
                        slash -= 1
                    }
                    return nil
                }
                if let maybeRange = rawParent, let range = maybeRange {
                    let parentLen = range.end - range.start
                    let sameAsLast = parentLen == lastParentBytes.count && urlStr.utf8.withContiguousStorageIfAvailable { buf -> Bool in
                        guard let base = buf.baseAddress else { return false }
                        return lastParentBytes.withUnsafeBufferPointer { lp in
                            guard let lpBase = lp.baseAddress else { return false }
                            return memcmp(base + range.start, lpBase, parentLen) == 0
                        }
                    } ?? false
                    let match: ParentMatch
                    if sameAsLast {
                        match = lastParentMatch
                    } else {
                        let parentStr = urlStr.utf8.withContiguousStorageIfAvailable { buf -> String in
                            guard let base = buf.baseAddress else { return "" }
                            return String(decoding: UnsafeBufferPointer(start: base + range.start, count: parentLen), as: UTF8.self)
                        } ?? ""
                        if let cached = parentCache[parentStr] {
                            match = cached
                        } else {
                            let canonicalParent = Self.canonicalPath(parentStr) ?? parentStr
                            if rootPaths.contains(where: {
                                $0 == canonicalParent || LibraryRoot.directory($0, contains: canonicalParent)
                            }) {
                                match = .inside
                            } else if rootParentDirs.contains(canonicalParent) {
                                match = .checkFile(canonicalParent: canonicalParent)
                            } else {
                                match = .outside
                            }
                            parentCache[parentStr] = match
                        }
                        lastParentBytes.removeAll(keepingCapacity: true)
                        urlStr.utf8.withContiguousStorageIfAvailable { buf in
                            guard let base = buf.baseAddress else { return }
                            lastParentBytes.append(contentsOf: UnsafeBufferPointer(start: base + range.start, count: parentLen))
                        }
                        lastParentMatch = match
                    }
                    switch match {
                    case .inside:
                        inside = true
                    case .outside:
                        inside = false
                    case let .checkFile(canonicalParent):
                        let fileName = urlStr.utf8.withContiguousStorageIfAvailable { buf -> String in
                            guard let base = buf.baseAddress else { return "" }
                            let start = range.end + 1
                            return String(decoding: UnsafeBufferPointer(start: base + start, count: buf.count - start), as: UTF8.self)
                        } ?? ""
                        let trackPath = canonicalParent == "/" ? "/\(fileName)" : "\(canonicalParent)/\(fileName)"
                        inside = rootPathSet.contains(trackPath)
                    }
                } else {
                    guard let rawPath = Self.filePath(fromURLString: urlStr) else { continue }
                    let trackPath = Self.canonicalPath(rawPath) ?? rawPath
                    inside = rootPaths.contains { $0 == trackPath || LibraryRoot.directory($0, contains: trackPath) }
                }
            } else {
                guard let rawPath = Self.filePath(fromURLString: urlStr) else { continue }
                let trackPath: String
                if let slash = rawPath.lastIndex(of: "/"), slash != rawPath.startIndex {
                    let parent = String(rawPath[..<slash])
                    let fileName = rawPath[rawPath.index(after: slash)...]
                    let canonicalParent = Self.canonicalPath(parent) ?? parent
                    trackPath = canonicalParent == "/" ? "/\(fileName)" : "\(canonicalParent)/\(fileName)"
                } else {
                    trackPath = Self.canonicalPath(rawPath) ?? rawPath
                }
                inside = rootPaths.contains { $0 == trackPath || LibraryRoot.directory($0, contains: trackPath) }
            }
            if inside {
                knownFiles.append(ChangeDetector.KnownFile(
                    url: urlStr,
                    mtime: row.fileMtime,
                    size: row.fileSize,
                    hasTagMap: row.hasTagMap
                ))
            }
        }
        await self.changeDetector.seed(knownFiles)
        return true
    }

    /// Fast path extracting a POSIX path from a `file://` URL string without
    /// constructing `Foundation.URL` for every row.
    private static func filePath(fromURLString string: String) -> String? {
        guard string.hasPrefix("file://") else {
            return URL(string: string)?.path
        }
        let rest = string.dropFirst("file://".count)
        guard rest.hasPrefix("/") else {
            return URL(string: string)?.path
        }
        if !rest.utf8.contains(0x25) { // '%'
            return String(rest)
        }
        return String(rest).removingPercentEncoding ?? URL(string: string)?.path
    }

    /// Reads the opt-in iCloud download setting; a failed read counts as off.
    private func readICloudDownloadSetting() async -> Bool {
        // ADR-004 audit H7: opt-in iCloud download for placeholder files.
        // A failed read is indistinguishable from the setting being off, so
        // iCloud placeholders are skipped with no reason given (#492).
        var iCloudDownload = false
        do {
            iCloudDownload = try await self.settingsRepo.get(Bool.self, for: "library.icloudDownload") ?? false
        } catch {
            self.log.warning("scan.setting.readFailed", [
                "key": "library.icloudDownload",
                "error": String(reflecting: error),
            ])
        }
        return iCloudDownload
    }

    /// Batch size for folding parsed files into a single SQLite write transaction.
    private static let importBatchSize = 128

    /// Walks every root and imports each file found, parsing tags up to
    /// `settings.concurrency` at a time and flushing ready-to-import files in
    /// batches via `TrackImporter.importBatch`.
    private func walkAndImport(
        roots: [(url: URL, rootID: Int64)],
        mode: ScanMode,
        settings: WalkSettings,
        emit: @escaping @Sendable (ScanProgress) -> Void
    ) async -> [ImportResult] {
        let supported = settings.supported
        let concurrency = settings.concurrency
        let iCloudDownload = settings.iCloudDownload
        let importer = TrackImporter(
            artistRepo: self.artistRepo,
            albumRepo: self.albumRepo,
            trackRepo: self.trackRepo,
            lyricsRepo: self.lyricsRepo,
            coverArtCache: self.coverArtCache
        )

        enum PrepareOutcome: Sendable {
            case ready(file: ScannedFile, tags: TrackTags, existingTrack: Track?, bookmark: Data?)
            case finished(ImportResult)
        }

        return await withTaskGroup(
            of: PrepareOutcome.self,
            returning: [ImportResult].self
        ) { group in
            var inFlight = 0
            var collected: [ImportResult] = []
            var pending: [(file: ScannedFile, tags: TrackTags, existingTrack: Track?, bookmark: Data?)] = []
            pending.reserveCapacity(Self.importBatchSize)
            var walked = 0

            func flushPending() async {
                guard !pending.isEmpty else { return }
                let batch = pending
                pending.removeAll(keepingCapacity: true)
                let results = await self.importPreparedBatch(batch, importer: importer, emit: emit)
                collected.append(contentsOf: results)
            }

            rootLoop: for root in roots {
                for await fileURL in FileWalker.walk(
                    root.url,
                    supportedExtensions: supported,
                    iCloudDownload: iCloudDownload
                ) {
                    if Task.isCancelled {
                        break rootLoop
                    }
                    walked += 1
                    emit(.walking(currentPath: fileURL.path, walked: walked))

                    if inFlight >= concurrency {
                        if let outcome = await group.next() {
                            inFlight -= 1
                            switch outcome {
                            case let .ready(file, tags, existingTrack, bookmark):
                                pending.append((file, tags, existingTrack, bookmark))
                                if pending.count >= Self.importBatchSize {
                                    await flushPending()
                                }
                            case let .finished(result):
                                collected.append(result)
                            }
                        }
                    }

                    inFlight += 1
                    let url = fileURL
                    let scanMode = mode
                    group.addTask(priority: .utility) {
                        switch await self.prepareOne(url: url, mode: scanMode, emit: emit) {
                        case let .ready(file, tags, existingTrack, bookmark):
                            return .ready(file: file, tags: tags, existingTrack: existingTrack, bookmark: bookmark)
                        case let .finished(result):
                            return .finished(result)
                        }
                    }
                }
                if Task.isCancelled {
                    break
                }
            }

            for await outcome in group {
                switch outcome {
                case let .ready(file, tags, existingTrack, bookmark):
                    pending.append((file, tags, existingTrack, bookmark))
                    if pending.count >= Self.importBatchSize {
                        await flushPending()
                    }
                case let .finished(result):
                    collected.append(result)
                }
            }
            await flushPending()
            return collected
        }
    }

    private enum PrepareFileResult: Sendable {
        case ready(file: ScannedFile, tags: TrackTags, existingTrack: Track?, bookmark: Data?)
        case finished(ImportResult)
    }

    private func prepareOne(
        url: URL,
        mode: ScanMode,
        emit: @Sendable (ScanProgress) -> Void
    ) async -> PrepareFileResult {
        guard !Task.isCancelled else { return .finished(.skipped) }

        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = Int64(values?.fileSize ?? 0)
        let mtime = Int64(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)
        let file = ScannedFile(url: url, size: size, mtime: mtime)

        let status = await self.changeDetector.check(url: url, mtime: mtime, size: size)
        if mode == .quick, status == .unchanged || status == .unchangedWithoutTagMap {
            if status == .unchangedWithoutTagMap {
                await self.backfillTagMap(url: url)
            }
            emit(.processed(url: url, outcome: .skippedUnchanged))
            return .finished(.skipped)
        }

        let tags: TrackTags
        do {
            tags = try self.tagReader.read(from: url)
        } catch {
            self.log.error("scan.tag_read_failed", ["url": url.path, "error": "\(error)"])
            emit(.error(url: url, error: error))
            return .finished(.error)
        }

        var existingTrack: Track?
        do {
            existingTrack = try await self.trackRepo.fetchOne(fileURL: url.absoluteString)
        } catch {
            self.log.error("scan.existing_lookup_failed", ["url": url.path, "error": String(reflecting: error)])
            emit(.error(url: url, error: error))
            return .finished(.error)
        }
        if existingTrack == nil {
            existingTrack = await self.relinker.relink(url: url, size: size, mtime: mtime)
        }
        if let ex = existingTrack, let exID = ex.id, ex.userEdited, ex.albumID != nil,
           let conflict = await self.resolveUserEditConflict(ex, exID: exID, tags: tags, file: file, emit: emit) {
            return .finished(conflict)
        }

        let bookmark = self.bookmark(for: url, existingTrack: existingTrack)
        return .ready(file: file, tags: tags, existingTrack: existingTrack, bookmark: bookmark)
    }

    private func importPreparedBatch(
        _ batch: [(file: ScannedFile, tags: TrackTags, existingTrack: Track?, bookmark: Data?)],
        importer: TrackImporter,
        emit: @Sendable (ScanProgress) -> Void
    ) async -> [ImportResult] {
        let requests = batch.map { item in
            TrackImporter.ImportRequest(
                url: item.file.url,
                bookmark: item.bookmark,
                tags: item.tags,
                fileMtime: item.file.mtime,
                fileSize: item.file.size,
                existing: .known(item.existingTrack)
            )
        }
        do {
            let ids = try await importer.importBatch(requests)
            var results: [ImportResult] = []
            results.reserveCapacity(batch.count)
            for (item, id) in zip(batch, ids) {
                if item.existingTrack == nil {
                    emit(.processed(url: item.file.url, outcome: .inserted(trackID: id)))
                    results.append(.inserted(id))
                } else {
                    emit(.processed(url: item.file.url, outcome: .updated(trackID: id)))
                    results.append(.updated(id))
                }
            }
            return results
        } catch {
            // Fall back to per-file imports so one bad track cannot sink the batch.
            var results: [ImportResult] = []
            results.reserveCapacity(batch.count)
            for item in batch {
                let res = await self.importAndReport(
                    file: item.file,
                    tags: item.tags,
                    existingTrack: item.existingTrack,
                    emit: emit
                )
                results.append(res)
            }
            return results
        }
    }

    /// Mark removed tracks
    ///
    /// - Returns: The number of tracks disabled.
    private func disableRemovedTracks(emit: @Sendable (ScanProgress) -> Void) async -> Int {
        var removed = 0
        guard !Task.isCancelled else { return removed }
        let removedURLs = await changeDetector.removedURLs()
        for urlString in removedURLs {
            do {
                guard let track = try await trackRepo.fetchOne(fileURL: urlString),
                      let id = track.id else { continue }
                var disabled = track
                disabled.disabled = true
                try await self.trackRepo.update(disabled)
                emit(.removed(trackID: id))
                removed += 1
            } catch {
                // The summary otherwise counts a removal that did not
                // happen, or misses one that should have (#492).
                self.log.warning("scan.removal.failed", [
                    "url": urlString,
                    "error": String(reflecting: error),
                ])
            }
        }
        return removed
    }

    /// Drop album rows no longer referenced by any track, e.g. compilation
    /// albums that regrouped from many split rows into one (#362), so stale
    /// empty albums do not linger after the fix lands. Best-effort.
    private func pruneOrphanAlbums() async {
        guard !Task.isCancelled else { return }
        do {
            _ = try await self.albumRepo.pruneOrphans()
        } catch {
            // Empty album rows linger in the grid; best effort, but the
            // reason belongs in the log (#492).
            self.log.warning("scan.pruneOrphans.failed", ["error": String(reflecting: error)])
        }
    }

    // MARK: - Per-file import

    /// Internal for `scanSingleFile` in `ScanCoordinator+Import.swift`.
    func importOne(
        url: URL,
        mode: ScanMode,
        emit: @Sendable (ScanProgress) -> Void
    ) async -> ImportResult {
        guard !Task.isCancelled else { return .skipped }

        // File attributes. Prefer the values the FileWalker enumerator already
        // prefetched onto this URL (size + mtime keys), so this is a cache hit
        // rather than a fresh stat(2) per file; resourceValues falls back to a
        // syscall only on a cache miss, so this never regresses. See #278.
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = Int64(values?.fileSize ?? 0)
        let mtime = Int64(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)
        let file = ScannedFile(url: url, size: size, mtime: mtime)

        // The check must run in every mode: it is also what marks the file
        // *visited*, and the removal pass disables every seeded URL that
        // was never visited. Running it only for quick scans meant a Full
        // Rescan re-imported each track and then marked the entire library
        // removed (ADR-081 invocation pass). Only the skip-unchanged
        // shortcut is quick-mode behaviour.
        let status = await changeDetector.check(url: url, mtime: mtime, size: size)
        if mode == .quick, status == .unchanged || status == .unchangedWithoutTagMap {
            if status == .unchangedWithoutTagMap {
                await self.backfillTagMap(url: url)
            }
            emit(.processed(url: url, outcome: .skippedUnchanged))
            return .skipped
        }

        // Read tags
        let tags: TrackTags
        do {
            tags = try self.tagReader.read(from: url)
        } catch {
            self.log.error("scan.tag_read_failed", ["url": url.path, "error": "\(error)"])
            emit(.error(url: url, error: error))
            return .error
        }

        // Check for conflict. A failed lookup must not read as "no such row":
        // that is what protects a user-edited track from being overwritten by
        // the scan, so the file is reported as an error and left alone (#481).
        var existingTrack: Track?
        do {
            existingTrack = try await self.trackRepo.fetchOne(fileURL: url.absoluteString)
        } catch {
            self.log.error("scan.existing_lookup_failed", ["url": url.path, "error": String(reflecting: error)])
            emit(.error(url: url, error: error))
            return .error
        }
        if existingTrack == nil {
            // New by path. A hidden track that is the same file gives it its
            // row, and with the row the listener's history with it (#647).
            existingTrack = await self.relinker.relink(url: url, size: size, mtime: mtime)
        }
        // A user-edited row whose album was pruned while it was hidden has no
        // album to keep: it takes the importer's path, which links one again.
        if let ex = existingTrack, let exID = ex.id, ex.userEdited, ex.albumID != nil,
           let conflict = await self.resolveUserEditConflict(ex, exID: exID, tags: tags, file: file, emit: emit) {
            return conflict
        }

        return await self.importAndReport(file: file, tags: tags, existingTrack: existingTrack, emit: emit)
    }

    /// Handles a file whose track row carries user-edited tags.
    ///
    /// - Returns: `.conflict` when the resolver keeps the user's tags, or
    ///   `nil` when the import must continue.
    private func resolveUserEditConflict(
        _ ex: Track,
        exID: Int64,
        tags: TrackTags,
        file: ScannedFile,
        emit: @Sendable (ScanProgress) -> Void
    ) async -> ImportResult? {
        let url = file.url
        let size = file.size
        let mtime = file.mtime
        let resolution = ConflictResolver.resolve(existingTrackID: exID, userEdited: true)
        if case let .conflict(trackID) = resolution {
            // The user has manually edited this track's tags so we don't
            // overwrite them, but we must still clear the disabled flag and
            // refresh file-level fields so the track becomes visible again.
            // Also set needs_conflict_review so the Tag Editor shows a banner.
            var updated = ex
            // Always sync fileMtime/fileSize so subsequent scans see a
            // matching mtime and don't re-process this file on every
            // startup. Without this, the conflict branch fires on every
            // launch for any track whose mtime changed before the
            // EditTransaction stamp was introduced.
            updated.fileSize = size
            updated.fileMtime = mtime
            // A changed file invalidates its transcode verdict (ADR-075)
            // even when the user's edited tags are being preserved.
            if mtime != ex.fileMtime {
                updated.clearProvenance()
            }
            if ex.disabled {
                updated.disabled = false
            }
            self.refreshTagMap(on: &updated, from: tags)
            // A re-linked row (#647) has no bookmark for its new place yet.
            if ex.fileBookmark == nil {
                updated.fileBookmark = self.bookmark(for: url, existingTrack: nil)
            }
            // Only raise the review flag when disk tags actually differ from
            // the DB values. A mtime-only change (e.g. app rewrote the file
            // but the tags are identical) is not a user-visible conflict.
            if Self.tagsDiffer(dbTrack: ex, diskTags: tags) {
                updated.needsConflictReview = true
            }
            // Only write the row when something actually changed. An
            // unconditional update here re-fires ValueObservation streams
            // (and the UI reloads behind them) on every FSEvents pass,
            // even when the pass was a metadata-only no-op.
            if updated != ex {
                do {
                    try await self.trackRepo.update(updated)
                } catch {
                    // The conflict banner and the refreshed file facts are
                    // both dropped, and the scan reports a conflict as
                    // though the row had been written (#492).
                    self.log.warning("scan.conflict.updateFailed", [
                        "track": trackID,
                        "error": String(reflecting: error),
                    ])
                }
            }
            emit(.processed(url: url, outcome: .conflict(trackID: trackID)))
            return .conflict(trackID)
        }
        return nil
    }

    /// Minting a security-scoped bookmark is an expensive per-file syscall.
    /// A known track (same file_url) already carries a valid bookmark for
    /// the same file, so reuse it and only mint a fresh one for genuinely
    /// new files (or a track that somehow lost its bookmark). A moved file
    /// arrives under a new path with no existing row, so it still gets a
    /// fresh bookmark. Stale-bookmark refresh stays on the edit path
    /// (MetadataEditService). See #278.
    ///
    /// Internal for `importAndReport` in `ScanCoordinator+Import.swift`.
    func bookmark(for url: URL, existingTrack: Track?) -> Data? {
        var bookmark = existingTrack?.fileBookmark
        if bookmark == nil {
            do {
                bookmark = try url.bookmarkData(
                    options: .withSecurityScope,
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
            } catch {
                // The row is imported without sandbox access, so playing it
                // later fails on permissions with no trace of this (#492).
                self.log.warning("scan.bookmark.mintFailed", [
                    "url": url.lastPathComponent,
                    "error": String(reflecting: error),
                ])
            }
        }
        return bookmark
    }

    /// Resolves any filesystem symlinks in `path` via `realpath(3)` and returns
    /// the canonical absolute form (e.g. `/var/...` → `/private/var/...` on
    /// macOS).  Returns `nil` if the path cannot be resolved (e.g. the file
    /// has been removed and no parent component exists).
    ///
    /// We use this rather than `URL.resolvingSymlinksInPath()` because the
    /// latter only normalizes when the target itself exists, which is an
    /// unreliable assumption when comparing roots against tracks whose files
    /// may have just been removed.
    private static func canonicalPath(_ path: String) -> String? {
        RootCoverage.canonicalPath(path)
    }
}
