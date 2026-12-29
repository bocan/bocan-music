import GRDB
import Observability

/// CRUD operations for the `albums` table.
public struct AlbumRepository: Sendable {
    // MARK: - Properties

    /// Internal (not `private`) so query extensions in sibling files
    /// (`AlbumRepository+CollectionCards.swift`) can reach the connection.
    let database: Database
    private let log = AppLogger.make(.persistence)

    // MARK: - Init

    /// Creates a repository backed by `database`.
    public init(database: Database) {
        self.database = database
    }

    // MARK: - Write

    /// Inserts `album` and returns its new `id`.
    @discardableResult
    public func insert(_ album: Album) async throws -> Int64 {
        let id: Int64 = try await self.database.write { db in
            var mutable = album
            try mutable.insert(db)
            guard let rowID = mutable.id else {
                throw PersistenceError.notFound(entity: "Album", id: -1)
            }
            return rowID
        }
        self.log.debug("album.insert", ["id": id])
        return id
    }

    /// Updates all columns of an existing `album`.
    public func update(_ album: Album) async throws {
        guard let id = album.id else { return }
        try await self.database.write { db in
            try album.update(db)
        }
        self.log.debug("album.update", ["id": id])
    }

    /// Links an album row to a cover-art `hash` and its on-disk `path`.
    ///
    /// Uses a direct `UPDATE` (rather than the record-level `update`) so a
    /// single failing column doesn't block the write, and so it's obvious at
    /// the SQL layer what's being changed.
    public func setCoverArt(albumID: Int64, hash: String, path: String) async throws {
        try await self.database.write { db in
            try Self.setCoverArt(db, albumID: albumID, hash: hash, path: path)
        }
        self.log.debug("album.cover_art", ["id": albumID, "hash": hash])
    }

    /// Links an album row to cover art on an open connection.
    public static func setCoverArt(_ db: GRDB.Database, albumID: Int64, hash: String, path: String) throws {
        let stmt = try db.cachedStatement(
            sql: "UPDATE albums SET cover_art_hash = ?, cover_art_path = ? WHERE id = ?"
        )
        try stmt.execute(arguments: [hash, path, albumID])
    }

    /// Rolls `total_tracks` / `total_discs` up from the album's tracks.
    ///
    /// Takes the maximum tag-supplied total across the tracks; a track whose
    /// tags carry no total contributes nothing, and an album with no totals at
    /// all stays NULL rather than guessing from the highest track number, which
    /// would hide missing tracks (issue #404).
    public func recomputeTotals(albumID: Int64) async throws {
        try await self.database.write { db in
            try Self.recomputeTotals(db, albumID: albumID)
        }
        self.log.debug("album.recomputeTotals", ["id": albumID])
    }

    /// Rolls `total_tracks` / `total_discs` up from an album's tracks on an open connection.
    public static func recomputeTotals(_ db: GRDB.Database, albumID: Int64) throws {
        let stmt = try db.cachedStatement(sql: """
            UPDATE albums SET
                total_tracks = (SELECT MAX(track_total) FROM tracks WHERE album_id = albums.id),
                total_discs  = (SELECT MAX(disc_total)  FROM tracks WHERE album_id = albums.id)
            WHERE id = ?
            """)
        try stmt.execute(arguments: [albumID])
    }

    /// SQL that rolls the per-track MusicBrainz IDs up to one album row.
    ///
    /// Release group: the most common non-empty value across the album's
    /// tracks (ties broken by value for determinism). Release: the single
    /// value when every tagged track agrees, otherwise NULL, because an album
    /// assembled from two pressings has no one release and the hygiene pane
    /// should say so rather than pick one (issue #402). Shared with M042.
    static let musicBrainzRollupSQL = """
    UPDATE albums SET
        musicbrainz_release_group_id = (
            SELECT musicbrainz_release_group_id FROM tracks
            WHERE album_id = albums.id
              AND musicbrainz_release_group_id IS NOT NULL AND musicbrainz_release_group_id <> ''
            GROUP BY musicbrainz_release_group_id
            ORDER BY COUNT(*) DESC, musicbrainz_release_group_id
            LIMIT 1
        ),
        musicbrainz_release_id = (
            SELECT CASE WHEN COUNT(DISTINCT musicbrainz_release_id) = 1
                        THEN MIN(musicbrainz_release_id) END
            FROM tracks
            WHERE album_id = albums.id
              AND musicbrainz_release_id IS NOT NULL AND musicbrainz_release_id <> ''
        )
    """

    /// Rolls `musicbrainz_release_id` / `musicbrainz_release_group_id` up from
    /// the album's tracks; see `musicBrainzRollupSQL` for the rule.
    public func recomputeMusicBrainzIDs(albumID: Int64) async throws {
        try await self.database.write { db in
            try Self.recomputeMusicBrainzIDs(db, albumID: albumID)
        }
        self.log.debug("album.recomputeMusicBrainzIDs", ["id": albumID])
    }

    /// Rolls `musicbrainz_release_id` / `musicbrainz_release_group_id` up from
    /// an album's tracks on an open connection.
    public static func recomputeMusicBrainzIDs(_ db: GRDB.Database, albumID: Int64) throws {
        let stmt = try db.cachedStatement(sql: Self.musicBrainzRollupSQL + " WHERE id = ?")
        try stmt.execute(arguments: [albumID])
    }

    /// Sets the `release_type` column (MusicBrainz primary type, lowercased:
    /// album, single, ep, broadcast, other; or a secondary such as
    /// compilation, live, soundtrack when a tagger put it first). Issue #403.
    public func setReleaseType(albumID: Int64, releaseType: String?) async throws {
        try await self.database.write { db in
            try Self.setReleaseType(db, albumID: albumID, releaseType: releaseType)
        }
        self.log.debug("album.setReleaseType", ["id": albumID, "type": releaseType as Any])
    }

    /// Sets the `release_type` column on an open connection.
    public static func setReleaseType(_ db: GRDB.Database, albumID: Int64, releaseType: String?) throws {
        let stmt = try db.cachedStatement(sql: "UPDATE albums SET release_type = ? WHERE id = ?")
        try stmt.execute(arguments: [releaseType, albumID])
    }

    /// Sets the `year` column for an album.
    ///
    /// Used by the importer to propagate the release year from track tags to the
    /// album row. A direct `UPDATE` is used (rather than `update(_:)`) so that
    /// only this column is touched.
    public func setYear(albumID: Int64, year: Int?) async throws {
        try await self.database.write { db in
            try Self.setYear(db, albumID: albumID, year: year)
        }
        self.log.debug("album.setYear", ["id": albumID, "year": year as Any])
    }

    /// Sets the `year` column on an open connection.
    public static func setYear(_ db: GRDB.Database, albumID: Int64, year: Int?) throws {
        let stmt = try db.cachedStatement(sql: "UPDATE albums SET year = ? WHERE id = ?")
        try stmt.execute(arguments: [year, albumID])
    }

    /// Toggles the `force_gapless` flag for an album.
    public func setForceGapless(albumID: Int64, forced: Bool) async throws {
        try await self.database.write { db in
            try db.execute(
                sql: "UPDATE albums SET force_gapless = ? WHERE id = ?",
                arguments: [forced ? 1 : 0, albumID]
            )
        }
        self.log.debug("album.forceGapless", ["id": albumID, "forced": forced])
    }

    /// Toggles the `excluded_from_shuffle` flag for an album and all its tracks.
    public func setExcludedFromShuffle(albumID: Int64, excluded: Bool) async throws {
        try await self.database.write { db in
            try db.execute(
                sql: "UPDATE albums SET excluded_from_shuffle = ? WHERE id = ?",
                arguments: [excluded ? 1 : 0, albumID]
            )
            try db.execute(
                sql: "UPDATE tracks SET excluded_from_shuffle = ? WHERE album_id = ?",
                arguments: [excluded ? 1 : 0, albumID]
            )
        }
        self.log.debug("album.excludedFromShuffle", ["id": albumID, "excluded": excluded])
    }

    // MARK: - Read

    /// Fetches the album with `id`, or throws `.notFound` if absent.
    public func fetch(id: Int64) async throws -> Album {
        try await self.database.fetchOne(Album.self, id: id, entity: "Album")
    }

    /// Returns the album matching `(title, albumArtistID)`, inserting a new row if none exists.
    ///
    /// Idempotent: concurrent calls with the same pair return the same row.
    public func findOrCreate(title: String, albumArtistID: Int64?) async throws -> Album {
        try await self.database.write { db in
            try Self.findOrCreate(db, title: title, albumArtistID: albumArtistID)
        }
    }

    /// Returns the album matching `(title, albumArtistID)` on an open
    /// connection, inserting a new row if none exists.
    public static func findOrCreate(_ db: GRDB.Database, title: String, albumArtistID: Int64?) throws -> Album {
        let existing = try Album
            .filter(Column("title") == title && Column("album_artist_id") == albumArtistID)
            .fetchOne(db)
        if let album = existing {
            return album
        }
        var album = Album(title: title, albumArtistID: albumArtistID)
        try album.insert(db)
        return album
    }

    /// Deletes album rows no longer referenced by any track (enabled or
    /// disabled). Run after a scan so albums emptied by regrouping — e.g. a
    /// compilation collapsing from many split rows into one "Various Artists"
    /// album (#362) — do not linger as empty cards. Returns the rows removed.
    @discardableResult
    public func pruneOrphans() async throws -> Int {
        try await self.database.write { db in
            try db.execute(sql: """
            DELETE FROM albums
            WHERE NOT EXISTS (
                SELECT 1 FROM tracks WHERE tracks.album_id = albums.id
            )
            """)
            return db.changesCount
        }
    }

    /// Fetches all albums, alphabetically by title.
    public func fetchAll() async throws -> [Album] {
        try await self.database.read { db in
            try Album.order(Column("title")).fetchAll(db)
        }
    }

    /// Returns the total album count.
    public func count() async throws -> Int {
        try await self.database.read { db in
            try Album.fetchCount(db)
        }
    }

    /// Returns a dictionary mapping album ID → non-disabled track count.
    public func fetchTrackCounts() async throws -> [Int64: Int] {
        try await self.database.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT album_id, COUNT(*) AS cnt
                FROM tracks
                WHERE disabled = 0 AND album_id IS NOT NULL
                GROUP BY album_id
            """)
            var result: [Int64: Int] = [:]
            for row in rows {
                if let albumID: Int64 = row["album_id"] {
                    result[albumID] = row["cnt"]
                }
            }
            return result
        }
    }

    /// Returns lightweight maps of album ID to title and album ID to cover art path
    /// without hydrating full `Album` records.
    public func fetchTitleAndCoverArtMap() async throws -> (titles: [Int64: String], artPaths: [Int64: String]) {
        try await self.database.read { db in
            let rows = try Row.fetchCursor(db, sql: "SELECT id, title, cover_art_path FROM albums")
            var titles: [Int64: String] = [:]
            var artPaths: [Int64: String] = [:]
            while let row = try rows.next() {
                guard let id: Int64 = row[0] else { continue }
                if let title: String = row[1] {
                    titles[id] = title
                }
                if let artPath: String = row[2] {
                    artPaths[id] = artPath
                }
            }
            return (titles: titles, artPaths: artPaths)
        }
    }

    /// Returns a dictionary mapping artist ID → artist name.
    public func fetchArtistNameMap() async throws -> [Int64: String] {
        try await self.database.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT id, name FROM artists")
            var result: [Int64: String] = [:]
            for row in rows {
                if let id: Int64 = row["id"], let name: String = row["name"] {
                    result[id] = name
                }
            }
            return result
        }
    }

    // MARK: - Search

    /// Full-text search across album title, artist name, and track-level
    /// metadata.
    ///
    /// Returns albums ranked by FTS5 relevance first, then albums whose
    /// album-artist name matches the query (case-insensitive substring),
    /// then any further albums that contain at least one track whose
    /// indexed metadata matches. Deduped by album ID; empty for blank
    /// queries. The track-level pass mirrors how Subsonic's `search3`
    /// surfaces an album when one of its songs matches.
    ///
    /// A query that is a four-digit year ("1984") or a date beginning with
    /// one ("2004-06") additionally matches albums released then: by the
    /// album's year, or by any non-disabled track's raw date tag for
    /// date-shaped queries (#378).
    public func search(query: String) async throws -> [Album] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }
        return try await self.database.read { db in
            var results = try SQL.albumsFTSQuery(trimmed).fetchAll(db)
            var seenIDs = Set(results.compactMap(\.id))
            let artistMatches = try SQL.albumsByArtistQuery(trimmed).fetchAll(db)
            for album in artistMatches where album.id.map({ !seenIDs.contains($0) }) ?? true {
                results.append(album)
                if let id = album.id {
                    seenIDs.insert(id)
                }
            }
            let trackMatches = try SQL.albumsByTrackFTSQuery(trimmed).fetchAll(db)
            for album in trackMatches where album.id.map({ !seenIDs.contains($0) }) ?? true {
                results.append(album)
                if let id = album.id {
                    seenIDs.insert(id)
                }
            }
            if let yearTerm = SQL.yearSearchTerm(trimmed) {
                var yearMatches: [Album] = []
                if let year = yearTerm.year {
                    yearMatches += try SQL.albumsByYearQuery(year).fetchAll(db)
                }
                yearMatches += try SQL.albumsByTrackYearTextQuery(yearTerm.dateTextPrefix).fetchAll(db)
                for album in yearMatches where album.id.map({ !seenIDs.contains($0) }) ?? true {
                    results.append(album)
                    if let id = album.id {
                        seenIDs.insert(id)
                    }
                }
            }
            return results
        }
    }

    /// Fetches all albums for a given artist ID (as album artist).
    public func fetchAll(albumArtistID: Int64) async throws -> [Album] {
        try await self.database.read { db in
            try Album
                .filter(Column("album_artist_id") == albumArtistID)
                .order(Column("year").desc, Column("title"))
                .fetchAll(db)
        }
    }

    /// Fetches all albums that contain at least one non-disabled track by the given track artist.
    ///
    /// This is broader than `fetchAll(albumArtistID:)`: it includes compilation albums where
    /// the album artist is "Various Artists" but individual tracks belong to `trackArtistID`.
    public func fetchAll(trackArtistID: Int64) async throws -> [Album] {
        try await self.database.read { db in
            let sql = """
            SELECT DISTINCT al.*
            FROM albums al
            JOIN tracks t ON t.album_id = al.id
            WHERE t.artist_id = ? AND t.disabled = 0
            ORDER BY al.year DESC, al.title
            """
            let rows = try Row.fetchAll(db, sql: sql, arguments: [trackArtistID])
            return try rows.map { try Album(row: $0) }
        }
    }
}
