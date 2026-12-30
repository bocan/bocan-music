import Foundation
import GRDB
import SQLite3

// MARK: - LibraryStatsRepository collection shape lookups

extension LibraryStatsRepository {
    static func fetchArtistNames(_ db: GRDB.Database, ids: [Int64]) throws -> [Int64: String] {
        guard !ids.isEmpty else { return [:] }
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        var map: [Int64: String] = [:]
        map.reserveCapacity(ids.count)
        try Self.forEachRow(
            db,
            sql: "SELECT id, name FROM artists WHERE id IN (\(placeholders))",
            bind: { stmt in
                for (i, id) in ids.enumerated() {
                    sqlite3_bind_int64(stmt, Int32(i + 1), id)
                }
            },
            onRow: { stmt in
                map[sqlite3_column_int64(stmt, 0)] = Self.columnString(stmt, 1)
            }
        )
        return map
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
