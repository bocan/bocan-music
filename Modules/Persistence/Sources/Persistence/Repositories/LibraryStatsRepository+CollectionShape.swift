import Foundation
import GRDB
import SQLite3

// MARK: - LibraryCollectionShapeReport

/// The shape of the collection for the Library Summary window (#373): when
/// the music was made, how deep each artist runs, and the outliers. Framings
/// chosen to surprise: ownership and listening are reported side by side per
/// decade because the gap between them is the interesting bit.
public struct LibraryCollectionShapeReport: Equatable, Sendable {
    /// One release year's track count.
    public struct YearCount: Equatable, Sendable, Identifiable {
        public var id: Int {
            self.year
        }

        public let year: Int
        public let count: Int
    }

    /// One decade's ownership versus listening. `decade` is the leading year
    /// (1990 means the 1990s).
    public struct DecadeShare: Equatable, Sendable, Identifiable {
        public var id: Int {
            self.decade
        }

        public let decade: Int
        public let trackCount: Int
        /// Seconds of music owned from this decade (sum of durations).
        public let ownedSeconds: Double
        /// Seconds actually listened (sum of per-track play time).
        public let playedSeconds: Double
    }

    /// One of the deepest catalogues: an album artist and their album count.
    public struct DeepArtist: Equatable, Sendable, Identifiable {
        public let id: Int64
        public let name: String
        public let albumCount: Int
    }

    /// A duration outlier track.
    public struct ExtremeTrack: Equatable, Sendable, Identifiable {
        public let id: Int64
        public let trackTitle: String
        /// Navigation target for the row, when the track has one.
        public let albumID: Int64?
        public let albumTitle: String?
        public let duration: Double
    }

    /// The longest album by total running time.
    public struct ExtremeAlbum: Equatable, Sendable, Identifiable {
        public let id: Int64
        public let albumTitle: String
        public let albumArtistName: String?
        public let totalSeconds: Double
        public let trackCount: Int
    }

    /// One decade's average album length (albums with at least
    /// ``LibraryStatsRepository/minimumAlbumTracksForLength`` tracks, so
    /// singles and EP stubs don't drag the mean down).
    public struct DecadeAlbumLength: Equatable, Sendable, Identifiable {
        public var id: Int {
            self.decade
        }

        public let decade: Int
        public let averageSeconds: Double
        public let albumCount: Int
    }

    /// Track counts per plausible release year, ascending.
    public let years: [YearCount]
    /// Enabled tracks with no usable year: the honest gap under the histogram.
    public let undatedTrackCount: Int
    /// Ownership versus listening per decade, ascending.
    public let decades: [DecadeShare]

    /// Artists credited on at least one enabled track.
    public let artistCount: Int
    /// The long tail: artists with exactly one enabled track.
    public let singleTrackArtistCount: Int
    /// Album artists with ``LibraryStatsRepository/deepArtistAlbumThreshold``
    /// or more albums.
    public let deepArtistCount: Int
    /// The deepest catalogues, most albums first.
    public let deepestArtists: [DeepArtist]

    public let longestTrack: ExtremeTrack?
    public let shortestTrack: ExtremeTrack?
    public let longestAlbum: ExtremeAlbum?
    /// Average album length per decade, ascending.
    public let albumLengthByDecade: [DecadeAlbumLength]
}

// MARK: - Collection shape queries

/// The Collection Shape detectors (#373), split from the other report slices
/// so each file stays focused.
public extension LibraryStatsRepository {
    /// Album artists with at least this many albums count as a deep catalogue.
    static let deepArtistAlbumThreshold = 10
    /// Albums need at least this many tracks to join the album-length means.
    static let minimumAlbumTracksForLength = 4

    /// Runs every collection-shape query in one read transaction using a
    /// single `sqlite3_step` scan over `tracks` and one lightweight scan over
    /// `albums`.
    func fetchCollectionShape() async throws -> LibraryCollectionShapeReport {
        // Mirrors the hygiene detector's plausibility bounds so both tabs
        // agree on what a junk year is.
        let maxYear = Calendar.current.component(.year, from: Date()) + 1
        return try await self.database.read { db in
            try Self.computeCollectionShape(db, maxYear: maxYear)
        }
    }
}

private extension LibraryStatsRepository {
    /// Same bound as the hygiene detector's `earliestPlausibleYear`.
    static let earliestYear = 1900

    struct AlbumInfo {
        let id: Int64
        let albumArtistID: Int64?
        let year: Int?
        var trackCount: Int = 0
        var totalSeconds: Double = 0
    }

    struct DecadeAccumulator {
        var trackCount: Int = 0
        var ownedSeconds: Double = 0
        var playedSeconds: Double = 0
    }

    struct AlbumDecadeAccumulator {
        var sumSeconds: Double = 0
        var albumCount: Int = 0
    }

    // swiftlint:disable function_body_length
    static func computeCollectionShape(
        _ db: GRDB.Database,
        maxYear: Int
    ) throws -> LibraryCollectionShapeReport {
        let minYear = Self.earliestYear
        let yearSpan = max(0, maxYear - minYear + 1)
        let firstDecade = (minYear / 10) * 10
        let lastDecade = (maxYear / 10) * 10
        let decadeSpan = max(0, (lastDecade - firstDecade) / 10 + 1)

        // 1. Load albums (compact metadata).
        let maxAlbumHint = try Self.maxRowID(db, table: "albums")
        let denseAlbumLimit = min(max(maxAlbumHint + 1, 64), 500_001)
        var albumIndexByDenseID = Array(repeating: -1, count: denseAlbumLimit)
        var albumIndexOverflow: [Int64: Int] = [:]
        var albums: [AlbumInfo] = []
        albums.reserveCapacity(maxAlbumHint)

        try Self.forEachRow(
            db,
            sql: "SELECT id, album_artist_id, year FROM albums"
        ) { stmt in
            let id = sqlite3_column_int64(stmt, 0)
            let artistID = Self.columnOptionalInt64(stmt, 1)
            let year = Self.columnOptionalInt(stmt, 2)
            let idx = albums.count
            albums.append(AlbumInfo(id: id, albumArtistID: artistID, year: year))
            if id >= 0, id < Int64(denseAlbumLimit) {
                albumIndexByDenseID[Int(id)] = idx
            } else {
                albumIndexOverflow[id] = idx
            }
        }

        // 2. Single pass over enabled tracks.
        let maxArtistHint = try Self.maxRowID(db, table: "artists")
        let denseArtistLimit = min(max(maxArtistHint + 1, 64), 500_001)
        var artistCountsDense = Array(repeating: 0, count: denseArtistLimit)
        var artistCountsOverflow: [Int64: Int] = [:]

        var yearCounts = Array(repeating: 0, count: yearSpan)
        var decadeAccum = Array(repeating: DecadeAccumulator(), count: decadeSpan)
        var undatedCount = 0

        var longestID: Int64 = -1
        var longestDuration = -Double.infinity
        var shortestID: Int64 = -1
        var shortestDuration = Double.infinity

        try Self.forEachRow(
            db,
            sql: "SELECT id, year, duration, play_duration_total, artist_id, album_id FROM tracks WHERE disabled = 0"
        ) { stmt in
            let trackID = sqlite3_column_int64(stmt, 0)
            let duration = sqlite3_column_type(stmt, 2) != SQLITE_NULL ? sqlite3_column_double(stmt, 2) : 0.0
            let played = sqlite3_column_type(stmt, 3) != SQLITE_NULL ? sqlite3_column_double(stmt, 3) : 0.0

            if sqlite3_column_type(stmt, 1) != SQLITE_NULL {
                let year = Int(sqlite3_column_int64(stmt, 1))
                if year >= minYear, year <= maxYear {
                    yearCounts[year - minYear] &+= 1
                    let dIdx = ((year / 10) * 10 - firstDecade) / 10
                    decadeAccum[dIdx].trackCount &+= 1
                    decadeAccum[dIdx].ownedSeconds += duration
                    decadeAccum[dIdx].playedSeconds += played
                } else {
                    undatedCount &+= 1
                }
            } else {
                undatedCount &+= 1
            }

            if sqlite3_column_type(stmt, 4) != SQLITE_NULL {
                let artistID = sqlite3_column_int64(stmt, 4)
                if artistID >= 0, artistID < Int64(denseArtistLimit) {
                    artistCountsDense[Int(artistID)] &+= 1
                } else {
                    artistCountsOverflow[artistID, default: 0] &+= 1
                }
            }

            if sqlite3_column_type(stmt, 5) != SQLITE_NULL {
                let albumID = sqlite3_column_int64(stmt, 5)
                let aIdx: Int
                if albumID >= 0, albumID < Int64(denseAlbumLimit) {
                    aIdx = albumIndexByDenseID[Int(albumID)]
                } else {
                    aIdx = albumIndexOverflow[albumID] ?? -1
                }
                if aIdx >= 0 {
                    albums[aIdx].trackCount &+= 1
                    albums[aIdx].totalSeconds += duration
                }
            }

            if duration > 0 {
                if duration > longestDuration {
                    longestDuration = duration
                    longestID = trackID
                }
                if duration < shortestDuration {
                    shortestDuration = duration
                    shortestID = trackID
                }
            }
        }

        // 3. Finalize year histogram and decade shares.
        var years: [LibraryCollectionShapeReport.YearCount] = []
        years.reserveCapacity(min(yearSpan, 128))
        for offset in 0 ..< yearSpan where yearCounts[offset] > 0 {
            years.append(.init(year: minYear + offset, count: yearCounts[offset]))
        }

        var decades: [LibraryCollectionShapeReport.DecadeShare] = []
        decades.reserveCapacity(decadeSpan)
        for offset in 0 ..< decadeSpan where decadeAccum[offset].trackCount > 0 {
            let acc = decadeAccum[offset]
            decades.append(.init(
                decade: firstDecade + offset * 10,
                trackCount: acc.trackCount,
                ownedSeconds: acc.ownedSeconds,
                playedSeconds: acc.playedSeconds
            ))
        }

        // 4. Finalize track-artist depth.
        var artistCount = 0
        var singleTrackArtistCount = 0
        for count in artistCountsDense where count > 0 {
            artistCount &+= 1
            if count == 1 { singleTrackArtistCount &+= 1 }
        }
        for count in artistCountsOverflow.values where count > 0 {
            artistCount &+= 1
            if count == 1 { singleTrackArtistCount &+= 1 }
        }

        // 5. Roll up album-level metrics: deep artists, longest album, decade averages.
        var albumArtistAlbumCountsDense = Array(repeating: 0, count: denseArtistLimit)
        var albumArtistAlbumCountsOverflow: [Int64: Int] = [:]
        var albumDecades = Array(repeating: AlbumDecadeAccumulator(), count: decadeSpan)
        var longestAlbumID: Int64 = -1
        var longestAlbumSeconds = -Double.infinity
        var longestAlbumTrackCount = 0

        for album in albums where album.trackCount > 0 {
            if let aaID = album.albumArtistID {
                if aaID >= 0, aaID < Int64(denseArtistLimit) {
                    albumArtistAlbumCountsDense[Int(aaID)] &+= 1
                } else {
                    albumArtistAlbumCountsOverflow[aaID, default: 0] &+= 1
                }
            }
            if album.totalSeconds > longestAlbumSeconds {
                longestAlbumSeconds = album.totalSeconds
                longestAlbumID = album.id
                longestAlbumTrackCount = album.trackCount
            }
            if album.trackCount >= Self.minimumAlbumTracksForLength,
               let year = album.year, year >= minYear, year <= maxYear
            {
                let dIdx = ((year / 10) * 10 - firstDecade) / 10
                albumDecades[dIdx].sumSeconds += album.totalSeconds
                albumDecades[dIdx].albumCount &+= 1
            }
        }

        var deepArtistCount = 0
        var artistAlbumCandidates: [(id: Int64, count: Int)] = []
        for idx in 0 ..< denseArtistLimit {
            let cnt = albumArtistAlbumCountsDense[idx]
            if cnt > 0 {
                if cnt >= Self.deepArtistAlbumThreshold { deepArtistCount &+= 1 }
                artistAlbumCandidates.append((id: Int64(idx), count: cnt))
            }
        }
        for (id, cnt) in albumArtistAlbumCountsOverflow where cnt > 0 {
            if cnt >= Self.deepArtistAlbumThreshold { deepArtistCount &+= 1 }
            artistAlbumCandidates.append((id: id, count: cnt))
        }

        // Only fetch artist names for top candidates (anything tied with or above the 5th highest count).
        let deepestArtists: [LibraryCollectionShapeReport.DeepArtist]
        if artistAlbumCandidates.isEmpty {
            deepestArtists = []
        } else {
            let threshold: Int
            if artistAlbumCandidates.count <= 5 {
                threshold = 1
            } else {
                var topCounts = artistAlbumCandidates.map(\.count)
                topCounts.sort(by: >)
                threshold = topCounts[4]
            }
            let finalists = artistAlbumCandidates.filter { $0.count >= threshold }
            let artistNames = try Self.fetchArtistNames(db, ids: finalists.map(\.id))
            var resolved: [LibraryCollectionShapeReport.DeepArtist] = []
            resolved.reserveCapacity(finalists.count)
            for item in finalists {
                if let name = artistNames[item.id] {
                    resolved.append(.init(id: item.id, name: name, albumCount: item.count))
                }
            }
            resolved.sort {
                if $0.albumCount != $1.albumCount { return $0.albumCount > $1.albumCount }
                return Self.binaryPrecedes($0.name, $1.name)
            }
            // If an album_artist_id had no matching row in `artists`, fall back to full load.
            if resolved.count < min(5, artistAlbumCandidates.count) {
                deepestArtists = try Self.deepestArtistsFallback(db, candidates: artistAlbumCandidates)
            } else {
                deepestArtists = Array(resolved.prefix(5))
            }
        }

        var albumLengthByDecade: [LibraryCollectionShapeReport.DecadeAlbumLength] = []
        albumLengthByDecade.reserveCapacity(decadeSpan)
        for offset in 0 ..< decadeSpan where albumDecades[offset].albumCount > 0 {
            let acc = albumDecades[offset]
            albumLengthByDecade.append(.init(
                decade: firstDecade + offset * 10,
                averageSeconds: acc.sumSeconds / Double(acc.albumCount),
                albumCount: acc.albumCount
            ))
        }

        // 6. Primary-key lookups for at most 3 outlier rows.
        let longestTrack = longestID >= 0 ? try Self.fetchExtremeTrack(db, id: longestID) : nil
        let shortestTrack = shortestID >= 0 ? try Self.fetchExtremeTrack(db, id: shortestID) : nil
        let longestAlbum = longestAlbumID >= 0
            ? try Self.fetchExtremeAlbum(db, id: longestAlbumID, totalSeconds: longestAlbumSeconds, trackCount: longestAlbumTrackCount)
            : nil

        return LibraryCollectionShapeReport(
            years: years,
            undatedTrackCount: undatedCount,
            decades: decades,
            artistCount: artistCount,
            singleTrackArtistCount: singleTrackArtistCount,
            deepArtistCount: deepArtistCount,
            deepestArtists: deepestArtists,
            longestTrack: longestTrack,
            shortestTrack: shortestTrack,
            longestAlbum: longestAlbum,
            albumLengthByDecade: albumLengthByDecade
        )
    }

    // swiftlint:enable function_body_length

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
            }
        ) { stmt in
            map[sqlite3_column_int64(stmt, 0)] = Self.columnString(stmt, 1)
        }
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
            if $0.albumCount != $1.albumCount { return $0.albumCount > $1.albumCount }
            return Self.binaryPrecedes($0.name, $1.name)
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
            bind: { stmt in sqlite3_bind_int64(stmt, 1, id) }
        ) { stmt in
            result = LibraryCollectionShapeReport.ExtremeTrack(
                id: sqlite3_column_int64(stmt, 0),
                trackTitle: Self.columnString(stmt, 1),
                albumID: Self.columnOptionalInt64(stmt, 2),
                albumTitle: Self.columnOptionalString(stmt, 3),
                duration: sqlite3_column_double(stmt, 4)
            )
        }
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
            bind: { stmt in sqlite3_bind_int64(stmt, 1, id) }
        ) { stmt in
            result = LibraryCollectionShapeReport.ExtremeAlbum(
                id: sqlite3_column_int64(stmt, 0),
                albumTitle: Self.columnString(stmt, 1),
                albumArtistName: Self.columnOptionalString(stmt, 2),
                totalSeconds: totalSeconds,
                trackCount: trackCount
            )
        }
        return result
    }
}
