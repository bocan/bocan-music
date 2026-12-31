import Foundation
import GRDB
import SQLite3

// MARK: - LibraryListeningTimeReport

/// The time analytics for the Listening Behaviour tab (#373, ADR-076 slice 3):
/// when listening happens, how often new artists arrive, and which artists
/// belong to one month of the year. Every query unions local `play_history`
/// with `imported_listens` (matched or not), so an imported decade counts.
///
/// Timestamps are stored as UTC epoch seconds; the hour/weekday/month
/// buckets here are computed in the machine's current time zone (matching
/// SQLite's `localtime`, DST-correct per play). Plays scrobbled from another
/// time zone shift by the offset; the UI owns saying so.
public struct LibraryListeningTimeReport: Equatable, Sendable {
    /// Plays in one hour-of-day on one weekday. `weekday` uses SQLite's
    /// `%w` numbering: 0 is Sunday through 6 is Saturday.
    public struct HourWeekdayCount: Equatable, Sendable {
        public let weekday: Int
        public let hour: Int
        public let count: Int
    }

    /// New artists first heard in one calendar month.
    public struct MonthlyDiscovery: Equatable, Sendable {
        public let year: Int
        /// 1...12.
        public let month: Int
        public let newArtists: Int
    }

    /// An artist whose plays pile into a single month of the year.
    public struct SeasonalArtist: Equatable, Sendable, Identifiable {
        /// Name and month together: an exact 50/50 split can qualify twice.
        public var id: String {
            "\(self.name)#\(self.peakMonth)"
        }

        public let name: String
        /// 1...12: the month holding the skew.
        public let peakMonth: Int
        /// Plays landing in `peakMonth`.
        public let peakMonthPlays: Int
        /// All plays for the artist across both sources.
        public let totalPlays: Int

        /// The peak month's share of all plays, 0...1.
        public var share: Double {
            self.totalPlays > 0 ? Double(self.peakMonthPlays) / Double(self.totalPlays) : 0
        }
    }

    /// Plays with usable timestamps across both sources.
    public let totalPlays: Int
    /// Non-empty heatmap cells (at most 7 x 24).
    public let heatmap: [HourWeekdayCount]
    /// First-heard artist counts per month, ascending; empty months absent.
    public let discoveryByMonth: [MonthlyDiscovery]
    /// Strongest skew first, capped at ``LibraryHygieneReport/maxExamples``.
    public let seasonalArtists: [SeasonalArtist]
}

// MARK: - Time analytics queries

/// The time-analytics detectors (#373, ADR-076 slice 3), split from the counter
/// analytics so each file stays focused.
public extension LibraryStatsRepository {
    /// Plays an artist needs before a seasonal skew is worth reporting.
    static let seasonalMinimumPlays = 12
    /// Share of all plays one month must hold to count as a skew.
    static let seasonalMinimumShare = 0.5
    /// The skewed month must recur across at least this many distinct years,
    /// or a one-off album binge masquerades as a season.
    static let seasonalMinimumYears = 2

    /// Runs every time-analytics query in one read transaction with a single
    /// pass over `play_history` and a single pass over `imported_listens`,
    /// replacing SQLite `strftime` calls with a day-cached `localtime_r`
    /// bucketer.
    func fetchListeningTime() async throws -> LibraryListeningTimeReport {
        try await self.database.read { db in
            try Self.computeListeningTime(db)
        }
    }
}

private extension LibraryStatsRepository {
    /// Per-artist accumulator across both play sources.
    struct ArtistStats {
        var firstPlayedAt = Int64.max
        var totalPlays = 0
        /// 12 months indexed by month - 1
        var monthCounts: [Int] = Array(repeating: 0, count: 12)
        /// Bitmask for years 1970...2033 per month (zero-allocation distinct year counting)
        var monthYearMasks: [UInt64] = Array(repeating: 0, count: 12)
        var extraYears: [Int: Set<Int>]?
        // SQLite MAX(display) per month (BINARY UTF-8 collation)
        var displays: [String] = Array(repeating: "", count: 12)
        var hasDisplay: UInt16 = 0

        @inline(__always)
        private mutating func recordYearMonth(playedAt: Int64, year: Int, month: Int) -> Int {
            if playedAt < self.firstPlayedAt {
                self.firstPlayedAt = playedAt
            }
            self.totalPlays &+= 1
            let mIdx = month - 1
            self.monthCounts[mIdx] &+= 1
            if year >= 1970, year < 2034 {
                self.monthYearMasks[mIdx] |= UInt64(1) << (year - 1970)
            } else {
                if self.extraYears == nil {
                    self.extraYears = [:]
                }
                self.extraYears?[mIdx, default: []].insert(year)
            }
            return mIdx
        }

        @inline(__always)
        mutating func record(playedAt: Int64, year: Int, month: Int, display: String) {
            let mIdx = self.recordYearMonth(playedAt: playedAt, year: year, month: month)
            let dBit: UInt16 = 1 << mIdx
            if self.hasDisplay & dBit == 0 {
                self.hasDisplay |= dBit
                self.displays[mIdx] = display
            } else if LibraryStatsRepository.binaryPrecedes(self.displays[mIdx], display) {
                self.displays[mIdx] = display
            }
        }

        @inline(__always)
        mutating func recordImportedBytes(playedAt: Int64, year: Int, month: Int, rawDisplay: UnsafeBufferPointer<UInt8>) {
            let mIdx = self.recordYearMonth(playedAt: playedAt, year: year, month: month)
            let dBit: UInt16 = 1 << mIdx
            if self.hasDisplay & dBit == 0 {
                self.hasDisplay |= dBit
                self.displays[mIdx] = rawDisplay.isEmpty ? "" : (String(bytes: rawDisplay, encoding: .utf8) ?? "")
            } else {
                let isGreater = self.displays[mIdx].utf8.withContiguousStorageIfAvailable { existing in
                    LibraryStatsRepository.binaryBytesPrecedes(existing, rawDisplay)
                }
                if isGreater == true {
                    self.displays[mIdx] = String(bytes: rawDisplay, encoding: .utf8) ?? ""
                } else if isGreater == nil {
                    let str = rawDisplay.isEmpty ? "" : (String(bytes: rawDisplay, encoding: .utf8) ?? "")
                    if LibraryStatsRepository.binaryPrecedes(self.displays[mIdx], str) {
                        self.displays[mIdx] = str
                    }
                }
            }
        }

        @inline(__always)
        func monthCount(_ mIdx: Int) -> Int {
            self.monthCounts[mIdx]
        }

        @inline(__always)
        func distinctYearCount(_ mIdx: Int) -> Int {
            self.monthYearMasks[mIdx].nonzeroBitCount + (self.extraYears?[mIdx]?.count ?? 0)
        }
    }

    private struct ArtistLookup {
        let denseLimit: Int
        var statsIdxDense: [Int]
        var statsIdxOverflow: [Int64: Int] = [:]
        var displayDense: [String]
        var displayOverflow: [Int64: String] = [:]
        var interner: ASCIILowerInterner
        var stats: [ArtistStats] = []
    }

    private static func loadArtistLookup(_ db: GRDB.Database) throws -> ArtistLookup {
        let maxArtistHint = try Self.maxRowID(db, table: "artists")
        let denseLimit = min(max(maxArtistHint + 1, 64), 500_001)
        var lookup = ArtistLookup(
            denseLimit: denseLimit,
            statsIdxDense: Array(repeating: -1, count: denseLimit),
            displayDense: Array(repeating: "", count: denseLimit),
            interner: ASCIILowerInterner(initialBuckets: max(64, maxArtistHint * 2))
        )
        lookup.stats.reserveCapacity(maxArtistHint + 64)
        try Self.forEachRow(db, sql: "SELECT id, name FROM artists") { stmt in
            let id = sqlite3_column_int64(stmt, 0)
            let raw = UnsafeBufferPointer(start: sqlite3_column_text(stmt, 1), count: Int(sqlite3_column_bytes(stmt, 1)))
            let statsIdx = lookup.interner.intern(Self.sqliteTrimmedSlice(raw))
            if statsIdx >= lookup.stats.count {
                lookup.stats.append(ArtistStats())
            }
            let display = raw.isEmpty ? "" : (String(bytes: raw, encoding: .utf8) ?? "")
            if id >= 0, id < Int64(denseLimit) {
                lookup.statsIdxDense[Int(id)] = statsIdx
                lookup.displayDense[Int(id)] = display
            } else {
                lookup.statsIdxOverflow[id] = statsIdx
                lookup.displayOverflow[id] = display
            }
        }
        return lookup
    }

    private static func loadTrackArtists(_ db: GRDB.Database) throws -> (dense: [Int64], overflow: [Int64: Int64]) {
        let maxTrackHint = try Self.maxRowID(db, table: "tracks")
        let denseLimit = min(max(maxTrackHint + 1, 64), 500_001)
        var dense = Array(repeating: Int64(-1), count: denseLimit)
        var overflow: [Int64: Int64] = [:]
        try Self.forEachRow(db, sql: "SELECT id, artist_id FROM tracks") { stmt in
            guard sqlite3_column_type(stmt, 1) != SQLITE_NULL else { return }
            let tid = sqlite3_column_int64(stmt, 0)
            let aid = sqlite3_column_int64(stmt, 1)
            if tid >= 0, tid < Int64(denseLimit), aid >= 0 {
                dense[Int(tid)] = aid
            } else {
                overflow[tid] = aid
            }
        }
        return (dense, overflow)
    }

    static func computeListeningTime(_ db: GRDB.Database) throws -> LibraryListeningTimeReport {
        var lookup = try Self.loadArtistLookup(db)
        let trackArtists = try Self.loadTrackArtists(db)
        var bucketer = LocalTimeBucketer()
        var heatmapGrid = Array(repeating: 0, count: 7 * 24)
        var totalPlays = 0

        try Self.forEachRow(db, sql: "SELECT track_id, played_at FROM play_history") { stmt in
            let trackID = sqlite3_column_int64(stmt, 0)
            let playedAt = sqlite3_column_int64(stmt, 1)
            guard let comps = bucketer.decompose(playedAt) else { return }
            heatmapGrid[comps.weekday * 24 + comps.hour] &+= 1
            totalPlays &+= 1
            let artistID = (trackID >= 0 && trackID < Int64(trackArtists.dense.count))
                ? trackArtists.dense[Int(trackID)]
                : (trackArtists.overflow[trackID] ?? -1)
            guard artistID >= 0 else { return }
            let sIdx = artistID < Int64(lookup.denseLimit)
                ? lookup.statsIdxDense[Int(artistID)]
                : (lookup.statsIdxOverflow[artistID] ?? -1)
            guard sIdx >= 0 else { return }
            let display = artistID < Int64(lookup.denseLimit)
                ? lookup.displayDense[Int(artistID)]
                : (lookup.displayOverflow[artistID] ?? "")
            lookup.stats[sIdx].record(playedAt: playedAt, year: comps.year, month: comps.month, display: display)
        }

        try Self.forEachRow(db, sql: "SELECT played_at, artist FROM imported_listens") { stmt in
            let playedAt = sqlite3_column_int64(stmt, 0)
            guard let comps = bucketer.decompose(playedAt) else { return }
            heatmapGrid[comps.weekday * 24 + comps.hour] &+= 1
            totalPlays &+= 1
            let raw = UnsafeBufferPointer(start: sqlite3_column_text(stmt, 1), count: Int(sqlite3_column_bytes(stmt, 1)))
            let sIdx = lookup.interner.intern(Self.sqliteTrimmedSlice(raw))
            if sIdx >= lookup.stats.count {
                lookup.stats.append(ArtistStats())
            }
            lookup.stats[sIdx].recordImportedBytes(playedAt: playedAt, year: comps.year, month: comps.month, rawDisplay: raw)
        }

        return Self.finalizeListeningTime(
            totalPlays: totalPlays,
            heatmapGrid: heatmapGrid,
            stats: lookup.stats,
            bucketer: &bucketer
        )
    }

    private static func finalizeListeningTime(
        totalPlays: Int,
        heatmapGrid: [Int],
        stats: [ArtistStats],
        bucketer: inout LocalTimeBucketer
    ) -> LibraryListeningTimeReport {
        var heatmap: [LibraryListeningTimeReport.HourWeekdayCount] = []
        heatmap.reserveCapacity(168)
        for weekday in 0 ..< 7 {
            for hour in 0 ..< 24 where heatmapGrid[weekday * 24 + hour] > 0 {
                heatmap.append(.init(weekday: weekday, hour: hour, count: heatmapGrid[weekday * 24 + hour]))
            }
        }
        var discoveryCounts: [Int: Int] = [:]
        var seasonal: [LibraryListeningTimeReport.SeasonalArtist] = []
        for st in stats where st.totalPlays > 0 {
            guard let first = bucketer.decompose(st.firstPlayedAt) else { continue }
            discoveryCounts[first.year * 12 + (first.month - 1), default: 0] &+= 1
            Self.appendSeasonal(st, into: &seasonal)
        }
        let discoveryByMonth = discoveryCounts.sorted { $0.key < $1.key }.map { key, cnt in
            let year = key >= 0 ? key / 12 : (key - 11) / 12
            return LibraryListeningTimeReport.MonthlyDiscovery(year: year, month: key - year * 12 + 1, newArtists: cnt)
        }
        seasonal.sort { $0.share != $1.share ? $0.share > $1.share : $0.totalPlays > $1.totalPlays }
        return LibraryListeningTimeReport(
            totalPlays: totalPlays,
            heatmap: heatmap,
            discoveryByMonth: discoveryByMonth,
            seasonalArtists: Array(seasonal.prefix(LibraryHygieneReport.maxExamples))
        )
    }

    private static func appendSeasonal(_ st: ArtistStats, into seasonal: inout [LibraryListeningTimeReport.SeasonalArtist]) {
        guard st.totalPlays >= self.seasonalMinimumPlays else { return }
        let totalDouble = Double(st.totalPlays)
        for mIdx in 0 ..< 12 {
            let cnt = st.monthCount(mIdx)
            if cnt > 0, Double(cnt) / totalDouble >= Self.seasonalMinimumShare,
               st.distinctYearCount(mIdx) >= Self.seasonalMinimumYears {
                seasonal.append(.init(name: st.displays[mIdx], peakMonth: mIdx + 1, peakMonthPlays: cnt, totalPlays: st.totalPlays))
            }
        }
    }
}
