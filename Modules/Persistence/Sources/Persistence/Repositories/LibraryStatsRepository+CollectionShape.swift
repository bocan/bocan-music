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
        var trackCount = 0
        var totalSeconds = SQLiteSum()
    }

    struct DecadeAccumulator {
        var trackCount = 0
        var ownedSeconds = SQLiteSum()
        var playedSeconds = SQLiteSum()
    }

    struct AlbumDecadeAccumulator {
        var sumSeconds = SQLiteSum()
        var albumCount = 0
    }

    private struct CollectionShapeState {
        let minYear: Int
        let maxYear: Int
        let yearSpan: Int
        let firstDecade: Int
        let decadeSpan: Int
        let denseAlbumLimit: Int
        let denseArtistLimit: Int
        var albumIndexDense: [Int]
        var albumIndexOverflow: [Int64: Int] = [:]
        var albums: [AlbumInfo] = []
        var artistCountsDense: [Int]
        var artistCountsOverflow: [Int64: Int] = [:]
        var yearCounts: [Int]
        var decadeAccum: [DecadeAccumulator]
        var undatedCount = 0
        var longestID: Int64 = -1
        var longestDuration = -Double.infinity
        var shortestID: Int64 = -1
        var shortestDuration = Double.infinity
    }

    static func computeCollectionShape(
        _ db: GRDB.Database,
        maxYear: Int
    ) throws -> LibraryCollectionShapeReport {
        let minYear = Self.earliestYear
        let yearSpan = max(0, maxYear - minYear + 1)
        let firstDecade = (minYear / 10) * 10
        let decadeSpan = max(0, ((maxYear / 10) * 10 - firstDecade) / 10 + 1)
        let maxAlbumHint = try Self.maxRowID(db, table: "albums")
        let maxArtistHint = try Self.maxRowID(db, table: "artists")
        let denseAlbumLimit = min(max(maxAlbumHint + 1, 64), 500_001)
        let denseArtistLimit = min(max(maxArtistHint + 1, 64), 500_001)

        var state = CollectionShapeState(
            minYear: minYear,
            maxYear: maxYear,
            yearSpan: yearSpan,
            firstDecade: firstDecade,
            decadeSpan: decadeSpan,
            denseAlbumLimit: denseAlbumLimit,
            denseArtistLimit: denseArtistLimit,
            albumIndexDense: Array(repeating: -1, count: denseAlbumLimit),
            artistCountsDense: Array(repeating: 0, count: denseArtistLimit),
            yearCounts: Array(repeating: 0, count: yearSpan),
            decadeAccum: Array(repeating: DecadeAccumulator(), count: decadeSpan)
        )
        state.albums.reserveCapacity(maxAlbumHint)
        try Self.loadCollectionAlbums(db, into: &state)
        try Self.forEachRow(
            db,
            sql: "SELECT id, year, duration, play_duration_total, artist_id, album_id FROM tracks WHERE disabled = 0"
        ) { stmt in
            Self.ingestCollectionTrackRow(stmt, into: &state)
        }
        return try Self.finalizeCollectionShape(db, state: state)
    }

    private static func loadCollectionAlbums(_ db: GRDB.Database, into state: inout CollectionShapeState) throws {
        try forEachRow(db, sql: "SELECT id, album_artist_id, year FROM albums") { stmt in
            let id = sqlite3_column_int64(stmt, 0)
            let idx = state.albums.count
            state.albums.append(AlbumInfo(id: id, albumArtistID: Self.columnOptionalInt64(stmt, 1), year: Self.columnOptionalInt(stmt, 2)))
            if id >= 0, id < Int64(state.denseAlbumLimit) {
                state.albumIndexDense[Int(id)] = idx
            } else {
                state.albumIndexOverflow[id] = idx
            }
        }
    }

    private static func ingestCollectionTrackRow(_ stmt: OpaquePointer, into state: inout CollectionShapeState) {
        let trackID = sqlite3_column_int64(stmt, 0)
        let duration = sqlite3_column_type(stmt, 2) != SQLITE_NULL ? sqlite3_column_double(stmt, 2) : 0.0
        let played = sqlite3_column_type(stmt, 3) != SQLITE_NULL ? sqlite3_column_double(stmt, 3) : 0.0
        if sqlite3_column_type(stmt, 1) != SQLITE_NULL {
            let year = Int(sqlite3_column_int64(stmt, 1))
            if year >= state.minYear, year <= state.maxYear {
                state.yearCounts[year - state.minYear] &+= 1
                let dIdx = ((year / 10) * 10 - state.firstDecade) / 10
                state.decadeAccum[dIdx].trackCount &+= 1
                state.decadeAccum[dIdx].ownedSeconds.add(duration)
                state.decadeAccum[dIdx].playedSeconds.add(played)
            } else {
                state.undatedCount &+= 1
            }
        } else {
            state.undatedCount &+= 1
        }
        if sqlite3_column_type(stmt, 4) != SQLITE_NULL {
            let artistID = sqlite3_column_int64(stmt, 4)
            if artistID >= 0, artistID < Int64(state.denseArtistLimit) {
                state.artistCountsDense[Int(artistID)] &+= 1
            } else {
                state.artistCountsOverflow[artistID, default: 0] &+= 1
            }
        }
        if sqlite3_column_type(stmt, 5) != SQLITE_NULL {
            let albumID = sqlite3_column_int64(stmt, 5)
            let aIdx = (albumID >= 0 && albumID < Int64(state.denseAlbumLimit))
                ? state.albumIndexDense[Int(albumID)]
                : (state.albumIndexOverflow[albumID] ?? -1)
            if aIdx >= 0 {
                state.albums[aIdx].trackCount &+= 1
                state.albums[aIdx].totalSeconds.add(duration)
            }
        }
        guard duration > 0 else { return }
        if duration > state.longestDuration {
            state.longestDuration = duration
            state.longestID = trackID
        }
        if duration < state.shortestDuration {
            state.shortestDuration = duration
            state.shortestID = trackID
        }
    }

    private static func finalizeCollectionShape(
        _ db: GRDB.Database,
        state: CollectionShapeState
    ) throws -> LibraryCollectionShapeReport {
        let years = (0 ..< state.yearSpan).compactMap { offset -> LibraryCollectionShapeReport.YearCount? in
            state.yearCounts[offset] > 0 ? .init(year: state.minYear + offset, count: state.yearCounts[offset]) : nil
        }
        let decades = (0 ..< state.decadeSpan).compactMap { offset -> LibraryCollectionShapeReport.DecadeShare? in
            let acc = state.decadeAccum[offset]
            return acc.trackCount > 0 ? .init(
                decade: state.firstDecade + offset * 10,
                trackCount: acc.trackCount,
                ownedSeconds: acc.ownedSeconds.value,
                playedSeconds: acc.playedSeconds.value
            ) : nil
        }
        let artistTotals = Self.countArtists(dense: state.artistCountsDense, overflow: state.artistCountsOverflow)
        let rollup = try Self.rollUpAlbumShape(db, state: state)
        let longestTrack = state.longestID >= 0 ? try Self.fetchExtremeTrack(db, id: state.longestID) : nil
        let shortestTrack = state.shortestID >= 0 ? try Self.fetchExtremeTrack(db, id: state.shortestID) : nil
        let longestAlbum = rollup.longestAlbumID >= 0
            ? try Self.fetchExtremeAlbum(
                db,
                id: rollup.longestAlbumID,
                totalSeconds: rollup.longestAlbumSeconds,
                trackCount: rollup.longestAlbumTracks
            )
            : nil
        return LibraryCollectionShapeReport(
            years: years,
            undatedTrackCount: state.undatedCount,
            decades: decades,
            artistCount: artistTotals.total,
            singleTrackArtistCount: artistTotals.single,
            deepArtistCount: rollup.deepArtistCount,
            deepestArtists: rollup.deepestArtists,
            longestTrack: longestTrack,
            shortestTrack: shortestTrack,
            longestAlbum: longestAlbum,
            albumLengthByDecade: rollup.decades
        )
    }

    private static func countArtists(dense: [Int], overflow: [Int64: Int]) -> (total: Int, single: Int) {
        var total = 0
        var single = 0
        for count in dense where count > 0 {
            total &+= 1
            if count == 1 {
                single &+= 1
            }
        }
        for count in overflow.values where count > 0 {
            total &+= 1
            if count == 1 {
                single &+= 1
            }
        }
        return (total, single)
    }

    private struct AlbumShapeRollup {
        let deepArtistCount: Int
        let deepestArtists: [LibraryCollectionShapeReport.DeepArtist]
        let longestAlbumID: Int64
        let longestAlbumSeconds: Double
        let longestAlbumTracks: Int
        let decades: [LibraryCollectionShapeReport.DecadeAlbumLength]
    }

    private static func rollUpAlbumShape(_ db: GRDB.Database, state: CollectionShapeState) throws -> AlbumShapeRollup {
        var countsDense = Array(repeating: 0, count: state.denseArtistLimit)
        var countsOverflow: [Int64: Int] = [:]
        var albumDecades = Array(repeating: AlbumDecadeAccumulator(), count: state.decadeSpan)
        var longestID: Int64 = -1
        var longestSeconds = -Double.infinity
        var longestTracks = 0
        for album in state.albums where album.trackCount > 0 {
            if let aaID = album.albumArtistID {
                if aaID >= 0, aaID < Int64(state.denseArtistLimit) {
                    countsDense[Int(aaID)] &+= 1
                } else {
                    countsOverflow[aaID, default: 0] &+= 1
                }
            }
            let albumSeconds = album.totalSeconds.value
            if albumSeconds > longestSeconds {
                longestSeconds = albumSeconds
                longestID = album.id
                longestTracks = album.trackCount
            }
            if album.trackCount >= Self.minimumAlbumTracksForLength, let year = album.year, year >= state.minYear, year <= state.maxYear {
                let dIdx = ((year / 10) * 10 - state.firstDecade) / 10
                albumDecades[dIdx].sumSeconds.add(albumSeconds)
                albumDecades[dIdx].albumCount &+= 1
            }
        }
        let deep = try Self.resolveDeepArtists(db, dense: countsDense, overflow: countsOverflow)
        let decades = (0 ..< state.decadeSpan).compactMap { offset -> LibraryCollectionShapeReport.DecadeAlbumLength? in
            let acc = albumDecades[offset]
            return acc.albumCount > 0 ? .init(
                decade: state.firstDecade + offset * 10,
                averageSeconds: acc.sumSeconds.value / Double(acc.albumCount),
                albumCount: acc.albumCount
            ) : nil
        }
        return AlbumShapeRollup(
            deepArtistCount: deep.count,
            deepestArtists: deep.top,
            longestAlbumID: longestID,
            longestAlbumSeconds: longestSeconds,
            longestAlbumTracks: longestTracks,
            decades: decades
        )
    }

    private static func resolveDeepArtists(
        _ db: GRDB.Database,
        dense: [Int],
        overflow: [Int64: Int]
    ) throws -> (count: Int, top: [LibraryCollectionShapeReport.DeepArtist]) {
        var deepCount = 0
        var candidates: [(id: Int64, count: Int)] = []
        for idx in 0 ..< dense.count where dense[idx] > 0 {
            if dense[idx] >= Self.deepArtistAlbumThreshold {
                deepCount &+= 1
            }
            candidates.append((id: Int64(idx), count: dense[idx]))
        }
        for (id, cnt) in overflow where cnt > 0 {
            if cnt >= Self.deepArtistAlbumThreshold {
                deepCount &+= 1
            }
            candidates.append((id: id, count: cnt))
        }
        guard !candidates.isEmpty else { return (0, []) }
        let threshold = candidates.count <= 5 ? 1 : candidates.map(\.count).sorted(by: >)[4]
        let finalists = candidates.filter { $0.count >= threshold }
        if finalists.count > 64 {
            return try (deepCount, Self.fetchDeepestArtistRows(db))
        }
        let artistNames = try Self.fetchArtistNames(db, ids: finalists.map(\.id))
        let resolved = finalists
            .compactMap { item -> LibraryCollectionShapeReport.DeepArtist? in
                artistNames[item.id].map { .init(id: item.id, name: $0, albumCount: item.count) }
            }
            .sorted { $0.albumCount != $1.albumCount ? $0.albumCount > $1.albumCount : Self.binaryPrecedes($0.name, $1.name) }
        let top = resolved.count < min(5, candidates.count)
            ? try Self.deepestArtistsFallback(db, candidates: candidates)
            : Array(resolved.prefix(5))
        return (deepCount, top)
    }
}
