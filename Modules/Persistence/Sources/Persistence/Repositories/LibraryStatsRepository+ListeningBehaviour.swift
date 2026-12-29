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
        var count: Int = 0
        var lastPlayedAt: Int64 = Int64.min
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
        var trackCount: Int = 0
        var maxDisc: Int = Int.min
        var maxTrackNumber: Int = Int.min
        var playedThrough: Int?
    }

    // swiftlint:disable function_body_length
    static func computeListeningBehaviour(
        _ db: GRDB.Database,
        cutoff: Int64
    ) throws -> LibraryListeningReport {
        let maxTrackHint = try Self.maxRowID(db, table: "tracks")
        let denseTrackLimit = min(max(maxTrackHint + 1, 64), 500_001)
        var importsDense = Array(repeating: ImportAgg(), count: denseTrackLimit)
        var importsOverflow: [Int64: ImportAgg] = [:]

        // 1. Single scan of matched imported_listens.
        try Self.forEachRow(
            db,
            sql: "SELECT track_id, played_at FROM imported_listens WHERE track_id IS NOT NULL"
        ) { stmt in
            let tid = sqlite3_column_int64(stmt, 0)
            let ts = sqlite3_column_int64(stmt, 1)
            if tid >= 0, tid < Int64(denseTrackLimit) {
                let idx = Int(tid)
                importsDense[idx].count &+= 1
                if ts > importsDense[idx].lastPlayedAt {
                    importsDense[idx].lastPlayedAt = ts
                }
            } else {
                var agg = importsOverflow[tid] ?? ImportAgg()
                agg.count &+= 1
                if ts > agg.lastPlayedAt { agg.lastPlayedAt = ts }
                importsOverflow[tid] = agg
            }
        }

        // 2. Single scan of enabled tracks.
        let maxAlbumHint = try Self.maxRowID(db, table: "albums")
        let denseAlbumLimit = min(max(maxAlbumHint + 1, 64), 500_001)
        var albumAggDense = Array(repeating: AlbumAbandonAgg(), count: denseAlbumLimit)
        var albumAggOverflow: [Int64: AlbumAbandonAgg] = [:]

        // Histogram fast path for O(N) Gini without sorting 20k ints.
        let histSize = 1024
        var playHistogram = Array(repeating: 0, count: histSize)
        var highPlays: [Int] = []
        var totalTracks = 0
        var playedTracks = 0
        var totalLifetimePlays = 0

        let minSkips = Self.skipCandidateMinimumSkips
        var skipCandidates: [SkipCandidateRaw] = []

        let minDormant = Self.dormantMinimumLifetimePlays
        var dormantCandidates: [DormantCandidateRaw] = []

        try Self.forEachRow(
            db,
            sql: """
            SELECT id, album_id, play_count, skip_count, last_played_at,
                   track_number, disc_number
            FROM tracks WHERE disabled = 0
            """
        ) { stmt in
            let id = sqlite3_column_int64(stmt, 0)
            let playCount = sqlite3_column_type(stmt, 2) != SQLITE_NULL ? Int(sqlite3_column_int64(stmt, 2)) : 0
            let skipCount = sqlite3_column_type(stmt, 3) != SQLITE_NULL ? Int(sqlite3_column_int64(stmt, 3)) : 0
            let lastPlayed = sqlite3_column_type(stmt, 4) != SQLITE_NULL ? sqlite3_column_int64(stmt, 4) : 0

            let importAgg: ImportAgg
            if id >= 0, id < Int64(denseTrackLimit) {
                importAgg = importsDense[Int(id)]
            } else {
                importAgg = importsOverflow[id] ?? ImportAgg()
            }

            let lifetime = playCount + importAgg.count
            totalTracks &+= 1
            if lifetime > 0 { playedTracks &+= 1 }
            totalLifetimePlays &+= lifetime
            if lifetime >= 0, lifetime < histSize {
                playHistogram[lifetime] &+= 1
            } else {
                highPlays.append(lifetime)
            }

            if skipCount >= minSkips, skipCount > playCount {
                let rate = Double(skipCount) / Double(skipCount + playCount)
                skipCandidates.append(SkipCandidateRaw(
                    id: id,
                    playCount: playCount,
                    skipCount: skipCount,
                    rate: rate
                ))
            }

            let importLast = importAgg.count > 0 ? importAgg.lastPlayedAt : 0
            let lastAny = max(lastPlayed, importLast)
            if lifetime >= minDormant, lastAny > 0, lastAny < cutoff {
                dormantCandidates.append(DormantCandidateRaw(
                    id: id,
                    lifetime: lifetime,
                    lastAny: lastAny
                ))
            }

            if sqlite3_column_type(stmt, 1) != SQLITE_NULL,
               sqlite3_column_type(stmt, 5) != SQLITE_NULL
            {
                let albumID = sqlite3_column_int64(stmt, 1)
                let trackNum = Int(sqlite3_column_int64(stmt, 5))
                let disc = sqlite3_column_type(stmt, 6) != SQLITE_NULL ? Int(sqlite3_column_int64(stmt, 6)) : 1
                let wasPlayed = playCount > 0 || importAgg.count > 0

                if albumID >= 0, albumID < Int64(denseAlbumLimit) {
                    let idx = Int(albumID)
                    albumAggDense[idx].trackCount &+= 1
                    if disc > albumAggDense[idx].maxDisc { albumAggDense[idx].maxDisc = disc }
                    if trackNum > albumAggDense[idx].maxTrackNumber { albumAggDense[idx].maxTrackNumber = trackNum }
                    if wasPlayed {
                        if let cur = albumAggDense[idx].playedThrough {
                            if trackNum > cur { albumAggDense[idx].playedThrough = trackNum }
                        } else {
                            albumAggDense[idx].playedThrough = trackNum
                        }
                    }
                } else {
                    var agg = albumAggOverflow[albumID] ?? AlbumAbandonAgg()
                    agg.trackCount &+= 1
                    if disc > agg.maxDisc { agg.maxDisc = disc }
                    if trackNum > agg.maxTrackNumber { agg.maxTrackNumber = trackNum }
                    if wasPlayed {
                        if let cur = agg.playedThrough {
                            if trackNum > cur { agg.playedThrough = trackNum }
                        } else {
                            agg.playedThrough = trackNum
                        }
                    }
                    albumAggOverflow[albumID] = agg
                }
            }
        }

        // 3. O(N + K) exact Gini computation.
        let giniValue: Double?
        if totalTracks > 0, totalLifetimePlays > 0 {
            var weighted = 0.0
            var pos = 0
            for value in 0 ..< histSize {
                let c = playHistogram[value]
                if c > 0 {
                    if value > 0 {
                        // Sum of (pos + 1 + j) * value for j in 0..<c
                        let rankSum = Double(c) * Double(pos) + Double(c * (c + 1)) * 0.5
                        weighted += rankSum * Double(value)
                    }
                    pos &+= c
                }
            }
            if !highPlays.isEmpty {
                highPlays.sort()
                for value in highPlays {
                    pos &+= 1
                    weighted += Double(pos) * Double(value)
                }
            }
            let pop = Double(totalTracks)
            giniValue = (2 * weighted) / (pop * Double(totalLifetimePlays)) - (pop + 1) / pop
        } else {
            giniValue = nil
        }

        // 4. Resolve top-50 skip candidates.
        let skipCount = skipCandidates.count
        let skipExamples = try Self.resolveSkipCandidates(db, candidates: skipCandidates)

        // 5. Resolve top-50 dormant favourites.
        let dormantCount = dormantCandidates.count
        let dormantExamples = try Self.resolveDormantFavourites(db, candidates: dormantCandidates)

        // 6. Resolve abandoned albums (only albums existing in `albums` table).
        let abandoned = try Self.resolveAbandonedAlbums(db, dense: albumAggDense, overflow: albumAggOverflow)

        return LibraryListeningReport(
            trackCount: totalTracks,
            playedTrackCount: playedTracks,
            giniCoefficient: giniValue,
            skipCandidateCount: skipCount,
            skipCandidates: skipExamples,
            dormantFavouriteCount: dormantCount,
            dormantFavourites: dormantExamples,
            abandonedAlbumCount: abandoned.total,
            abandonedAlbums: abandoned.examples
        )
    }

    // swiftlint:enable function_body_length

    static func resolveSkipCandidates(
        _ db: GRDB.Database,
        candidates: [SkipCandidateRaw]
    ) throws -> [LibraryListeningReport.SkipCandidate] {
        guard !candidates.isEmpty else { return [] }
        let limit = LibraryHygieneReport.maxExamples
        var sorted = candidates
        sorted.sort {
            if $0.rate != $1.rate { return $0.rate > $1.rate }
            return $0.skipCount > $1.skipCount
        }
        if sorted.count > limit {
            sorted.removeSubrange(limit...)
        }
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
                    sqlite3_bind_int64(stmt, Int32(i + 1), id)
                }
            }
        ) { stmt in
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
        return sorted.compactMap { byID[$0.id] }
    }

    static func resolveDormantFavourites(
        _ db: GRDB.Database,
        candidates: [DormantCandidateRaw]
    ) throws -> [LibraryListeningReport.DormantFavourite] {
        guard !candidates.isEmpty else { return [] }
        let limit = LibraryHygieneReport.maxExamples
        var sorted = candidates
        sorted.sort {
            if $0.lifetime != $1.lifetime { return $0.lifetime > $1.lifetime }
            return $0.lastAny < $1.lastAny
        }
        if sorted.count > limit {
            sorted.removeSubrange(limit...)
        }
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
                    sqlite3_bind_int64(stmt, Int32(i + 1), id)
                }
            }
        ) { stmt in
            metaByID[sqlite3_column_int64(stmt, 0)] = TrackMeta(
                title: Self.columnString(stmt, 1),
                albumID: Self.columnOptionalInt64(stmt, 2),
                albumTitle: Self.columnOptionalString(stmt, 3)
            )
        }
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
        let minTracks = Self.abandonedAlbumMinimumTracks
        let leading = Self.abandonedLeadingTracks

        @inline(__always)
        func qualifies(_ agg: AlbumAbandonAgg) -> Bool {
            guard agg.trackCount >= minTracks,
                  agg.maxDisc <= 1,
                  agg.maxTrackNumber > leading,
                  let pt = agg.playedThrough,
                  pt >= 1, pt <= leading
            else { return false }
            return true
        }

        var qualifyingCount = 0
        for idx in 0 ..< dense.count where qualifies(dense[idx]) {
            qualifyingCount &+= 1
        }
        for (_, agg) in overflow where qualifies(agg) {
            qualifyingCount &+= 1
        }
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
            let agg: AlbumAbandonAgg?
            if id >= 0, id < Int64(dense.count) {
                agg = qualifies(dense[Int(id)]) ? dense[Int(id)] : nil
            } else if let ov = overflow[id], qualifies(ov) {
                agg = ov
            } else {
                agg = nil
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
        matched.sort {
            if $0.trackCount != $1.trackCount { return $0.trackCount > $1.trackCount }
            return Self.binaryPrecedes($0.albumTitle, $1.albumTitle)
        }
        return (matched.count, Array(matched.prefix(LibraryHygieneReport.maxExamples)))
    }
}
