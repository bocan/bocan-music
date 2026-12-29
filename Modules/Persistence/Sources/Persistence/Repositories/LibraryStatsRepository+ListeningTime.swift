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
        var firstPlayedAt: Int64 = Int64.max
        var totalPlays: Int = 0
        // 12 months indexed by month - 1
        var monthCounts: (Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, Int) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        // Bitmask for years 1970...2033 per month (zero-allocation distinct year counting)
        var monthYearMasks: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        var extraYears: [Int: Set<Int>]?
        // SQLite MAX(display) per month (BINARY UTF-8 collation)
        var displays: [String] = Array(repeating: "", count: 12)
        var hasDisplay: UInt16 = 0

        @inline(__always)
        mutating func record(playedAt: Int64, year: Int, month: Int, display: String) {
            if playedAt < self.firstPlayedAt {
                self.firstPlayedAt = playedAt
            }
            self.totalPlays &+= 1
            let mIdx = month - 1
            withUnsafeMutableBytes(of: &self.monthCounts) { raw in
                let ptr = raw.bindMemory(to: Int.self)
                ptr[mIdx] &+= 1
            }
            if year >= 1970, year < 2034 {
                let bit: UInt64 = 1 << (year - 1970)
                withUnsafeMutableBytes(of: &self.monthYearMasks) { raw in
                    let ptr = raw.bindMemory(to: UInt64.self)
                    ptr[mIdx] |= bit
                }
            } else {
                if self.extraYears == nil { self.extraYears = [:] }
                self.extraYears?[mIdx, default: []].insert(year)
            }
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
            if playedAt < self.firstPlayedAt {
                self.firstPlayedAt = playedAt
            }
            self.totalPlays &+= 1
            let mIdx = month - 1
            withUnsafeMutableBytes(of: &self.monthCounts) { raw in
                let ptr = raw.bindMemory(to: Int.self)
                ptr[mIdx] &+= 1
            }
            if year >= 1970, year < 2034 {
                let bit: UInt64 = 1 << (year - 1970)
                withUnsafeMutableBytes(of: &self.monthYearMasks) { raw in
                    let ptr = raw.bindMemory(to: UInt64.self)
                    ptr[mIdx] |= bit
                }
            } else {
                if self.extraYears == nil { self.extraYears = [:] }
                self.extraYears?[mIdx, default: []].insert(year)
            }
            let dBit: UInt16 = 1 << mIdx
            if self.hasDisplay & dBit == 0 {
                self.hasDisplay |= dBit
                self.displays[mIdx] = rawDisplay.isEmpty ? "" : String(decoding: rawDisplay, as: UTF8.self)
            } else {
                let isGreater = self.displays[mIdx].utf8.withContiguousStorageIfAvailable { existing in
                    LibraryStatsRepository.binaryBytesPrecedes(existing, rawDisplay)
                }
                if isGreater == true {
                    self.displays[mIdx] = String(decoding: rawDisplay, as: UTF8.self)
                } else if isGreater == nil {
                    let s = rawDisplay.isEmpty ? "" : String(decoding: rawDisplay, as: UTF8.self)
                    if LibraryStatsRepository.binaryPrecedes(self.displays[mIdx], s) {
                        self.displays[mIdx] = s
                    }
                }
            }
        }

        @inline(__always)
        func monthCount(_ mIdx: Int) -> Int {
            withUnsafeBytes(of: self.monthCounts) { raw in
                raw.bindMemory(to: Int.self)[mIdx]
            }
        }

        @inline(__always)
        func distinctYearCount(_ mIdx: Int) -> Int {
            let maskCount = withUnsafeBytes(of: self.monthYearMasks) { raw in
                raw.bindMemory(to: UInt64.self)[mIdx].nonzeroBitCount
            }
            return maskCount + (self.extraYears?[mIdx]?.count ?? 0)
        }
    }

    // swiftlint:disable function_body_length
    static func computeListeningTime(_ db: GRDB.Database) throws -> LibraryListeningTimeReport {
        // 1. Preload artists with normalized keys (matching SQLite lower(trim(name))).
        let maxArtistHint = try Self.maxRowID(db, table: "artists")
        let denseArtistLimit = min(max(maxArtistHint + 1, 64), 500_001)
        var artistStatsIdxByDenseID = Array(repeating: -1, count: denseArtistLimit)
        var artistStatsIdxOverflow: [Int64: Int] = [:]
        var artistDisplayDense = Array(repeating: "", count: denseArtistLimit)
        var artistDisplayOverflow: [Int64: String] = [:]

        var interner = ASCIILowerInterner(initialBuckets: max(64, maxArtistHint * 2))
        var stats: [ArtistStats] = []
        stats.reserveCapacity(maxArtistHint + 64)

        try Self.forEachRow(db, sql: "SELECT id, name FROM artists") { stmt in
            let id = sqlite3_column_int64(stmt, 0)
            let ptr = sqlite3_column_text(stmt, 1)
            let len = Int(sqlite3_column_bytes(stmt, 1))
            let raw = UnsafeBufferPointer(start: ptr, count: len)
            let trimmed = Self.sqliteTrimmedSlice(raw)
            let statsIdx = interner.intern(trimmed)
            if statsIdx >= stats.count {
                stats.append(ArtistStats())
            }
            let display = raw.isEmpty ? "" : String(decoding: raw, as: UTF8.self)
            if id >= 0, id < Int64(denseArtistLimit) {
                artistStatsIdxByDenseID[Int(id)] = statsIdx
                artistDisplayDense[Int(id)] = display
            } else {
                artistStatsIdxOverflow[id] = statsIdx
                artistDisplayOverflow[id] = display
            }
        }

        // 2. Preload track_id -> artist_id (ALL tracks, not just enabled!).
        let maxTrackHint = try Self.maxRowID(db, table: "tracks")
        let denseTrackLimit = min(max(maxTrackHint + 1, 64), 500_001)
        var trackArtistDense = Array(repeating: Int64(-1), count: denseTrackLimit)
        var trackArtistOverflow: [Int64: Int64] = [:]
        try Self.forEachRow(db, sql: "SELECT id, artist_id FROM tracks") { stmt in
            if sqlite3_column_type(stmt, 1) != SQLITE_NULL {
                let tid = sqlite3_column_int64(stmt, 0)
                let aid = sqlite3_column_int64(stmt, 1)
                if tid >= 0, tid < Int64(denseTrackLimit), aid >= 0 {
                    trackArtistDense[Int(tid)] = aid
                } else {
                    trackArtistOverflow[tid] = aid
                }
            }
        }

        var bucketer = LocalTimeBucketer()
        var heatmapGrid = Array(repeating: 0, count: 7 * 24)
        var totalPlays = 0

        // 3. Single scan of play_history.
        try Self.forEachRow(db, sql: "SELECT track_id, played_at FROM play_history") { stmt in
            let trackID = sqlite3_column_int64(stmt, 0)
            let playedAt = sqlite3_column_int64(stmt, 1)
            let comps = bucketer.decompose(playedAt)
            heatmapGrid[comps.weekday * 24 + comps.hour] &+= 1
            totalPlays &+= 1

            let artistID: Int64
            if trackID >= 0, trackID < Int64(denseTrackLimit) {
                artistID = trackArtistDense[Int(trackID)]
            } else {
                artistID = trackArtistOverflow[trackID] ?? -1
            }
            if artistID >= 0 {
                let sIdx: Int
                let display: String
                if artistID < Int64(denseArtistLimit) {
                    sIdx = artistStatsIdxByDenseID[Int(artistID)]
                    display = artistDisplayDense[Int(artistID)]
                } else {
                    sIdx = artistStatsIdxOverflow[artistID] ?? -1
                    display = artistDisplayOverflow[artistID] ?? ""
                }
                if sIdx >= 0 {
                    stats[sIdx].record(playedAt: playedAt, year: comps.year, month: comps.month, display: display)
                }
            }
        }

        // 4. Single scan of imported_listens.
        try Self.forEachRow(db, sql: "SELECT played_at, artist FROM imported_listens") { stmt in
            let playedAt = sqlite3_column_int64(stmt, 0)
            let comps = bucketer.decompose(playedAt)
            heatmapGrid[comps.weekday * 24 + comps.hour] &+= 1
            totalPlays &+= 1

            let ptr = sqlite3_column_text(stmt, 1)
            let len = Int(sqlite3_column_bytes(stmt, 1))
            let raw = UnsafeBufferPointer(start: ptr, count: len)
            let trimmed = Self.sqliteTrimmedSlice(raw)
            let sIdx = interner.intern(trimmed)
            if sIdx >= stats.count {
                stats.append(ArtistStats())
            }
            stats[sIdx].recordImportedBytes(playedAt: playedAt, year: comps.year, month: comps.month, rawDisplay: raw)
        }

        // 5. Finalize heatmap (already in weekday ASC, hour ASC order).
        var heatmap: [LibraryListeningTimeReport.HourWeekdayCount] = []
        heatmap.reserveCapacity(168)
        for wd in 0 ..< 7 {
            let base = wd * 24
            for hr in 0 ..< 24 {
                let c = heatmapGrid[base + hr]
                if c > 0 {
                    heatmap.append(.init(weekday: wd, hour: hr, count: c))
                }
            }
        }

        // 6. Finalize discovery by month and seasonal artists.
        var discoveryCounts: [Int: Int] = [:]
        var seasonal: [LibraryListeningTimeReport.SeasonalArtist] = []
        let minPlays = Self.seasonalMinimumPlays
        let minYears = Self.seasonalMinimumYears
        let minShare = Self.seasonalMinimumShare

        for sIdx in 0 ..< stats.count {
            let st = stats[sIdx]
            guard st.totalPlays > 0 else { continue }
            let first = bucketer.decompose(st.firstPlayedAt)
            let ymKey = first.year * 12 + (first.month - 1)
            discoveryCounts[ymKey, default: 0] &+= 1

            if st.totalPlays >= minPlays {
                let totalDouble = Double(st.totalPlays)
                for mIdx in 0 ..< 12 {
                    let cnt = st.monthCount(mIdx)
                    if cnt > 0,
                       Double(cnt) / totalDouble >= minShare,
                       st.distinctYearCount(mIdx) >= minYears
                    {
                        seasonal.append(.init(
                            name: st.displays[mIdx],
                            peakMonth: mIdx + 1,
                            peakMonthPlays: cnt,
                            totalPlays: st.totalPlays
                        ))
                    }
                }
            }
        }

        let discoveryByMonth = discoveryCounts
            .sorted { $0.key < $1.key }
            .map { key, cnt in
                let year = key >= 0 ? key / 12 : (key - 11) / 12
                let month = key - year * 12 + 1
                return LibraryListeningTimeReport.MonthlyDiscovery(year: year, month: month, newArtists: cnt)
            }

        seasonal.sort {
            if $0.share != $1.share { return $0.share > $1.share }
            return $0.totalPlays > $1.totalPlays
        }
        if seasonal.count > LibraryHygieneReport.maxExamples {
            seasonal.removeSubrange(LibraryHygieneReport.maxExamples...)
        }

        return LibraryListeningTimeReport(
            totalPlays: totalPlays,
            heatmap: heatmap,
            discoveryByMonth: discoveryByMonth,
            seasonalArtists: seasonal
        )
    }

    // swiftlint:enable function_body_length
}
