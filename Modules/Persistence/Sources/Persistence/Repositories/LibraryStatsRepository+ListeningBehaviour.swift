import Foundation
import GRDB
import SQLite3

// MARK: - LibraryListeningReport

/// The counter analytics for the Listening Behaviour tab (#373, ADR-076 slice 2).
///
/// "Lifetime" figures combine local plays with matched imported listens;
/// `play_history`'s counting rule (a play means more than half consumed)
/// already gives skip rate its teeth. Structured data only; prose is the UI
/// layer's job.
public struct LibraryListeningReport: Equatable, Sendable {
    /// A track skipped more often than played: the delete-candidates list.
    public struct SkipCandidate: Equatable, Sendable, Identifiable {
        public let id: Int64
        public let trackTitle: String
        /// Navigation target for the row, when the track has one.
        public let albumID: Int64?
        public let albumTitle: String?
        public let playCount: Int
        public let skipCount: Int
        /// Average bail-out point in seconds, when skips recorded one.
        public let averageBailSeconds: Double?

        /// Skips as a share of all attempts, 0...1.
        public var skipRate: Double {
            let attempts = self.playCount + self.skipCount
            return attempts > 0 ? Double(self.skipCount) / Double(attempts) : 0
        }
    }

    /// High lifetime plays, silent for two years: the rediscovery list.
    public struct DormantFavourite: Equatable, Sendable, Identifiable {
        public let id: Int64
        public let trackTitle: String
        /// Navigation target for the row, when the track has one.
        public let albumID: Int64?
        public let albumTitle: String?
        /// Local plays plus matched imported listens.
        public let lifetimePlays: Int
        /// Unix timestamp of the most recent play from either source.
        public let lastPlayedAt: Int64
    }

    /// An album never played past its leading tracks.
    public struct AbandonedAlbum: Equatable, Sendable, Identifiable {
        public let id: Int64
        public let albumTitle: String
        public let albumArtistName: String?
        /// Highest track number ever played.
        public let playedThroughTrack: Int
        public let trackCount: Int
    }

    /// Enabled tracks in the library.
    public let trackCount: Int
    /// Tracks with at least one lifetime play.
    public let playedTrackCount: Int
    /// Gini coefficient over lifetime play counts across every enabled
    /// track: 0 means perfectly even rotation, 1 means one song took every
    /// play. `nil` until anything has been played.
    public let giniCoefficient: Double?

    public let skipCandidateCount: Int
    /// Worst skip rate first, capped at ``LibraryHygieneReport/maxExamples``.
    public let skipCandidates: [SkipCandidate]

    public let dormantFavouriteCount: Int
    /// Most lifetime plays first, capped at ``LibraryHygieneReport/maxExamples``.
    public let dormantFavourites: [DormantFavourite]

    public let abandonedAlbumCount: Int
    /// Longest abandoned albums first, capped at ``LibraryHygieneReport/maxExamples``.
    public let abandonedAlbums: [AbandonedAlbum]
}

// MARK: - Listening behaviour queries

/// The Listening Behaviour detectors (#373, ADR-076 slice 2), split from the other
/// report slices so each file stays focused.
public extension LibraryStatsRepository {
    /// Skips needed before a track can be a delete candidate at all.
    static let skipCandidateMinimumSkips = 3
    /// Lifetime plays needed before silence makes a track a dormant favourite.
    static let dormantMinimumLifetimePlays = 10
    /// Silence window for dormancy: 24 months, as seconds.
    static let dormantCutoffSeconds: Int64 = 63_072_000
    /// Albums need at least this many tracks before abandonment means much.
    static let abandonedAlbumMinimumTracks = 6
    /// "Never got past the singles": highest played track number allowed.
    static let abandonedLeadingTracks = 3

    /// Runs every listening-behaviour query in one read transaction using a
    /// single `sqlite3_step` scan of `imported_listens` and one scan of
    /// `tracks`.
    func fetchListeningBehaviour() async throws -> LibraryListeningReport {
        let cutoff = Int64(Date().timeIntervalSince1970) - Self.dormantCutoffSeconds
        return try await self.database.read { db in
            try Self.computeListeningBehaviour(db, cutoff: cutoff)
        }
    }

    /// Gini coefficient over a play-count distribution, `nil` when nothing
    /// has been played. Exposed internally for direct testing.
    internal static func gini(_ counts: [Int]) -> Double? {
        let sorted = counts.sorted()
        let population = sorted.count
        let total = sorted.reduce(0, +)
        guard population > 0, total > 0 else { return nil }
        var weighted = 0.0
        for (index, plays) in sorted.enumerated() {
            weighted += Double(index + 1) * Double(plays)
        }
        return (2 * weighted) / (Double(population) * Double(total)) - Double(population + 1) / Double(population)
    }
}

private extension LibraryStatsRepository {
    struct ImportAgg {
        var playCount = 0
        var lastPlayedAt = Int64.min
    }

    struct SkipCandidateRaw {
        let id: Int64
        let playCount: Int
        let skipCount: Int
        let rate: Double
    }

    struct DormantCandidateRaw {
        let id: Int64
        let lifetime: Int
        let lastAny: Int64
    }

    struct AlbumAbandonAgg {
        var trackCount = 0
        var maxDisc = Int.min
        var maxTrackNumber = Int.min
        var playedThrough: Int?
    }

    private struct BehaviourState {
        let denseAlbumLimit: Int
        var albumAggDense: [AlbumAbandonAgg]
        var albumAggOverflow: [Int64: AlbumAbandonAgg] = [:]
        let histSize = 1024
        var playHistogram: [Int]
        var highPlays: [Int] = []
        var totalTracks = 0
        var playedTracks = 0
        var totalLifetimePlays = 0
        var skipCandidates: [SkipCandidateRaw] = []
        var dormantCandidates: [DormantCandidateRaw] = []

        init(denseAlbumLimit: Int) {
            self.denseAlbumLimit = denseAlbumLimit
            self.albumAggDense = Array(repeating: AlbumAbandonAgg(), count: denseAlbumLimit)
            self.playHistogram = Array(repeating: 0, count: 1024)
        }
    }

    static func computeListeningBehaviour(
        _ db: GRDB.Database,
        cutoff: Int64
    ) throws -> LibraryListeningReport {
        let (importsDense, importsOverflow) = try Self.loadImportCounts(db)
        let maxAlbumHint = try Self.maxRowID(db, table: "albums")
        var state = BehaviourState(denseAlbumLimit: min(max(maxAlbumHint + 1, 64), 500_001))

        try Self.forEachRow(
            db,
            sql: """
            SELECT id, album_id, play_count, skip_count, last_played_at,
                   track_number, disc_number
            FROM tracks WHERE disabled = 0
            """
        ) { stmt in
            Self.ingestBehaviourTrackRow(
                stmt,
                importsDense: importsDense,
                importsOverflow: importsOverflow,
                cutoff: cutoff,
                state: &state
            )
        }

        let skipExamples = try Self.resolveSkipCandidates(db, candidates: state.skipCandidates)
        let dormantExamples = try Self.resolveDormantFavourites(db, candidates: state.dormantCandidates)
        let abandoned = try Self.resolveAbandonedAlbums(db, dense: state.albumAggDense, overflow: state.albumAggOverflow)

        return LibraryListeningReport(
            trackCount: state.totalTracks,
            playedTrackCount: state.playedTracks,
            giniCoefficient: Self.computeGini(from: &state),
            skipCandidateCount: state.skipCandidates.count,
            skipCandidates: skipExamples,
            dormantFavouriteCount: state.dormantCandidates.count,
            dormantFavourites: dormantExamples,
            abandonedAlbumCount: abandoned.total,
            abandonedAlbums: abandoned.examples
        )
    }

    private static func loadImportCounts(_ db: GRDB.Database) throws -> ([ImportAgg], [Int64: ImportAgg]) {
        let maxTrackHint = try Self.maxRowID(db, table: "tracks")
        let denseLimit = min(max(maxTrackHint + 1, 64), 500_001)
        var dense = Array(repeating: ImportAgg(), count: denseLimit)
        var overflow: [Int64: ImportAgg] = [:]
        try Self.forEachRow(db, sql: "SELECT track_id, played_at FROM imported_listens WHERE track_id IS NOT NULL") { stmt in
            let tid = sqlite3_column_int64(stmt, 0)
            let ts = sqlite3_column_int64(stmt, 1)
            if tid >= 0, tid < Int64(denseLimit) {
                dense[Int(tid)].playCount &+= 1
                dense[Int(tid)].lastPlayedAt = max(dense[Int(tid)].lastPlayedAt, ts)
            } else {
                var agg = overflow[tid] ?? ImportAgg()
                agg.playCount &+= 1
                agg.lastPlayedAt = max(agg.lastPlayedAt, ts)
                overflow[tid] = agg
            }
        }
        return (dense, overflow)
    }

    private static func ingestBehaviourTrackRow(
        _ stmt: OpaquePointer,
        importsDense: [ImportAgg],
        importsOverflow: [Int64: ImportAgg],
        cutoff: Int64,
        state: inout BehaviourState
    ) {
        let id = sqlite3_column_int64(stmt, 0)
        let playCountNull = sqlite3_column_type(stmt, 2) == SQLITE_NULL
        let skipCountNull = sqlite3_column_type(stmt, 3) == SQLITE_NULL
        let playCount = playCountNull ? 0 : Int(sqlite3_column_int64(stmt, 2))
        let skipCount = skipCountNull ? 0 : Int(sqlite3_column_int64(stmt, 3))
        let lastPlayed = sqlite3_column_type(stmt, 4) != SQLITE_NULL ? sqlite3_column_int64(stmt, 4) : 0
        let importAgg = (id >= 0 && id < Int64(importsDense.count)) ? importsDense[Int(id)] : (importsOverflow[id] ?? ImportAgg())

        let lifetime = playCount + importAgg.playCount
        state.totalTracks &+= 1
        if lifetime > 0 {
            state.playedTracks &+= 1
        }
        state.totalLifetimePlays &+= lifetime
        if lifetime >= 0, lifetime < state.histSize {
            state.playHistogram[lifetime] &+= 1
        } else {
            state.highPlays.append(lifetime)
        }
        if !skipCountNull, !playCountNull,
           skipCount >= Self.skipCandidateMinimumSkips, skipCount > playCount {
            state.skipCandidates.append(SkipCandidateRaw(
                id: id,
                playCount: playCount,
                skipCount: skipCount,
                rate: Double(skipCount) / Double(skipCount + playCount)
            ))
        }
        let lastAny = max(lastPlayed, importAgg.playCount == 0 ? 0 : importAgg.lastPlayedAt)
        if !playCountNull, lifetime >= Self.dormantMinimumLifetimePlays, lastAny > 0, lastAny < cutoff {
            state.dormantCandidates.append(DormantCandidateRaw(id: id, lifetime: lifetime, lastAny: lastAny))
        }
        guard sqlite3_column_type(stmt, 1) != SQLITE_NULL, sqlite3_column_type(stmt, 5) != SQLITE_NULL else { return }
        let albumID = sqlite3_column_int64(stmt, 1)
        let trackNum = Int(sqlite3_column_int64(stmt, 5))
        let disc = sqlite3_column_type(stmt, 6) != SQLITE_NULL ? Int(sqlite3_column_int64(stmt, 6)) : 1
        Self.recordAlbumAbandon(
            albumID: albumID,
            disc: disc,
            trackNum: trackNum,
            wasPlayed: playCount > 0 || importAgg.playCount != 0,
            state: &state
        )
    }

    private static func recordAlbumAbandon(albumID: Int64, disc: Int, trackNum: Int, wasPlayed: Bool, state: inout BehaviourState) {
        if albumID >= 0, albumID < Int64(state.denseAlbumLimit) {
            self.updateAlbumAbandon(&state.albumAggDense[Int(albumID)], disc: disc, trackNum: trackNum, wasPlayed: wasPlayed)
        } else {
            var agg = state.albumAggOverflow[albumID] ?? AlbumAbandonAgg()
            Self.updateAlbumAbandon(&agg, disc: disc, trackNum: trackNum, wasPlayed: wasPlayed)
            state.albumAggOverflow[albumID] = agg
        }
    }

    private static func updateAlbumAbandon(_ agg: inout AlbumAbandonAgg, disc: Int, trackNum: Int, wasPlayed: Bool) {
        agg.trackCount &+= 1
        agg.maxDisc = max(agg.maxDisc, disc)
        agg.maxTrackNumber = max(agg.maxTrackNumber, trackNum)
        if wasPlayed {
            agg.playedThrough = agg.playedThrough.map { max($0, trackNum) } ?? trackNum
        }
    }

    private static func computeGini(from state: inout BehaviourState) -> Double? {
        guard state.totalTracks > 0, state.totalLifetimePlays > 0 else { return nil }
        var weighted = 0.0
        var pos = 0
        for value in 0 ..< state.histSize where state.playHistogram[value] > 0 {
            let count = state.playHistogram[value]
            if value > 0 {
                weighted += (Double(count) * Double(pos) + Double(count * (count + 1)) * 0.5) * Double(value)
            }
            pos &+= count
        }
        if !state.highPlays.isEmpty {
            state.highPlays.sort()
            for value in state.highPlays {
                pos &+= 1
                weighted += Double(pos) * Double(value)
            }
        }
        let pop = Double(state.totalTracks)
        return (2 * weighted) / (pop * Double(state.totalLifetimePlays)) - (pop + 1) / pop
    }

    static func resolveSkipCandidates(
        _ db: GRDB.Database,
        candidates: [SkipCandidateRaw]
    ) throws -> [LibraryListeningReport.SkipCandidate] {
        guard !candidates.isEmpty else { return [] }
        let sorted = Array(
            candidates
                .sorted { $0.rate != $1.rate ? $0.rate > $1.rate : $0.skipCount > $1.skipCount }
                .prefix(LibraryHygieneReport.maxExamples)
        )
        let ids = sorted.map(\.id)
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        var byID: [Int64: LibraryListeningReport.SkipCandidate] = [:]
        byID.reserveCapacity(ids.count)
        try Self.forEachRow(
            db,
            sql: """
            SELECT tracks.id, tracks.title, tracks.album_id, albums.title,
                   tracks.play_count, tracks.skip_count, tracks.skip_after_seconds
            FROM tracks
            LEFT JOIN albums ON albums.id = tracks.album_id
            WHERE tracks.id IN (\(placeholders))
            """,
            bind: { stmt in
                for (i, id) in ids.enumerated() {
                    try Self.bindInt64(stmt, Int32(i + 1), id)
                }
            },
            onRow: { stmt in
                let id = sqlite3_column_int64(stmt, 0)
                byID[id] = LibraryListeningReport.SkipCandidate(
                    id: id,
                    trackTitle: Self.columnString(stmt, 1),
                    albumID: Self.columnOptionalInt64(stmt, 2),
                    albumTitle: Self.columnOptionalString(stmt, 3),
                    playCount: Int(sqlite3_column_int64(stmt, 4)),
                    skipCount: Int(sqlite3_column_int64(stmt, 5)),
                    averageBailSeconds: Self.columnOptionalDouble(stmt, 6)
                )
            }
        )
        return sorted.compactMap { byID[$0.id] }
    }

    static func resolveDormantFavourites(
        _ db: GRDB.Database,
        candidates: [DormantCandidateRaw]
    ) throws -> [LibraryListeningReport.DormantFavourite] {
        guard !candidates.isEmpty else { return [] }
        let sorted = Array(
            candidates
                .sorted { $0.lifetime != $1.lifetime ? $0.lifetime > $1.lifetime : $0.lastAny < $1.lastAny }
                .prefix(LibraryHygieneReport.maxExamples)
        )
        let ids = sorted.map(\.id)
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        struct TrackMeta {
            let title: String
            let albumID: Int64?
            let albumTitle: String?
        }
        var metaByID: [Int64: TrackMeta] = [:]
        metaByID.reserveCapacity(ids.count)
        try Self.forEachRow(
            db,
            sql: """
            SELECT tracks.id, tracks.title, tracks.album_id, albums.title
            FROM tracks
            LEFT JOIN albums ON albums.id = tracks.album_id
            WHERE tracks.id IN (\(placeholders))
            """,
            bind: { stmt in
                for (i, id) in ids.enumerated() {
                    try Self.bindInt64(stmt, Int32(i + 1), id)
                }
            },
            onRow: { stmt in
                metaByID[sqlite3_column_int64(stmt, 0)] = TrackMeta(
                    title: Self.columnString(stmt, 1),
                    albumID: Self.columnOptionalInt64(stmt, 2),
                    albumTitle: Self.columnOptionalString(stmt, 3)
                )
            }
        )
        return sorted.compactMap { cand in
            guard let meta = metaByID[cand.id] else { return nil }
            return LibraryListeningReport.DormantFavourite(
                id: cand.id,
                trackTitle: meta.title,
                albumID: meta.albumID,
                albumTitle: meta.albumTitle,
                lifetimePlays: cand.lifetime,
                lastPlayedAt: cand.lastAny
            )
        }
    }

    static func resolveAbandonedAlbums(
        _ db: GRDB.Database,
        dense: [AlbumAbandonAgg],
        overflow: [Int64: AlbumAbandonAgg]
    ) throws -> (total: Int, examples: [LibraryListeningReport.AbandonedAlbum]) {
        let qualifyingCount = Self.countQualifyingAbandoned(dense: dense, overflow: overflow)
        guard qualifyingCount > 0 else { return (0, []) }
        var matched: [LibraryListeningReport.AbandonedAlbum] = []
        matched.reserveCapacity(qualifyingCount)
        try Self.forEachRow(
            db,
            sql: """
            SELECT albums.id, albums.title, artists.name
            FROM albums
            LEFT JOIN artists ON artists.id = albums.album_artist_id
            """
        ) { stmt in
            let id = sqlite3_column_int64(stmt, 0)
            let agg: AlbumAbandonAgg? = if id >= 0, id < Int64(dense.count) {
                Self.qualifiesAsAbandoned(dense[Int(id)]) ? dense[Int(id)] : nil
            } else if let ov = overflow[id], Self.qualifiesAsAbandoned(ov) {
                ov
            } else {
                nil
            }
            if let agg, let pt = agg.playedThrough {
                matched.append(.init(
                    id: id,
                    albumTitle: Self.columnString(stmt, 1),
                    albumArtistName: Self.columnOptionalString(stmt, 2),
                    playedThroughTrack: pt,
                    trackCount: agg.trackCount
                ))
            }
        }
        matched.sort { $0.trackCount != $1.trackCount ? $0.trackCount > $1.trackCount : Self.binaryPrecedes($0.albumTitle, $1.albumTitle) }
        return (matched.count, Array(matched.prefix(LibraryHygieneReport.maxExamples)))
    }

    private static func qualifiesAsAbandoned(_ agg: AlbumAbandonAgg) -> Bool {
        guard agg.trackCount >= self.abandonedAlbumMinimumTracks,
              agg.maxDisc <= 1,
              agg.maxTrackNumber > self.abandonedLeadingTracks,
              let playedThrough = agg.playedThrough,
              playedThrough >= 1, playedThrough <= abandonedLeadingTracks else {
            return false
        }
        return true
    }

    private static func countQualifyingAbandoned(dense: [AlbumAbandonAgg], overflow: [Int64: AlbumAbandonAgg]) -> Int {
        var total = 0
        for agg in dense where Self.qualifiesAsAbandoned(agg) {
            total &+= 1
        }
        for agg in overflow.values where Self.qualifiesAsAbandoned(agg) {
            total &+= 1
        }
        return total
    }
}
