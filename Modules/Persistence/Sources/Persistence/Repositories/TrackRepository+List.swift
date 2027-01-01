import Foundation
import GRDB

// MARK: - TrackRepository lightweight projections

/// Lightweight list projections, batched ID lookup, and content-hash targets.
public extension TrackRepository {
    /// Column projection for table/list UI queries: omits heavy blobs AND cold
    /// fields not rendered in the Songs table so `Track.coldStorage` stays `nil`
    /// (0 B heap) for the vast majority of rows. Keeps `cover_art_hash` only
    /// for albumless singletons (`album_id IS NULL`), since album tracks resolve
    /// artwork through `AlbumRepository.fetchTitleAndCoverArtMap()`.
    static let tableColumnsSQL = """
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
    static let listColumnsSQL = """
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
    func fetchAllForList() async throws -> [Track] {
        try await self.database.read { db in
            try Track.fetchAll(
                db,
                sql: "SELECT \(Self.tableColumnsSQL) FROM tracks WHERE disabled = 0 ORDER BY added_at DESC"
            )
        }
    }

    /// Fetches all tracks including disabled ones, omitting heavy blobs.
    func fetchAllIncludingDisabledForList() async throws -> [Track] {
        try await self.database.read { db in
            try Track.fetchAll(
                db,
                sql: "SELECT \(Self.listColumnsSQL) FROM tracks ORDER BY added_at DESC"
            )
        }
    }

    /// Fetches enabled tracks for `albumID`, projecting only table columns.
    func fetchAllForList(albumID: Int64) async throws -> [Track] {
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
    func fetchAllForList(artistID: Int64) async throws -> [Track] {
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
    func fetchAllForList(genre: String) async throws -> [Track] {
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
    func fetchAllForList(composer: String) async throws -> [Track] {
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
    func fetchByIDs(_ ids: [Int64]) async throws -> [Track] {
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

    /// Minimal projection for `ContentHashService` backfill.
    struct ContentHashTarget: Sendable, Equatable {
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
    func fetchMissingContentHashTargets(limit: Int, afterID: Int64 = 0) async throws -> [ContentHashTarget] {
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
}
