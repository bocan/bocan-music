import Foundation
import GRDB

// MARK: - Search, smart folders & matching queries

/// Track search, smart-folder, grouping, filename, and metadata query helpers.
public extension TrackRepository {
    // MARK: - Search

    /// Full-text search across title, artist, album, genre, and composer fields.
    ///
    /// Returns tracks ranked by FTS5 relevance. Returns an empty array for blank queries.
    func search(query: String) async throws -> [Track] {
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
    func searchRich(query: String) async throws -> [TrackSearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }
        return try await self.database.read { db in
            try SQL.tracksFTSRichQuery(trimmed).fetchAll(db)
        }
    }

    // MARK: - Smart folders

    /// Fetches tracks added within the last `days` days, newest first.
    func recentlyAdded(days: Int = 30) async throws -> [Track] {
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
    func recentlyPlayed(days: Int = 90) async throws -> [Track] {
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
    func mostPlayed(limit: Int = 100) async throws -> [Track] {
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
    func fetchAll(artistID: Int64) async throws -> [Track] {
        try await self.database.read { db in
            try Track
                .filter(Column("artist_id") == artistID)
                .filter(Column("disabled") == false)
                .order(Column("album_track_sort_key"), Column("title"))
                .fetchAll(db)
        }
    }

    /// Returns the track count for an artist (no row data loaded).
    func count(artistID: Int64) async throws -> Int {
        try await self.database.read { db in
            try Track
                .filter(Column("artist_id") == artistID)
                .filter(Column("disabled") == false)
                .fetchCount(db)
        }
    }

    /// Returns the track count for an album (no row data loaded).
    func count(albumID: Int64) async throws -> Int {
        try await self.database.read { db in
            try Track
                .filter(Column("album_id") == albumID)
                .filter(Column("disabled") == false)
                .fetchCount(db)
        }
    }

    /// Fetches all tracks for a given genre string.
    func fetchAll(genre: String) async throws -> [Track] {
        try await self.database.read { db in
            try Track
                .filter(Column("genre") == genre)
                .filter(Column("disabled") == false)
                .order(Column("title"))
                .fetchAll(db)
        }
    }

    /// Fetches all tracks for a given composer string.
    func fetchAll(composer: String) async throws -> [Track] {
        try await self.database.read { db in
            try Track
                .filter(Column("composer") == composer)
                .filter(Column("disabled") == false)
                .order(Column("title"))
                .fetchAll(db)
        }
    }

    /// Returns all distinct genre strings, sorted alphabetically.
    func allGenres() async throws -> [String] {
        try await self.database.read { db in
            let sql = "SELECT DISTINCT genre FROM tracks WHERE genre IS NOT NULL AND disabled = 0 ORDER BY genre"
            let rows = try Row.fetchAll(db, sql: sql)
            return rows.compactMap { $0["genre"] as? String }
        }
    }

    /// Returns a dictionary mapping genre → track count.
    func genreTrackCounts() async throws -> [String: Int] {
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
    func composerTrackCounts() async throws -> [String: Int] {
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
    func allComposers() async throws -> [String] {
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
    func findByFilename(_ filename: String) async throws -> Track? {
        guard !filename.isEmpty else { return nil }
        let normalised = filename.precomposedStringWithCanonicalMapping
        return try await self.database.read { db in
            let pattern = "%/" + normalised.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_")
            return try Track
                .filter(Column("disabled") == false)
                .filter(sql: "file_url LIKE ? ESCAPE '\\'", arguments: [pattern])
                .order(Column("id"))
                .fetchOne(db)
        }
    }

    // MARK: - Metadata-driven matching

    /// Looks up a single track by artist + title, optionally constrained by
    /// duration (in seconds) within `tolerance` seconds.
    ///
    /// All comparisons are case-insensitive. Returns the highest-quality match
    /// (closest duration) or `nil` when no candidate is within tolerance.
    func findByMetadata(
        artist: String?,
        title: String?,
        duration: TimeInterval? = nil,
        tolerance: TimeInterval = 2.0
    ) async throws -> Track? {
        guard let title, !title.isEmpty else { return nil }
        let titleNorm = title.precomposedStringWithCanonicalMapping
        let artistNorm = (artist ?? "").precomposedStringWithCanonicalMapping
        return try await self.database.read { db in
            let sql = """
            SELECT tracks.* FROM tracks
            LEFT JOIN artists ON artists.id = tracks.artist_id
            WHERE tracks.disabled = 0
              AND lower(tracks.title) = lower(?)
              AND (? = '' OR lower(artists.name) = lower(?))
            ORDER BY tracks.id
            """
            let candidates = try Track.fetchAll(db, sql: sql, arguments: [titleNorm, artistNorm, artistNorm])
            guard let target = duration else {
                return candidates.first
            }
            return candidates
                .filter { abs($0.duration - target) <= tolerance }
                .min { abs($0.duration - target) < abs($1.duration - target) }
        }
    }
}
