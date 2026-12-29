import Foundation
import GRDB
import Observability
import SQLite3

/// Store for backfilled listening history (ADR-076 slice 1): idempotent bulk
/// insert, the library re-match pass, and honest coverage counts.
///
/// Imports never touch `play_history` or the per-track counters, so local
/// stats stay canonical and the whole import stays reversible with
/// ``removeAll()``.
public struct ListenImportRepository: Sendable {
    // MARK: - Properties

    private let database: Database
    private let log = AppLogger.make(.persistence)

    /// Window within which a matched imported play and a local play of the
    /// same track count as the same listen: Bòcan scrobbled that play to
    /// Last.fm, so the export echoes `play_history`.
    public static let overlapWindowSeconds: Int64 = 300

    // MARK: - Init

    /// Creates a repository backed by `database`.
    public init(database: Database) {
        self.database = database
    }

    // MARK: - Insert

    /// Inserts a batch, ignoring rows already imported (the unique identity
    /// index makes re-imports idempotent). Returns how many rows were new.
    public func insert(_ listens: [ImportedListen]) async throws -> Int {
        guard !listens.isEmpty else { return 0 }
        let inserted: Int = try await self.database.write { db in
            let stmt = try db.cachedStatement(sql: """
                INSERT OR IGNORE INTO imported_listens
                    (source, played_at, artist, title, album, track_mbid)
                VALUES (?, ?, ?, ?, ?, ?)
                """)
            var count = 0
            for listen in listens {
                try stmt.execute(arguments: [
                    listen.source,
                    listen.playedAt,
                    listen.artist,
                    listen.title,
                    listen.album,
                    listen.trackMbid,
                ])
                count += db.changesCount
            }
            return count
        }
        self.log.debug("listens.insert", ["batch": listens.count, "inserted": inserted])
        return inserted
    }

    // MARK: - Matching

    /// Outcome of one re-match pass.
    public struct RematchSummary: Equatable, Sendable {
        /// Rows that gained a `track_id` this pass.
        public let newlyMatched: Int
        /// Matched rows dropped because a local play already records the
        /// same listen (see ``overlapWindowSeconds``).
        public let overlapRemoved: Int
    }

    /// Links unmatched rows to library tracks (MusicBrainz id first, then
    /// normalised artist+title) and drops rows that duplicate local plays.
    /// Cheap and idempotent; run it again whenever the library grows.
    public func rematch() async throws -> RematchSummary {
        let summary: RematchSummary = try await self.database.write { db in
            let matched = try Self.applyMatches(db)
            let removed = try Self.removeLocalOverlaps(db)
            return RematchSummary(newlyMatched: matched, overlapRemoved: removed)
        }
        self.log.info("listens.rematch", [
            "matched": summary.newlyMatched,
            "overlapRemoved": summary.overlapRemoved,
        ])
        return summary
    }

    // MARK: - Coverage

    /// Import coverage for the Listening Behaviour tab.
    public struct Counts: Equatable, Sendable {
        /// Imported rows currently stored.
        public let total: Int
        /// Rows linked to a library track.
        public let matched: Int

        /// Rows still awaiting a match.
        public var unmatched: Int {
            self.total - self.matched
        }

        public init(total: Int, matched: Int) {
            self.total = total
            self.matched = matched
        }
    }

    /// Current totals in one read.
    public func counts() async throws -> Counts {
        try await self.database.read { db in
            let row = try Row.fetchOne(db, sql: """
                SELECT COUNT(*) AS total,
                       COALESCE(SUM(track_id IS NOT NULL), 0) AS matched
                FROM imported_listens
            """)
            return Counts(total: row?["total"] ?? 0, matched: row?["matched"] ?? 0)
        }
    }

    // MARK: - Removal

    /// Deletes every imported row: the one-statement undo the import promises.
    @discardableResult
    public func removeAll() async throws -> Int {
        let removed: Int = try await self.database.write { db in
            try db.execute(sql: "DELETE FROM imported_listens")
            return db.changesCount
        }
        self.log.info("listens.removeAll", ["removed": removed])
        return removed
    }

    // MARK: - Internal matching machinery

    /// Case- and Unicode-normalised identity for artist+title matching
    /// (tier one: exact after lowercasing).
    static func matchKey(artist: String, title: String) -> String {
        self.normalised(artist) + "\n" + self.normalised(title)
    }

    /// Tier two: typography folded on top of tier one. Curly apostrophes and
    /// quotes, en/em dashes, collapsed whitespace, and "&" versus "and" are
    /// the difference between a library rip and a streaming-era scrobble far
    /// more often than the actual words are (measured on a real export).
    static func foldedKey(artist: String, title: String) -> String {
        self.folded(artist) + "\n" + self.folded(title)
    }

    /// Tier three: tier two plus edition qualifiers stripped from the title
    /// ("- 2015 Remaster", "(Album Version)", "- Radio Edit", "(Live)").
    /// Applied to both sides, so it heals a suffix on either. For listening
    /// history this is the right trade: a play of the remaster credited to
    /// the rip beats a play credited to nothing.
    static func strippedKey(artist: String, title: String) -> String {
        self.folded(artist) + "\n" + self.strippedTitle(title)
    }

    private static func normalised(_ value: String) -> String {
        let base = value.utf8.allSatisfy { $0 < 0x80 }
            ? value
            : value.precomposedStringWithCanonicalMapping
        return base
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func foldFromNormalised(_ norm: String) -> String {
        // Fast path: skip all replacements when no target character or double space exists.
        var needsReplace = false
        var prevSpace = false
        for scalar in norm.unicodeScalars {
            switch scalar.value {
            case 0x2018, 0x2019, 0x201C, 0x201D, 0x2013, 0x2014, 0x26:
                needsReplace = true
            case 0x20:
                if prevSpace { needsReplace = true }
                prevSpace = true
            default:
                prevSpace = false
            }
            if needsReplace { break }
        }
        if !needsReplace { return norm }

        var folded = norm
        for (fancy, plain) in [("\u{2019}", "'"), ("\u{2018}", "'"), ("\u{201C}", "\""), ("\u{201D}", "\"")] {
            if folded.contains(fancy) {
                folded = folded.replacingOccurrences(of: fancy, with: plain)
            }
        }
        if folded.contains("\u{2013}") {
            folded = folded.replacingOccurrences(of: "\u{2013}", with: "-")
        }
        if folded.contains("\u{2014}") {
            folded = folded.replacingOccurrences(of: "\u{2014}", with: "-")
        }
        if folded.contains(" & ") {
            folded = folded.replacingOccurrences(of: " & ", with: " and ")
        }
        return folded.split(separator: " ").joined(separator: " ")
    }

    private static func folded(_ value: String) -> String {
        self.foldFromNormalised(self.normalised(value))
    }

    /// Trailing edition qualifiers, stripped repeatedly so stacked suffixes
    /// ("Song - Radio Edit - 2011 Remaster") unwind fully.
    /// nonisolated(unsafe): `Regex` lacks Sendable, but this literal is
    /// immutable after initialisation and matching does not mutate it.
    private nonisolated(unsafe) static let titleQualifier = #/
        \s* (?: - | \( ) \s*
        (?: (?: \d{4} \s )? remaster (?: ed )? (?: \s \d{4} )? (?: \s version )?
          | single \s version | album \s version | radio \s edit
          | live (?: \s [^)]* )? | acoustic (?: \s version )?
          | feat \. [^)]* | bonus \s track | deluxe (?: \s [^)]* )? | explicit | mono | stereo
        ) \)? \s* $
    /#.ignoresCase()

    private static func stripFromFolded(_ foldedTitle: String) -> String {
        // Fast path: titleQualifier requires '-' or '('.
        if !foldedTitle.utf8.contains(0x2D) && !foldedTitle.utf8.contains(0x28) {
            return foldedTitle
        }
        var title = foldedTitle
        while true {
            let stripped = title.replacing(Self.titleQualifier, with: "").trimmingCharacters(in: .whitespaces)
            if stripped == title || stripped.isEmpty {
                return title
            }
            title = stripped
        }
    }

    private static func strippedTitle(_ value: String) -> String {
        self.stripFromFolded(self.folded(value))
    }

    private struct LibraryKeys {
        var byMbid: [String: Int64] = [:]
        var exact: [String: Int64] = [:]
        var folded: [String: Int64] = [:]
        var stripped: [String: Int64] = [:]

        /// Strictest tier first; a looser tier never overrides a stricter hit.
        /// Fuses normalisation so each input string is normalised/folded at most once.
        func trackID(mbid: String?, artist: String, title: String) -> Int64? {
            if let mbid, !mbid.isEmpty, let hit = self.byMbid[mbid] {
                return hit
            }
            let normArtist = ListenImportRepository.normalised(artist)
            let normTitle = ListenImportRepository.normalised(title)
            let exactKey = normArtist + "\n" + normTitle
            if let hit = self.exact[exactKey] {
                return hit
            }
            let foldedArtist = ListenImportRepository.foldFromNormalised(normArtist)
            let foldedTitle = ListenImportRepository.foldFromNormalised(normTitle)
            let foldedKey = foldedArtist + "\n" + foldedTitle
            if let hit = self.folded[foldedKey] {
                return hit
            }
            let strippedTitle = ListenImportRepository.stripFromFolded(foldedTitle)
            let strippedKey = foldedArtist + "\n" + strippedTitle
            return self.stripped[strippedKey]
        }
    }

    private struct RawLookupKey: Hashable {
        let mbid: String?
        let artist: String
        let title: String
    }

    private static func libraryKeys(_ db: GRDB.Database) throws -> LibraryKeys {
        let sql = """
            SELECT tracks.id,
                   tracks.title,
                   tracks.musicbrainz_track_id,
                   artists.name
            FROM tracks
            LEFT JOIN artists ON artists.id = tracks.artist_id
            WHERE tracks.disabled = 0
        """
        var keys = LibraryKeys()
        var normCache: [String: String] = [:]
        var foldedCache: [String: String] = [:]

        func indexRow(id: Int64, title: String, mbid: String?, artist: String) {
            if let mbid, !mbid.isEmpty, keys.byMbid[mbid] == nil {
                keys.byMbid[mbid] = id
            }
            guard !title.isEmpty else { return }

            let normArtist: String
            if let cached = normCache[artist] {
                normArtist = cached
            } else {
                let n = self.normalised(artist)
                normCache[artist] = n
                normArtist = n
            }
            let foldedArtist: String
            if let cached = foldedCache[normArtist] {
                foldedArtist = cached
            } else {
                let f = self.foldFromNormalised(normArtist)
                foldedCache[normArtist] = f
                foldedArtist = f
            }

            let normTitle = self.normalised(title)
            let exactKey = normArtist + "\n" + normTitle
            if keys.exact[exactKey] == nil {
                keys.exact[exactKey] = id
            }
            let foldedTitle = self.foldFromNormalised(normTitle)
            let foldedKey = foldedArtist + "\n" + foldedTitle
            if keys.folded[foldedKey] == nil {
                keys.folded[foldedKey] = id
            }
            let stripped = self.stripFromFolded(foldedTitle)
            let strippedKey = foldedArtist + "\n" + stripped
            if keys.stripped[strippedKey] == nil {
                keys.stripped[strippedKey] = id
            }
        }

        if let conn = db.sqliteConnection {
            var stmt: OpaquePointer?
            let rc = sqlite3_prepare_v2(conn, sql, -1, &stmt, nil)
            guard rc == SQLITE_OK, let stmt else {
                throw DatabaseError(resultCode: ResultCode(rawValue: rc), message: String(cString: sqlite3_errmsg(conn)))
            }
            defer { sqlite3_finalize(stmt) }
            while true {
                let step = sqlite3_step(stmt)
                if step == SQLITE_ROW {
                    let id = sqlite3_column_int64(stmt, 0)
                    let title = sqlite3_column_text(stmt, 1).map {
                        String(decoding: UnsafeBufferPointer(start: $0, count: Int(sqlite3_column_bytes(stmt, 1))), as: UTF8.self)
                    } ?? ""
                    let mbid: String? = sqlite3_column_type(stmt, 2) == SQLITE_NULL ? nil : sqlite3_column_text(stmt, 2).map {
                        String(decoding: UnsafeBufferPointer(start: $0, count: Int(sqlite3_column_bytes(stmt, 2))), as: UTF8.self)
                    }
                    let artist = sqlite3_column_text(stmt, 3).map {
                        String(decoding: UnsafeBufferPointer(start: $0, count: Int(sqlite3_column_bytes(stmt, 3))), as: UTF8.self)
                    } ?? ""
                    indexRow(id: id, title: title, mbid: mbid, artist: artist)
                } else if step == SQLITE_DONE {
                    break
                } else {
                    throw DatabaseError(resultCode: ResultCode(rawValue: step), message: String(cString: sqlite3_errmsg(conn)))
                }
            }
            return keys
        }

        let rows = try Row.fetchCursor(db, sql: sql)
        while let row = try rows.next() {
            guard let id: Int64 = row[0] else { continue }
            indexRow(id: id, title: row[1] ?? "", mbid: row[2], artist: row[3] ?? "")
        }
        return keys
    }

    private static func applyMatches(_ db: GRDB.Database) throws -> Int {
        let keys = try self.libraryKeys(db)
        var memo: [RawLookupKey: Int64?] = [:]
        memo.reserveCapacity(4096)
        // Keep updates in rowid scan order for sequential B-tree locality.
        var pending: [(id: Int64, trackID: Int64)] = []
        pending.reserveCapacity(4096)

        let selectSQL = "SELECT id, artist, title, track_mbid FROM imported_listens WHERE track_id IS NULL ORDER BY id"

        if let conn = db.sqliteConnection {
            var stmt: OpaquePointer?
            let rc = sqlite3_prepare_v2(conn, selectSQL, -1, &stmt, nil)
            guard rc == SQLITE_OK, let stmt else {
                throw DatabaseError(resultCode: ResultCode(rawValue: rc), message: String(cString: sqlite3_errmsg(conn)))
            }
            defer { sqlite3_finalize(stmt) }
            while true {
                let step = sqlite3_step(stmt)
                if step == SQLITE_ROW {
                    let id = sqlite3_column_int64(stmt, 0)
                    let artist = sqlite3_column_text(stmt, 1).map {
                        String(decoding: UnsafeBufferPointer(start: $0, count: Int(sqlite3_column_bytes(stmt, 1))), as: UTF8.self)
                    } ?? ""
                    let title = sqlite3_column_text(stmt, 2).map {
                        String(decoding: UnsafeBufferPointer(start: $0, count: Int(sqlite3_column_bytes(stmt, 2))), as: UTF8.self)
                    } ?? ""
                    let mbid: String? = sqlite3_column_type(stmt, 3) == SQLITE_NULL ? nil : sqlite3_column_text(stmt, 3).map {
                        String(decoding: UnsafeBufferPointer(start: $0, count: Int(sqlite3_column_bytes(stmt, 3))), as: UTF8.self)
                    }

                    let cacheKey = RawLookupKey(mbid: mbid, artist: artist, title: title)
                    let trackID: Int64?
                    if let cached = memo[cacheKey] {
                        trackID = cached
                    } else {
                        let resolved = keys.trackID(mbid: mbid, artist: artist, title: title)
                        memo[cacheKey] = resolved
                        trackID = resolved
                    }
                    if let trackID {
                        pending.append((id: id, trackID: trackID))
                    }
                } else if step == SQLITE_DONE {
                    break
                } else {
                    throw DatabaseError(resultCode: ResultCode(rawValue: step), message: String(cString: sqlite3_errmsg(conn)))
                }
            }
        } else {
            let cursor = try Row.fetchCursor(db, sql: selectSQL)
            while let row = try cursor.next() {
                guard let id: Int64 = row[0] else { continue }
                let artist: String = row[1] ?? ""
                let title: String = row[2] ?? ""
                let mbid: String? = row[3]

                let cacheKey = RawLookupKey(mbid: mbid, artist: artist, title: title)
                let trackID: Int64?
                if let cached = memo[cacheKey] {
                    trackID = cached
                } else {
                    let resolved = keys.trackID(mbid: mbid, artist: artist, title: title)
                    memo[cacheKey] = resolved
                    trackID = resolved
                }
                if let trackID {
                    pending.append((id: id, trackID: trackID))
                }
            }
        }

        guard !pending.isEmpty else { return 0 }

        if let conn = db.sqliteConnection {
            var updateStmt: OpaquePointer?
            let rc = sqlite3_prepare_v2(
                conn,
                "UPDATE imported_listens SET track_id = ? WHERE id = ?",
                -1,
                &updateStmt,
                nil
            )
            guard rc == SQLITE_OK, let updateStmt else {
                throw DatabaseError(resultCode: ResultCode(rawValue: rc), message: String(cString: sqlite3_errmsg(conn)))
            }
            defer { sqlite3_finalize(updateStmt) }

            for match in pending {
                sqlite3_reset(updateStmt)
                sqlite3_bind_int64(updateStmt, 1, match.trackID)
                sqlite3_bind_int64(updateStmt, 2, match.id)
                let step = sqlite3_step(updateStmt)
                guard step == SQLITE_DONE else {
                    throw DatabaseError(resultCode: ResultCode(rawValue: step), message: String(cString: sqlite3_errmsg(conn)))
                }
            }
            return pending.count
        }

        let updateStmt = try db.cachedStatement(
            sql: "UPDATE imported_listens SET track_id = ? WHERE id = ?"
        )
        for match in pending {
            try updateStmt.execute(arguments: [match.trackID, match.id])
        }
        return pending.count
    }

    /// `overlapWindowSeconds` is a trusted numeric constant, never user input.
    private static func removeLocalOverlaps(_ db: GRDB.Database) throws -> Int {
        // Fast path: when play_history is empty, skip scanning all matched listens.
        guard try Int.fetchOne(db, sql: "SELECT 1 FROM play_history LIMIT 1") != nil else {
            return 0
        }
        try db.execute(sql: """
            DELETE FROM imported_listens
            WHERE track_id IS NOT NULL AND EXISTS (
                SELECT 1 FROM play_history
                WHERE play_history.track_id = imported_listens.track_id
                  AND ABS(play_history.played_at - imported_listens.played_at) <= \(self.overlapWindowSeconds)
            )
        """)
        return db.changesCount
    }
}
