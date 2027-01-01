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

    /// Column projection for table/list UI queries: omits heavy blobs AND cold
    /// fields not rendered in the Songs table so `Track._cold` stays `nil`
    /// (0 B heap) for the vast majority of rows. Keeps `cover_art_hash` only
    /// for albumless singletons (`album_id IS NULL`), since album tracks resolve
    /// artwork through `AlbumRepository.fetchTitleAndCoverArtMap()`.
    public static let tableColumnsSQL = """
    id, file_url, NULL AS file_bookmark, file_size, file_mtime, file_format,
    duration, sample_rate, bit_depth, bitrate, channel_count, is_lossless,
    title, artist_id, album_artist_id, album_id, track_number, track_total,
    disc_number, disc_total, year, year_text, genre, composer, bpm, key,
    NULL AS isrc, NULL AS musicbrainz_track_id, musicbrainz_recording_id,
    NULL AS acoustid_fingerprint, NULL AS acoustid_id,
    NULL AS musicbrainz_artist_id, NULL AS musicbrainz_album_artist_id,
    NULL AS musicbrainz_release_id, NULL AS musicbrainz_release_group_id,
    NULL AS replaygain_track_gain, NULL AS replaygain_track_peak,
    NULL AS replaygain_album_gain, NULL AS replaygain_album_peak,
    NULL AS provenance_suspected, NULL AS provenance_confidence,
    NULL AS provenance_shelf_hz, NULL AS provenance_analysed_at,
    play_count, skip_count, last_played_at, rating, loved,
    excluded_from_shuffle, play_duration_total, NULL AS skip_after_seconds,
    NULL AS file_path_display, NULL AS content_hash, disabled, user_edited,
    needs_conflict_review, NULL AS album_track_sort_key,
    CASE WHEN album_id IS NULL THEN cover_art_hash ELSE NULL END AS cover_art_hash,
    NULL AS extended_tags, added_at, updated_at
    """

    /// Column projection for manifest/transcode queries that omits the three
    /// large per-track blobs (`file_bookmark`, `extended_tags`,
    /// `acoustid_fingerprint`), cutting hydrated heap memory by ~70–85%.
    public static let listColumnsSQL = """
    id, file_url, NULL AS file_bookmark, file_size, file_mtime, file_format,
    duration, sample_rate, bit_depth, bitrate, channel_count, is_lossless,
    title, artist_id, album_artist_id, album_id, track_number, track_total,
    disc_number, disc_total, year, year_text, genre, composer, bpm, key,
    isrc, musicbrainz_track_id, musicbrainz_recording_id,
    NULL AS acoustid_fingerprint, acoustid_id, musicbrainz_artist_id,
    musicbrainz_album_artist_id, musicbrainz_release_id,
    musicbrainz_release_group_id, replaygain_track_gain,
    replaygain_track_peak, replaygain_album_gain, replaygain_album_peak,
    provenance_suspected, provenance_confidence, provenance_shelf_hz,
    provenance_analysed_at, play_count, skip_count, last_played_at, rating,
    loved, excluded_from_shuffle, play_duration_total, skip_after_seconds,
    file_path_display, content_hash, disabled, user_edited,
    needs_conflict_review, album_track_sort_key, cover_art_hash,
    NULL AS extended_tags, added_at, updated_at
    """

    /// Fetches all enabled tracks, newest first, projecting only table columns
    /// (omitting blobs and unused cold fields).
    public func fetchAllForList() async throws -> [Track] {
        try await self.database.read { db in
            try Track.fetchAll(
                db,
                sql: "SELECT \(Self.tableColumnsSQL) FROM tracks WHERE disabled = 0 ORDER BY added_at DESC"
            )
        }
    }

    /// Fetches all tracks including disabled ones, omitting heavy blobs.
    public func fetchAllIncludingDisabledForList() async throws -> [Track] {
        try await self.database.read { db in
            try Track.fetchAll(
                db,
                sql: "SELECT \(Self.listColumnsSQL) FROM tracks ORDER BY added_at DESC"
            )
        }
    }

    /// Fetches enabled tracks for `albumID`, projecting only table columns.
    public func fetchAllForList(albumID: Int64) async throws -> [Track] {
        try await self.database.read { db in
            try Track.fetchAll(
                db,
                sql: """
                SELECT \(Self.tableColumnsSQL) FROM tracks
                WHERE album_id = ? AND disabled = 0
                ORDER BY disc_number, track_number
                """,
                arguments: [albumID]
            )
        }
    }

    /// Fetches enabled tracks for `artistID`, projecting only table columns.
    public func fetchAllForList(artistID: Int64) async throws -> [Track] {
        try await self.database.read { db in
            try Track.fetchAll(
                db,
                sql: """
                SELECT \(Self.tableColumnsSQL) FROM tracks
                WHERE artist_id = ? AND disabled = 0
                ORDER BY album_track_sort_key, title
                """,
                arguments: [artistID]
            )
        }
    }

    /// Fetches enabled tracks in `genre`, projecting only table columns.
    public func fetchAllForList(genre: String) async throws -> [Track] {
        try await self.database.read { db in
            try Track.fetchAll(
                db,
                sql: """
                SELECT \(Self.tableColumnsSQL) FROM tracks
                WHERE genre = ? AND disabled = 0
                ORDER BY title
                """,
                arguments: [genre]
            )
        }
    }

    /// Fetches enabled tracks by `composer`, projecting only table columns.
    public func fetchAllForList(composer: String) async throws -> [Track] {
        try await self.database.read { db in
            try Track.fetchAll(
                db,
                sql: """
                SELECT \(Self.tableColumnsSQL) FROM tracks
                WHERE composer = ? AND disabled = 0
                ORDER BY title
                """,
                arguments: [composer]
            )
        }
    }

    /// Fetches full `Track` records for a specific set of IDs (chunked safely
    /// below SQLite's bound-parameter limit). Returns matching rows in the
    /// order of `ids`; IDs not found are skipped.
    public func fetchByIDs(_ ids: [Int64]) async throws -> [Track] {
        guard !ids.isEmpty else { return [] }
        return try await self.database.read { db in
            var rowsByID: [Int64: Track] = [:]
            rowsByID.reserveCapacity(ids.count)
            for start in stride(from: 0, to: ids.count, by: 500) {
                let chunk = Array(ids[start ..< min(start + 500, ids.count)])
                let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                let rows = try Track.fetchAll(
                    db,
                    sql: "SELECT * FROM tracks WHERE id IN (\(marks))",
                    arguments: StatementArguments(chunk)
                )
                for row in rows {
                    if let id = row.id {
                        rowsByID[id] = row
                    }
                }
            }
            return ids.compactMap { rowsByID[$0] }
        }
    }

    /// Fetches only the security-scoped bookmark blob for one track.
    public func fetchBookmark(id: Int64) async throws -> Data? {
        try await self.database.read { db in
            try Data.fetchOne(
                db,
                sql: "SELECT file_bookmark FROM tracks WHERE id = ?",
                arguments: [id]
            )
        }
    }

    /// Minimal projection for `ContentHashService` backfill.
    public struct ContentHashTarget: Sendable, Equatable {
        public let id: Int64
        public let fileURL: String
        public let fileBookmark: Data?

        public init(id: Int64, fileURL: String, fileBookmark: Data?) {
            self.id = id
            self.fileURL = fileURL
            self.fileBookmark = fileBookmark
        }
    }

    /// Fetches only `(id, file_url, file_bookmark)` for hashable tracks missing
    /// a content hash.
    public func fetchMissingContentHashTargets(limit: Int, afterID: Int64 = 0) async throws -> [ContentHashTarget] {
        try await self.database.read { db in
            let rows = try Row.fetchCursor(
                db,
                sql: """
                SELECT id, file_url, file_bookmark FROM tracks
                WHERE disabled = 0
                  AND file_bookmark IS NOT NULL
                  AND content_hash IS NULL
                  AND id > ?
                ORDER BY id
                LIMIT ?
                """,
                arguments: [afterID, limit]
            )
            var result: [ContentHashTarget] = []
            while let row = try rows.next() {
                result.append(ContentHashTarget(
                    id: row[0],
                    fileURL: row[1],
                    fileBookmark: row[2]
                ))
            }
            return result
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
                        String(bytes: UnsafeBufferPointer(start: $0, count: urlLen), encoding: .utf8) ?? ""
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
}
