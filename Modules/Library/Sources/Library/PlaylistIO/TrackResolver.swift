import Foundation
import GRDB
import Observability
import Persistence
import SQLite3

/// Resolves playlist entries to library tracks via path → fuzzy metadata.
///
/// Strategy (in order):
///   1. Normalised `file://` URL match against `tracks.file_url`.
///   2. Absolute filesystem-path match (canonical mapping).
///   3. Filename match across the library (when path didn't resolve).
///   4. Fuzzy match by `artist + title` constrained by `±tolerance` seconds.
///   5. Unresolved.
public actor TrackResolver {
    private let trackRepo: TrackRepository
    private let log = AppLogger.make(.library)

    /// Creates a resolver that looks tracks up through `trackRepo`.
    public init(trackRepo: TrackRepository) {
        self.trackRepo = trackRepo
    }

    /// Resolves every entry of `payload`. Each entry lands in `matches` or
    /// `misses` with its index in the payload. `tolerance` is the duration
    /// window, in seconds, for the fuzzy metadata match.
    ///
    /// For multi-entry playlists (`entries.count > 1`), builds tiny query sets
    /// from the `M` entries and performs ONE lightweight `sqlite3_step` scan
    /// over the library, allocating only for actual matches while preserving
    /// exact step 1->2->3->4 precedence and duration-tolerance tie-breaking.
    public func resolve(_ payload: PlaylistPayload, tolerance: TimeInterval = 2.0) async -> Resolution {
        let entries = payload.entries
        guard entries.count > 1 else {
            return await self.resolveIndividually(entries, tolerance: tolerance)
        }

        // Precompute normalised lookup keys for the M query entries once.
        let query = BatchQuery(entries: entries)
        let index: BatchMatches
        do {
            index = try await self.trackRepo.database.read { db in
                try query.scan(db)
            }
        } catch {
            self.log.warning("playlist.import.lookupFailed", [
                "step": "batchIndex",
                "error": String(reflecting: error),
            ])
            return await self.resolveIndividually(entries, tolerance: tolerance)
        }

        var matches: [Resolution.Match] = []
        var misses: [Resolution.Miss] = []
        matches.reserveCapacity(entries.count)

        for idx in entries.indices {
            if let id = index.resolve(query.prepared[idx], tolerance: tolerance) {
                matches.append(Resolution.Match(entryIndex: idx, trackID: id))
            } else {
                misses.append(Resolution.Miss(entryIndex: idx, hint: entries[idx].hint))
            }
        }
        self.log.debug(
            "playlist.resolve",
            ["entries": entries.count, "matches": matches.count, "misses": misses.count]
        )
        return Resolution(matches: matches, misses: misses)
    }

    private func resolveIndividually(
        _ entries: [PlaylistPayload.Entry],
        tolerance: TimeInterval
    ) async -> Resolution {
        var matches: [Resolution.Match] = []
        var misses: [Resolution.Miss] = []
        for (idx, entry) in entries.enumerated() {
            if let id = await self.resolveEntry(entry, tolerance: tolerance) {
                matches.append(Resolution.Match(entryIndex: idx, trackID: id))
            } else {
                misses.append(Resolution.Miss(entryIndex: idx, hint: entry.hint))
            }
        }
        self.log.debug(
            "playlist.resolve",
            ["entries": entries.count, "matches": matches.count, "misses": misses.count]
        )
        return Resolution(matches: matches, misses: misses)
    }

    // MARK: - Query-driven O(N + M) batch resolver

    private struct PreparedEntry: Sendable {
        let url: String?
        let altURL: String?
        let filenameKey: String?
        let titleKey: String?
        let artistKey: String?
        let durationHint: TimeInterval?
    }

    private struct MetaCandidate: Sendable {
        let id: Int64
        let artistKey: String?
        let duration: Double
    }

    private struct BatchMatches: Sendable {
        let byURL: [String: Int64]
        let byFilename: [String: Int64]
        let byTitle: [String: [MetaCandidate]]

        func resolve(_ entry: PreparedEntry, tolerance: TimeInterval) -> Int64? {
            if let url = entry.url, let id = self.byURL[url] {
                return id
            }
            if let alt = entry.altURL, let id = self.byURL[alt] {
                return id
            }
            if let fname = entry.filenameKey, let id = self.byFilename[fname] {
                return id
            }
            if let titleKey = entry.titleKey,
               let candidates = self.byTitle[titleKey], !candidates.isEmpty {
                let filterArtist = entry.artistKey != nil
                if let target = entry.durationHint {
                    var bestID: Int64?
                    var bestDiff = Double.infinity
                    for c in candidates {
                        if filterArtist, c.artistKey != entry.artistKey { continue }
                        let diff = abs(c.duration - target)
                        if diff <= tolerance && diff < bestDiff {
                            bestDiff = diff
                            bestID = c.id
                        }
                    }
                    return bestID
                } else {
                    for c in candidates {
                        if filterArtist, c.artistKey != entry.artistKey { continue }
                        return c.id
                    }
                }
            }
            return nil
        }
    }

    private struct BatchQuery: Sendable {
        let prepared: [PreparedEntry]
        let wantedURLs: Set<String>
        let wantedFilenames: Set<String>
        let wantedTitles: Set<String>

        init(entries: [PlaylistPayload.Entry]) {
            var prepared: [PreparedEntry] = []
            prepared.reserveCapacity(entries.count)
            var wantedURLs: Set<String> = []
            var wantedFilenames: Set<String> = []
            var wantedTitles: Set<String> = []
            wantedURLs.reserveCapacity(entries.count)
            wantedFilenames.reserveCapacity(entries.count)
            wantedTitles.reserveCapacity(entries.count)

            for entry in entries {
                var normURL: String?
                var altNorm: String?
                var filenameKey: String?
                if let url = entry.absoluteURL {
                    let n = Self.nfc(url.absoluteString)
                    normURL = n
                    wantedURLs.insert(n)
                    let alt = Self.nfc(URL(fileURLWithPath: url.path).absoluteString)
                    if alt != n {
                        altNorm = alt
                        wantedURLs.insert(alt)
                    }
                    let fname = url.lastPathComponent
                    if !fname.isEmpty {
                        let fk = Self.asciiLower(Self.nfc(fname))
                        filenameKey = fk
                        wantedFilenames.insert(fk)
                    }
                }
                var titleKey: String?
                var artistKey: String?
                if let title = entry.titleHint, !title.isEmpty {
                    let tk = Self.asciiLower(Self.nfc(title))
                    titleKey = tk
                    wantedTitles.insert(tk)
                    if let artist = entry.artistHint, !artist.isEmpty {
                        artistKey = Self.asciiLower(Self.nfc(artist))
                    }
                }
                prepared.append(PreparedEntry(
                    url: normURL,
                    altURL: altNorm,
                    filenameKey: filenameKey,
                    titleKey: titleKey,
                    artistKey: artistKey,
                    durationHint: entry.durationHint
                ))
            }

            self.prepared = prepared
            self.wantedURLs = wantedURLs
            self.wantedFilenames = wantedFilenames
            self.wantedTitles = wantedTitles
        }

        func scan(_ db: GRDB.Database) throws -> BatchMatches {
            var byURL: [String: Int64] = [:]
            var byFilename: [String: Int64] = [:]
            var byTitle: [String: [MetaCandidate]] = [:]
            byURL.reserveCapacity(self.wantedURLs.count)
            byFilename.reserveCapacity(self.wantedFilenames.count)
            byTitle.reserveCapacity(self.wantedTitles.count)

            let needURL = !self.wantedURLs.isEmpty
            let needFilename = !self.wantedFilenames.isEmpty
            let needTitle = !self.wantedTitles.isEmpty

            let sql = """
                SELECT tracks.id, tracks.file_url, tracks.title, artists.name, tracks.duration, tracks.disabled
                FROM tracks
                LEFT JOIN artists ON artists.id = tracks.artist_id
                ORDER BY tracks.id
                """

            guard let conn = db.sqliteConnection else {
                let rows = try Row.fetchCursor(db, sql: sql)
                while let row = try rows.next() {
                    let id: Int64 = row[0]
                    let fileURL: String = row[1]
                    let disabled = (row[5] as Int64) != 0
                    if needURL {
                        let norm = Self.nfc(fileURL)
                        if self.wantedURLs.contains(norm), byURL[norm] == nil {
                            byURL[norm] = id
                        }
                    }
                    guard !disabled else { continue }
                    if needFilename, let slash = fileURL.lastIndex(of: "/") {
                        let tail = String(fileURL[fileURL.index(after: slash)...])
                        if !tail.isEmpty {
                            let fk = Self.asciiLower(Self.nfc(tail))
                            if self.wantedFilenames.contains(fk), byFilename[fk] == nil {
                                byFilename[fk] = id
                            }
                        }
                    }
                    if needTitle, let title: String = row[2], !title.isEmpty {
                        let tk = Self.asciiLower(Self.nfc(title))
                        if self.wantedTitles.contains(tk) {
                            let ak = (row[3] as String?).map { Self.asciiLower(Self.nfc($0)) }
                            byTitle[tk, default: []].append(MetaCandidate(id: id, artistKey: ak, duration: row[4]))
                        }
                    }
                }
                return BatchMatches(byURL: byURL, byFilename: byFilename, byTitle: byTitle)
            }

            var stmt: OpaquePointer?
            let rc = sqlite3_prepare_v2(conn, sql, -1, &stmt, nil)
            guard rc == SQLITE_OK, let stmt else {
                throw DatabaseError(resultCode: ResultCode(rawValue: rc), message: String(cString: sqlite3_errmsg(conn)))
            }
            defer { sqlite3_finalize(stmt) }

            // Reusable scratch buffer for ASCII-lowercased filename/title keys.
            var scratch: [UInt8] = []
            scratch.reserveCapacity(128)

            while true {
                let step = sqlite3_step(stmt)
                if step == SQLITE_ROW {
                    let id = sqlite3_column_int64(stmt, 0)
                    let disabled = sqlite3_column_int64(stmt, 5) != 0

                    if needURL || (!disabled && needFilename) {
                        if let urlPtr = sqlite3_column_text(stmt, 1) {
                            let urlLen = Int(sqlite3_column_bytes(stmt, 1))
                            if needURL {
                                let urlStr = Self.nfcUTF8(urlPtr, len: urlLen)
                                if self.wantedURLs.contains(urlStr), byURL[urlStr] == nil {
                                    byURL[urlStr] = id
                                }
                            }
                            if !disabled && needFilename {
                                var slash = urlLen - 1
                                while slash >= 0 && urlPtr[slash] != 0x2F { slash -= 1 }
                                if slash >= 0 && slash + 1 < urlLen {
                                    let fPtr = urlPtr + slash + 1
                                    let fLen = urlLen - slash - 1
                                    let fk = Self.asciiLowerNFCUTF8(fPtr, len: fLen, scratch: &scratch)
                                    if self.wantedFilenames.contains(fk), byFilename[fk] == nil {
                                        byFilename[fk] = id
                                    }
                                }
                            }
                        }
                    }

                    if !disabled && needTitle,
                       let titlePtr = sqlite3_column_text(stmt, 2) {
                        let titleLen = Int(sqlite3_column_bytes(stmt, 2))
                        if titleLen > 0 {
                            let tk = Self.asciiLowerNFCUTF8(titlePtr, len: titleLen, scratch: &scratch)
                            if self.wantedTitles.contains(tk) {
                                let artistKey: String?
                                if let aPtr = sqlite3_column_text(stmt, 3) {
                                    let aLen = Int(sqlite3_column_bytes(stmt, 3))
                                    artistKey = Self.asciiLowerNFCUTF8(aPtr, len: aLen, scratch: &scratch)
                                } else {
                                    artistKey = nil
                                }
                                let duration = sqlite3_column_double(stmt, 4)
                                byTitle[tk, default: []].append(MetaCandidate(id: id, artistKey: artistKey, duration: duration))
                            }
                        }
                    }
                } else if step == SQLITE_DONE {
                    break
                } else {
                    throw DatabaseError(resultCode: ResultCode(rawValue: step), message: String(cString: sqlite3_errmsg(conn)))
                }
            }
            return BatchMatches(byURL: byURL, byFilename: byFilename, byTitle: byTitle)
        }

        private static func nfc(_ s: String) -> String {
            s.utf8.allSatisfy({ $0 < 0x80 }) ? s : s.precomposedStringWithCanonicalMapping
        }

        private static func nfcUTF8(_ ptr: UnsafePointer<UInt8>, len: Int) -> String {
            let s = String(decoding: UnsafeBufferPointer(start: ptr, count: len), as: UTF8.self)
            for i in 0..<len where ptr[i] >= 0x80 {
                return s.precomposedStringWithCanonicalMapping
            }
            return s
        }

        /// Mirrors SQLite's ASCII-only `lower()` / `LIKE` case folding.
        private static func asciiLower(_ s: String) -> String {
            var hasUpper = false
            for b in s.utf8 where b >= 0x41 && b <= 0x5A {
                hasUpper = true
                break
            }
            guard hasUpper else { return s }
            let bytes = s.utf8.map { b in
                (b >= 0x41 && b <= 0x5A) ? (b | 0x20) : b
            }
            return String(decoding: bytes, as: UTF8.self)
        }

        private static func asciiLowerNFCUTF8(
            _ ptr: UnsafePointer<UInt8>,
            len: Int,
            scratch: inout [UInt8]
        ) -> String {
            var hasUpper = false
            var hasNonASCII = false
            for i in 0..<len {
                let b = ptr[i]
                if b >= 0x80 {
                    hasNonASCII = true
                    break
                }
                if b >= 0x41 && b <= 0x5A {
                    hasUpper = true
                }
            }
            if !hasNonASCII {
                if !hasUpper {
                    return String(decoding: UnsafeBufferPointer(start: ptr, count: len), as: UTF8.self)
                }
                scratch.removeAll(keepingCapacity: true)
                for i in 0..<len {
                    let b = ptr[i]
                    scratch.append((b >= 0x41 && b <= 0x5A) ? (b | 0x20) : b)
                }
                return String(decoding: scratch, as: UTF8.self)
            }
            let s = String(decoding: UnsafeBufferPointer(start: ptr, count: len), as: UTF8.self)
            return Self.asciiLower(s.precomposedStringWithCanonicalMapping)
        }
    }

    // MARK: - Single-entry resolution

    /// The id of the library track that `entry` refers to, or `nil` when no
    /// strategy matches. A database error in one step is logged and the next
    /// step is tried.
    public func resolveEntry(_ entry: PlaylistPayload.Entry, tolerance: TimeInterval = 2.0) async -> Int64? {
        // Step 1: full file:// URL.
        if let url = entry.absoluteURL {
            let normalised = url.absoluteString.precomposedStringWithCanonicalMapping
            if let id = await self.trackID(fileURL: normalised, step: "url") {
                return id
            }
            // Step 2: try without percent-encoding (decoded path).
            let altURL = URL(fileURLWithPath: url.path)
            let altNorm = altURL.absoluteString.precomposedStringWithCanonicalMapping
            if altNorm != normalised, let id = await self.trackID(fileURL: altNorm, step: "decodedPath") {
                return id
            }
        }

        // Step 3: filename match — catches re-tagged files whose path changed.
        if let url = entry.absoluteURL {
            let filename = url.lastPathComponent
            if !filename.isEmpty {
                do {
                    if let id = try await self.trackRepo.findByFilename(filename)?.id {
                        return id
                    }
                } catch {
                    self.log.warning("playlist.import.lookupFailed", [
                        "step": "filename",
                        "error": String(reflecting: error),
                    ])
                }
            }
        }

        // Step 4: fuzzy by metadata.
        if let title = entry.titleHint, !title.isEmpty {
            do {
                let candidate = try await self.trackRepo.findByMetadata(
                    artist: entry.artistHint,
                    title: title,
                    duration: entry.durationHint,
                    tolerance: tolerance
                )
                if let id = candidate?.id {
                    return id
                }
            } catch {
                self.log.warning("playlist.import.lookupFailed", [
                    "step": "metadata",
                    "error": String(reflecting: error),
                ])
            }
        }

        return nil
    }

    /// A lookup by file URL whose failure is logged rather than read as "not
    /// in the library": an import report that calls a track missing when the
    /// database errored sends the user looking for the wrong thing (#492).
    private func trackID(fileURL: String, step: String) async -> Int64? {
        do {
            return try await self.trackRepo.fetchOne(fileURL: fileURL)?.id
        } catch {
            self.log.warning("playlist.import.lookupFailed", [
                "step": step,
                "error": String(reflecting: error),
            ])
            return nil
        }
    }
}
