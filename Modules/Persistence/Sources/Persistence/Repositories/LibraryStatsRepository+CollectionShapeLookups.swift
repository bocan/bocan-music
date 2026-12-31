import Foundation
import GRDB
import SQLite3

// MARK: - LibraryStatsRepository collection shape lookups

extension LibraryStatsRepository {
    static func fetchArtistNames(_ db: GRDB.Database, ids: [Int64]) throws -> [Int64: String] {
        guard !ids.isEmpty else { return [:] }
        var map: [Int64: String] = [:]
        map.reserveCapacity(ids.count)
        try Self.forEachIDChunk(
            db,
            ids: ids,
            sqlBuilder: { placeholders in
                "SELECT id, name FROM artists WHERE id IN (\(placeholders))"
            },
            onRow: { stmt in
                map[sqlite3_column_int64(stmt, 0)] = Self.columnString(stmt, 1)
            }
        )
        return map
    }

    /// Fallback for a wide tie at the top cutoff: one bounded query instead of
    /// binding every tied artist ID into an `IN` list.
    static func fetchDeepestArtistRows(_ db: GRDB.Database) throws -> [LibraryCollectionShapeReport.DeepArtist] {
        var result: [LibraryCollectionShapeReport.DeepArtist] = []
        try Self.forEachRow(
            db,
            sql: """
            SELECT artists.id, artists.name, COUNT(*) AS album_count
            FROM albums
            JOIN artists ON artists.id = albums.album_artist_id
            WHERE EXISTS (
                SELECT 1 FROM tracks
                WHERE tracks.album_id = albums.id AND tracks.disabled = 0
            )
            GROUP BY albums.album_artist_id
            ORDER BY album_count DESC, artists.name ASC
            LIMIT 5
            """
        ) { stmt in
            result.append(LibraryCollectionShapeReport.DeepArtist(
                id: sqlite3_column_int64(stmt, 0),
                name: Self.columnString(stmt, 1),
                albumCount: Int(sqlite3_column_int64(stmt, 2))
            ))
        }
        return result
    }

    static func deepestArtistsFallback(
        _ db: GRDB.Database,
        candidates: [(id: Int64, count: Int)]
    ) throws -> [LibraryCollectionShapeReport.DeepArtist] {
        var names: [Int64: String] = [:]
        try Self.forEachRow(db, sql: "SELECT id, name FROM artists") { stmt in
            names[sqlite3_column_int64(stmt, 0)] = Self.columnString(stmt, 1)
        }
        var resolved: [LibraryCollectionShapeReport.DeepArtist] = []
        for item in candidates {
            if let name = names[item.id] {
                resolved.append(.init(id: item.id, name: name, albumCount: item.count))
            }
        }
        resolved.sort {
            $0.albumCount != $1.albumCount ? $0.albumCount > $1.albumCount : Self.binaryPrecedes($0.name, $1.name)
        }
        return Array(resolved.prefix(5))
    }

    static func fetchExtremeTrack(
        _ db: GRDB.Database,
        id: Int64
    ) throws -> LibraryCollectionShapeReport.ExtremeTrack? {
        var result: LibraryCollectionShapeReport.ExtremeTrack?
        try Self.forEachRow(
            db,
            sql: """
            SELECT tracks.id, tracks.title, tracks.album_id, albums.title, tracks.duration
            FROM tracks
            LEFT JOIN albums ON albums.id = tracks.album_id
            WHERE tracks.id = ?
            """,
            bind: { stmt in sqlite3_bind_int64(stmt, 1, id) },
            onRow: { stmt in
                result = LibraryCollectionShapeReport.ExtremeTrack(
                    id: sqlite3_column_int64(stmt, 0),
                    trackTitle: Self.columnString(stmt, 1),
                    albumID: Self.columnOptionalInt64(stmt, 2),
                    albumTitle: Self.columnOptionalString(stmt, 3),
                    duration: sqlite3_column_double(stmt, 4)
                )
            }
        )
        return result
    }

    static func fetchExtremeAlbum(
        _ db: GRDB.Database,
        id: Int64,
        totalSeconds: Double,
        trackCount: Int
    ) throws -> LibraryCollectionShapeReport.ExtremeAlbum? {
        var result: LibraryCollectionShapeReport.ExtremeAlbum?
        try Self.forEachRow(
            db,
            sql: """
            SELECT albums.id, albums.title, artists.name
            FROM albums
            LEFT JOIN artists ON artists.id = albums.album_artist_id
            WHERE albums.id = ?
            """,
            bind: { stmt in sqlite3_bind_int64(stmt, 1, id) },
            onRow: { stmt in
                result = LibraryCollectionShapeReport.ExtremeAlbum(
                    id: sqlite3_column_int64(stmt, 0),
                    albumTitle: Self.columnString(stmt, 1),
                    albumArtistName: Self.columnOptionalString(stmt, 2),
                    totalSeconds: totalSeconds,
                    trackCount: trackCount
                )
            }
        )
        return result
    }
}
