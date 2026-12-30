import Foundation
import GRDB
import SQLite3

// MARK: - ListenImportRepository matching helpers

extension ListenImportRepository {
    static func columnString(_ stmt: OpaquePointer, index: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt, index) else { return "" }
        let len = Int(sqlite3_column_bytes(stmt, index))
        return String(bytes: UnsafeBufferPointer(start: ptr, count: len), encoding: .utf8) ?? ""
    }

    static func optionalColumnString(_ stmt: OpaquePointer, index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return self.columnString(stmt, index: index)
    }

    static func libraryKeys(_ db: GRDB.Database) throws -> LibraryKeys {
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
        var caches = IndexCaches()

        func indexRow(id: Int64, title: String, mbid: String?, artist: String) {
            Self.indexLibraryRow(RawTrackRow(id: id, title: title, mbid: mbid, artist: artist), keys: &keys, caches: &caches)
        }

        if let conn = db.sqliteConnection {
            try Self.scanLibraryKeys(conn: conn, sql: sql, onRow: indexRow)
            return keys
        }
        let rows = try Row.fetchCursor(db, sql: sql)
        while let row = try rows.next() {
            guard let id: Int64 = row[0] else { continue }
            indexRow(id: id, title: row[1] ?? "", mbid: row[2], artist: row[3] ?? "")
        }
        return keys
    }

    struct IndexCaches {
        var norm: [String: String] = [:]
        var folded: [String: String] = [:]
    }

    struct RawTrackRow {
        let id: Int64
        let title: String
        let mbid: String?
        let artist: String
    }

    static func indexLibraryRow(_ row: RawTrackRow, keys: inout LibraryKeys, caches: inout IndexCaches) {
        let id = row.id
        let title = row.title
        let mbid = row.mbid
        let artist = row.artist
        if let mbid, !mbid.isEmpty, keys.byMbid[mbid] == nil {
            keys.byMbid[mbid] = id
        }
        guard !title.isEmpty else { return }

        let normArtist = caches.norm[artist] ?? {
            let norm = Self.normalised(artist)
            caches.norm[artist] = norm
            return norm
        }()
        let foldedArtist = caches.folded[normArtist] ?? {
            let folded = Self.foldFromNormalised(normArtist)
            caches.folded[normArtist] = folded
            return folded
        }()

        let normTitle = Self.normalised(title)
        let exactKey = normArtist + "\n" + normTitle
        if keys.exact[exactKey] == nil {
            keys.exact[exactKey] = id
        }
        let foldedTitle = Self.foldFromNormalised(normTitle)
        let foldedKey = foldedArtist + "\n" + foldedTitle
        if keys.folded[foldedKey] == nil {
            keys.folded[foldedKey] = id
        }
        let strippedKey = foldedArtist + "\n" + Self.stripFromFolded(foldedTitle)
        if keys.stripped[strippedKey] == nil {
            keys.stripped[strippedKey] = id
        }
    }

    static func scanLibraryKeys(
        conn: OpaquePointer,
        sql: String,
        onRow: (Int64, String, String?, String) -> Void
    ) throws {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(conn, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else {
            throw DatabaseError(resultCode: ResultCode(rawValue: rc), message: String(cString: sqlite3_errmsg(conn)))
        }
        defer { sqlite3_finalize(stmt) }
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_ROW {
                onRow(
                    sqlite3_column_int64(stmt, 0),
                    Self.columnString(stmt, index: 1),
                    Self.optionalColumnString(stmt, index: 2),
                    Self.columnString(stmt, index: 3)
                )
            } else if step == SQLITE_DONE {
                break
            } else {
                throw DatabaseError(resultCode: ResultCode(rawValue: step), message: String(cString: sqlite3_errmsg(conn)))
            }
        }
    }

    static func applyMatches(_ db: GRDB.Database) throws -> Int {
        let keys = try Self.libraryKeys(db)
        let pending = try Self.collectPendingMatches(db, keys: keys)
        guard !pending.isEmpty else { return 0 }
        try Self.writePendingMatches(db, pending: pending)
        return pending.count
    }

    static func collectPendingMatches(
        _ db: GRDB.Database,
        keys: LibraryKeys
    ) throws -> [(id: Int64, trackID: Int64)] {
        var memo: [RawLookupKey: Int64?] = [:]
        memo.reserveCapacity(4096)
        var pending: [(id: Int64, trackID: Int64)] = []
        pending.reserveCapacity(4096)

        func record(id: Int64, artist: String, title: String, mbid: String?) {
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
                    record(
                        id: sqlite3_column_int64(stmt, 0),
                        artist: Self.columnString(stmt, index: 1),
                        title: Self.columnString(stmt, index: 2),
                        mbid: Self.optionalColumnString(stmt, index: 3)
                    )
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
                record(id: id, artist: row[1] ?? "", title: row[2] ?? "", mbid: row[3])
            }
        }
        return pending
    }

    static func writePendingMatches(
        _ db: GRDB.Database,
        pending: [(id: Int64, trackID: Int64)]
    ) throws {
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
            return
        }
        let updateStmt = try db.cachedStatement(sql: "UPDATE imported_listens SET track_id = ? WHERE id = ?")
        for match in pending {
            try updateStmt.execute(arguments: [match.trackID, match.id])
        }
    }

    /// `overlapWindowSeconds` is a trusted numeric constant, never user input.
    static func removeLocalOverlaps(_ db: GRDB.Database) throws -> Int {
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
