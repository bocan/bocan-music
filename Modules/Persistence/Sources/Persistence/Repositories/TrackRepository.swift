import Foundation
import GRDB
import Observability
import SQLite3

/// CRUD and query operations for the `tracks` table.
public struct TrackRepository: Sendable {
    // MARK: - Properties

    // Public so module-level importers (e.g. TrackImporter) can consolidate
    // multi-repository writes into a single SQLite transaction.
    public let database: Database
    let log = AppLogger.make(.persistence)

    // MARK: - Init

    /// Creates a repository backed by `database`.
    public init(database: Database) {
        self.database = database
    }

    // MARK: - Write

    /// Computes the canonical album-track sort key from disc/track numbers.
    ///
    /// ADR-003 spec: `printf('%02d.%04d', disc_number, track_number)` — stable
    /// lexicographic ordering across all albums.  Treats nil values as 0 so a
    /// track with no track number still sorts ahead of `01.0001`.
    private static func computedSortKey(for track: Track) -> String {
        String(format: "%02d.%04d", track.discNumber ?? 0, track.trackNumber ?? 0)
    }

    /// Returns `track` with `albumTrackSortKey` populated if absent.
    private static func withSortKey(_ track: Track) -> Track {
        guard track.albumTrackSortKey == nil else { return track }
        var copy = track
        copy.albumTrackSortKey = self.computedSortKey(for: track)
        return copy
    }

    /// Inserts `track` and returns the new `id`.
    @discardableResult
    public func insert(_ track: Track) async throws -> Int64 {
        let id: Int64 = try await self.database.write { db in
            var mutable = Self.withSortKey(track)
            try mutable.insert(db)
            guard let rowID = mutable.id else {
                throw PersistenceError.notFound(entity: "Track", id: -1)
            }
            return rowID
        }
        self.log.debug("track.insert", ["id": id])
        return id
    }

    /// Updates all columns of an existing `track`.
    public func update(_ track: Track) async throws {
        guard let id = track.id else { return }
        let prepared = Self.withSortKey(track)
        try await self.database.write { db in
            try Self.update(db, prepared)
        }
        self.log.debug("track.update", ["id": id])
    }

    /// Updates all columns of an existing `track` on an open connection.
    public static func update(_ db: GRDB.Database, _ track: Track) throws {
        let prepared = Self.withSortKey(track)
        try prepared.update(db)
    }

    /// Toggles the `excluded_from_shuffle` flag for a single track.
    public func setExcludedFromShuffle(trackID: Int64, excluded: Bool) async throws {
        try await self.database.write { db in
            try db.execute(
                sql: "UPDATE tracks SET excluded_from_shuffle = ? WHERE id = ?",
                arguments: [excluded, trackID]
            )
        }
        self.log.debug("track.excludedFromShuffle", ["id": trackID, "excluded": excluded])
    }

    /// Stores the whole-file SHA-256 for a single track. Phone Sync uses the
    /// hash as the manifest `sha256`, the download `ETag`, and the `If-Match`
    /// basis, so it must be the digest of the file bytes as served.
    public func setContentHash(trackID: Int64, hash: String) async throws {
        try await self.database.write { db in
            try db.execute(
                sql: "UPDATE tracks SET content_hash = ? WHERE id = ?",
                arguments: [hash, trackID]
            )
        }
        self.log.debug("track.contentHash", ["id": trackID])
    }

    /// Inserts or replaces `track` keyed on `file_url`.
    ///
    /// Returns the `id` of the inserted or updated row (used by ADR-004 scanning).
    @discardableResult
    public func upsert(_ track: Track) async throws -> Int64 {
        let id: Int64 = try await self.database.write { db in
            try Self.upsert(db, track)
        }
        self.log.debug("track.upsert", ["id": id])
        return id
    }

    /// Inserts or replaces `track` keyed on `file_url` on an open connection.
    @discardableResult
    public static func upsert(_ db: GRDB.Database, _ track: Track) throws -> Int64 {
        let normalised = track.fileURL.precomposedStringWithCanonicalMapping
        var mutable = Self.withSortKey(track)
        // Normalise file_url before upsert to avoid phantom duplicates on APFS.
        mutable.fileURL = normalised
        try mutable.upsert(db)
        guard let rowID = mutable.id else {
            throw PersistenceError.notFound(entity: "Track", id: -1)
        }
        return rowID
    }

    /// Soft-deletes the track with `id`.
    public func delete(id: Int64) async throws {
        let deleted: Bool = try await self.database.write { db in
            try Track.deleteOne(db, key: id)
        }
        self.log.debug("track.delete", ["id": id, "existed": deleted])
    }

    /// Marks a single track as disabled (file no longer available on disk).
    /// Excluded from all library queries until re-enabled by a re-scan.
    public func disable(id: Int64) async throws {
        try await self.database.write { db in
            try db.execute(
                sql: "UPDATE tracks SET disabled = 1 WHERE id = ?",
                arguments: [id]
            )
        }
        self.log.warning("track.disabled", ["id": id])
    }

    // MARK: - Read

    /// Fetches the track with `id`, or throws `.notFound` if absent.
    public func fetch(id: Int64) async throws -> Track {
        try await self.database.fetchOne(Track.self, id: id, entity: "Track")
    }

    /// Emits the `Track` row for `id` (or `nil` if absent) immediately and on
    /// every subsequent change.
    ///
    /// Used by the songs table to reflect a live `play_count` / `last_played_at`
    /// bump on the now-playing track without reloading the whole destination.
    public func observe(id: Int64) async -> AsyncThrowingStream<Track?, Error> {
        await self.database.observe { db in
            try Track.fetchOne(db, key: id)
        }
    }

    /// Fetches all tracks, newest first.
    public func fetchAll() async throws -> [Track] {
        try await self.database.read { db in
            try Track
                .filter(Column("disabled") == false)
                .order(Column("added_at").desc)
                .fetchAll(db)
        }
    }

    /// Fetches all tracks including disabled ones. Used internally by the scanner
    /// for change-detection seeding and by tests that verify removal behaviour.
    public func fetchAllIncludingDisabled() async throws -> [Track] {
        try await self.database.read { db in
            try Track.order(Column("added_at").desc).fetchAll(db)
        }
    }

    /// Fetches all tracks for `albumID`.
    public func fetchAll(albumID: Int64) async throws -> [Track] {
        try await self.database.read { db in
            try Track
                .filter(Column("album_id") == albumID)
                .filter(Column("disabled") == false)
                .order(Column("disc_number"), Column("track_number"))
                .fetchAll(db)
        }
    }

    /// Lightweight projection returned by ``fetchEnabledSeedInfo()`` for
    /// change-detector seeding without hydrating full `Track` records,
    /// `file_bookmark` BLOBs, or `extended_tags` JSON payloads.
    public struct SeedInfo: Sendable, Equatable {
        public let fileURL: String
        public let fileMtime: Int64
        public let fileSize: Int64
        public let hasTagMap: Bool

        public init(fileURL: String, fileMtime: Int64, fileSize: Int64, hasTagMap: Bool) {
            self.fileURL = fileURL
            self.fileMtime = fileMtime
            self.fileSize = fileSize
            self.hasTagMap = hasTagMap
        }
    }

    /// Lightweight projection returned by ``fetchResolverIndex()`` for
    /// O(N + M) batch playlist resolution.
    public struct ResolverEntry: Sendable, Equatable {
        public let id: Int64
        public let fileURL: String
        public let title: String?
        public let artistName: String?
        public let duration: Double
        public let disabled: Bool

        public init(
            id: Int64,
            fileURL: String,
            title: String?,
            artistName: String?,
            duration: Double,
            disabled: Bool
        ) {
            self.id = id
            self.fileURL = fileURL
            self.title = title
            self.artistName = artistName
            self.duration = duration
            self.disabled = disabled
        }
    }

    /// Fetches minimal change-detection fields for all enabled tracks using
    /// direct `sqlite3_step` column reads to avoid per-row GRDB `Row` boxing.
    public func fetchEnabledSeedInfo() async throws -> [SeedInfo] {
        try await self.database.read { db in
            let sql = "SELECT file_url, file_mtime, file_size, extended_tags IS NOT NULL FROM tracks WHERE disabled = 0"
            guard let conn = db.sqliteConnection else {
                let rows = try Row.fetchCursor(db, sql: sql)
                var result: [SeedInfo] = []
                while let row = try rows.next() {
                    result.append(SeedInfo(
                        fileURL: row[0],
                        fileMtime: row[1],
                        fileSize: row[2],
                        hasTagMap: (row[3] as Int64) != 0
                    ))
                }
                return result
            }
            var stmt: OpaquePointer?
            let rc = sqlite3_prepare_v2(conn, sql, -1, &stmt, nil)
            guard rc == SQLITE_OK, let stmt else {
                throw DatabaseError(resultCode: ResultCode(rawValue: rc), message: String(cString: sqlite3_errmsg(conn)))
            }
            defer { sqlite3_finalize(stmt) }
            var result: [SeedInfo] = []
            while true {
                let step = sqlite3_step(stmt)
                if step == SQLITE_ROW {
                    let urlPtr = sqlite3_column_text(stmt, 0)
                    let urlLen = Int(sqlite3_column_bytes(stmt, 0))
                    let url = urlPtr.map {
                        String(decoding: UnsafeBufferPointer(start: $0, count: urlLen), as: UTF8.self)
                    } ?? ""
                    let mtime = sqlite3_column_int64(stmt, 1)
                    let size = sqlite3_column_int64(stmt, 2)
                    let hasTagMap = sqlite3_column_int64(stmt, 3) != 0
                    result.append(SeedInfo(fileURL: url, fileMtime: mtime, fileSize: size, hasTagMap: hasTagMap))
                } else if step == SQLITE_DONE {
                    break
                } else {
                    throw DatabaseError(resultCode: ResultCode(rawValue: step), message: String(cString: sqlite3_errmsg(conn)))
                }
            }
            return result
        }
    }

    /// Fetches the lightweight track index used by batch playlist resolution.
    /// Includes disabled tracks so exact `file_url` lookups match
    /// ``fetchOne(fileURL:)`` while filename and metadata lookups filter to
    /// enabled rows.
    public func fetchResolverIndex() async throws -> [ResolverEntry] {
        try await self.database.read { db in
            let rows = try Row.fetchCursor(
                db,
                sql: """
                SELECT tracks.id, tracks.file_url, tracks.title, artists.name, tracks.duration, tracks.disabled
                FROM tracks
                LEFT JOIN artists ON artists.id = tracks.artist_id
                ORDER BY tracks.id
                """
            )
            var result: [ResolverEntry] = []
            while let row = try rows.next() {
                let id: Int64 = row[0]
                let fileURL: String = row[1]
                let title: String? = row[2]
                let artistName: String? = row[3]
                let duration: Double = row[4]
                let disabled: Bool = (row[5] as Int64) != 0
                result.append(ResolverEntry(
                    id: id,
                    fileURL: fileURL,
                    title: title,
                    artistName: artistName,
                    duration: duration,
                    disabled: disabled
                ))
            }
            return result
        }
    }

    /// Fetches the track whose `file_url` matches `url` (after normalisation).
    public func fetchOne(fileURL: String) async throws -> Track? {
        try await self.database.read { db in
            try Self.fetchOne(db, fileURL: fileURL)
        }
    }

    /// Fetches the track whose `file_url` matches `url` (after normalisation)
    /// on an open connection.
    public static func fetchOne(_ db: GRDB.Database, fileURL: String) throws -> Track? {
        let normalised = fileURL.precomposedStringWithCanonicalMapping
        return try Track.filter(Column("file_url") == normalised).fetchOne(db)
    }

    /// Returns the total number of tracks in the library.
    public func count() async throws -> Int {
        try await self.database.read { db in
            try Track.fetchCount(db)
        }
    }

    /// Hashable tracks still missing a content hash, oldest id first. `afterID`
    /// is a cursor so a caller can page through candidates without refetching
    /// ones it failed to hash; `limit` bounds a backfill batch.
    public func fetchMissingContentHash(limit: Int, afterID: Int64 = 0) async throws -> [Track] {
        try await self.database.read { db in
            try Self.hashableTracks
                .filter(Column("content_hash") == nil)
                .filter(Column("id") > afterID)
                .order(Column("id"))
                .limit(limit)
                .fetchAll(db)
        }
    }

    /// Number of tracks `fetchMissingContentHash` would still return, for
    /// backfill progress logging.
    public func countMissingContentHash() async throws -> Int {
        try await self.database.read { db in
            try Self.missingContentHashCount(db)
        }
    }

    /// Observes the number of hashable tracks still missing a content hash.
    /// Emits the current value on subscribe and again whenever it changes, so a
    /// backfill service can both start work at launch and react to re-imports
    /// (a changed file's re-import resets `content_hash` to NULL).
    public func observeMissingContentHashCount() async -> AsyncThrowingStream<Int, Error> {
        await self.database.observe { db in
            try Self.missingContentHashCount(db)
        }
    }

    /// Observes content-hash backfill progress (missing vs. total hashable) for
    /// the Phone Sync readiness row. Emits on subscribe and on every change.
    public func observeContentHashProgress() async -> AsyncThrowingStream<ContentHashProgress, Error> {
        await self.database.observe { db in
            try ContentHashProgress(
                missing: Self.missingContentHashCount(db),
                total: Self.hashableTrackCount(db)
            )
        }
    }

    private static func missingContentHashCount(_ db: GRDB.Database) throws -> Int {
        try self.hashableTracks
            .filter(Column("content_hash") == nil)
            .fetchCount(db)
    }

    private static func hashableTrackCount(_ db: GRDB.Database) throws -> Int {
        try self.hashableTracks.fetchCount(db)
    }

    /// Tracks eligible for content hashing: enabled, with a bookmark to read through.
    private static var hashableTracks: QueryInterfaceRequest<Track> {
        Track
            .filter(Column("disabled") == false)
            .filter(Column("file_bookmark") != nil)
    }

    // MARK: - Search

    /// Full-text search across title, artist, album, genre, and composer fields.
    ///
    /// Returns tracks ranked by FTS5 relevance. Returns an empty array for blank queries.
    public func search(query: String) async throws -> [Track] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }
        return try await self.database.read { db in
            try SQL.tracksFTSQuery(trimmed).fetchAll(db)
        }
    }

    /// Full-text search that also JOIN-fetches artist name and album cover-art path.
    ///
    /// Prefer this over `search(query:)` when rendering search-result rows so that
    /// artist names and artwork are available without additional lookups.
    public func searchRich(query: String) async throws -> [TrackSearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }
        return try await self.database.read { db in
            try SQL.tracksFTSRichQuery(trimmed).fetchAll(db)
        }
    }

    // MARK: - Smart folders

    /// Fetches tracks added within the last `days` days, newest first.
    public func recentlyAdded(days: Int = 30) async throws -> [Track] {
        let cutoff = Int64(Date().timeIntervalSince1970) - Int64(days * 86400)
        return try await self.database.read { db in
            try Track
                .filter(Column("disabled") == false)
                .filter(Column("added_at") >= cutoff)
                .order(Column("added_at").desc)
                .fetchAll(db)
        }
    }

    /// Fetches tracks played within the last `days` days, most-recently-played first.
    public func recentlyPlayed(days: Int = 90) async throws -> [Track] {
        let cutoff = Int64(Date().timeIntervalSince1970) - Int64(days * 86400)
        return try await self.database.read { db in
            try Track
                .filter(Column("disabled") == false)
                .filter(Column("last_played_at") >= cutoff)
                .order(Column("last_played_at").desc)
                .fetchAll(db)
        }
    }

    /// Fetches the top `limit` most-played tracks, highest play count first.
    public func mostPlayed(limit: Int = 100) async throws -> [Track] {
        try await self.database.read { db in
            try Track
                .filter(Column("disabled") == false)
                .filter(Column("play_count") > 0)
                .order(Column("play_count").desc)
                .limit(limit)
                .fetchAll(db)
        }
    }

    /// Fetches all tracks for a given artist ID.
    public func fetchAll(artistID: Int64) async throws -> [Track] {
        try await self.database.read { db in
            try Track
                .filter(Column("artist_id") == artistID)
                .filter(Column("disabled") == false)
                .order(Column("album_track_sort_key"), Column("title"))
                .fetchAll(db)
        }
    }

    /// Returns the track count for an artist (no row data loaded).
    public func count(artistID: Int64) async throws -> Int {
        try await self.database.read { db in
            try Track
                .filter(Column("artist_id") == artistID)
                .filter(Column("disabled") == false)
                .fetchCount(db)
        }
    }

    /// Returns the track count for an album (no row data loaded).
    public func count(albumID: Int64) async throws -> Int {
        try await self.database.read { db in
            try Track
                .filter(Column("album_id") == albumID)
                .filter(Column("disabled") == false)
                .fetchCount(db)
        }
    }

    /// Fetches all tracks for a given genre string.
    public func fetchAll(genre: String) async throws -> [Track] {
        try await self.database.read { db in
            try Track
                .filter(Column("genre") == genre)
                .filter(Column("disabled") == false)
                .order(Column("title"))
                .fetchAll(db)
        }
    }

    /// Fetches all tracks for a given composer string.
    public func fetchAll(composer: String) async throws -> [Track] {
        try await self.database.read { db in
            try Track
                .filter(Column("composer") == composer)
                .filter(Column("disabled") == false)
                .order(Column("title"))
                .fetchAll(db)
        }
    }

    /// Returns all distinct genre strings, sorted alphabetically.
    public func allGenres() async throws -> [String] {
        try await self.database.read { db in
            let sql = "SELECT DISTINCT genre FROM tracks WHERE genre IS NOT NULL AND disabled = 0 ORDER BY genre"
            let rows = try Row.fetchAll(db, sql: sql)
            return rows.compactMap { $0["genre"] as? String }
        }
    }

    /// Returns a dictionary mapping genre → track count.
    public func genreTrackCounts() async throws -> [String: Int] {
        try await self.database.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT genre, COUNT(*) AS cnt
                FROM tracks
                WHERE genre IS NOT NULL AND disabled = 0
                GROUP BY genre
            """)
            var counts: [String: Int] = [:]
            for row in rows {
                if let genre: String = row["genre"], let cnt: Int = row["cnt"] {
                    counts[genre] = cnt
                }
            }
            return counts
        }
    }

    /// Returns a dictionary mapping composer → track count.
    public func composerTrackCounts() async throws -> [String: Int] {
        try await self.database.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT composer, COUNT(*) AS cnt
                FROM tracks
                WHERE composer IS NOT NULL AND disabled = 0
                GROUP BY composer
            """)
            var counts: [String: Int] = [:]
            for row in rows {
                if let composer: String = row["composer"], let cnt: Int = row["cnt"] {
                    counts[composer] = cnt
                }
            }
            return counts
        }
    }

    /// Returns all distinct composer strings, sorted alphabetically.
    public func allComposers() async throws -> [String] {
        try await self.database.read { db in
            let sql = "SELECT DISTINCT composer FROM tracks WHERE composer IS NOT NULL AND disabled = 0 ORDER BY composer"
            let rows = try Row.fetchAll(db, sql: sql)
            return rows.compactMap { $0["composer"] as? String }
        }
    }

    // MARK: - Filename matching

    /// Looks up the first non-disabled track whose `file_url` ends with `filename`
    /// (case-insensitive). Used as a step-3 fallback in playlist resolution when
    /// the full URL no longer matches (e.g. the file was moved or re-tagged).
    public func findByFilename(_ filename: String) async throws -> Track? {
        guard !filename.isEmpty else { return nil }
        let normalised = filename.precomposedStringWithCanonicalMapping
        return try await self.database.read { db in
            // SQLite LIKE is case-insensitive for ASCII; use the `%/` prefix so we
            // don't accidentally match a different file that shares the same suffix.
            let pattern = "%/" + normalised.replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_")
            return try Track
                .filter(Column("disabled") == false)
                .filter(sql: "file_url LIKE ? ESCAPE '\\'", arguments: [pattern])
                .fetchOne(db)
        }
    }

    // MARK: - Metadata-driven matching

    /// Looks up a single track by artist + title, optionally constrained by
    /// duration (in seconds) within `tolerance` seconds.
    ///
    /// All comparisons are case-insensitive. Returns the highest-quality match
    /// (closest duration) or `nil` when no candidate is within tolerance.
    public func findByMetadata(
        artist: String?,
        title: String?,
        duration: TimeInterval? = nil,
        tolerance: TimeInterval = 2.0
    ) async throws -> Track? {
        guard let title, !title.isEmpty else { return nil }
        let titleNorm = title.precomposedStringWithCanonicalMapping
        let artistNorm = (artist ?? "").precomposedStringWithCanonicalMapping
        return try await self.database.read { db in
            // Join with artists to compare names case-insensitively.
            let sql = """
            SELECT tracks.* FROM tracks
            LEFT JOIN artists ON artists.id = tracks.artist_id
            WHERE tracks.disabled = 0
              AND lower(tracks.title) = lower(?)
              AND (? = '' OR lower(artists.name) = lower(?))
            """
            let candidates = try Track.fetchAll(db, sql: sql, arguments: [titleNorm, artistNorm, artistNorm])
            guard let target = duration else {
                return candidates.first
            }
            // Pick the candidate whose duration is closest to `target` and within tolerance.
            return candidates
                .filter { abs($0.duration - target) <= tolerance }
                .min { abs($0.duration - target) < abs($1.duration - target) }
        }
    }
}
