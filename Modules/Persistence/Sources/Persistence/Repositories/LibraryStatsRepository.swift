import Foundation
import GRDB
import Observability
import SQLite3

// MARK: - LibrarySummaryStats

/// Whole-library aggregate counts for the Library Summary window (#373).
/// Every figure counts enabled tracks only, matching what the browse views
/// show; disabled rows are invisible in the UI so they don't count here.
public struct LibrarySummaryStats: Equatable, Sendable {
    /// Enabled tracks.
    public let songCount: Int
    /// Albums with at least one enabled track.
    public let albumCount: Int
    /// Distinct track-level artists with at least one enabled track.
    public let artistCount: Int
    /// Distinct artists credited as the album artist of at least one album
    /// with an enabled track (the Artists view's "Album Artists" scope).
    public let albumArtistCount: Int
    /// Sum of enabled tracks' durations, in seconds.
    public let totalDuration: TimeInterval

    public init(
        songCount: Int,
        albumCount: Int,
        artistCount: Int,
        albumArtistCount: Int,
        totalDuration: TimeInterval
    ) {
        self.songCount = songCount
        self.albumCount = albumCount
        self.artistCount = artistCount
        self.albumArtistCount = albumArtistCount
        self.totalDuration = totalDuration
    }
}

// MARK: - LibraryStatsRepository

/// Read-only aggregate queries over the whole library.
public struct LibraryStatsRepository: Sendable {
    /// Internal (not private): the hygiene detectors live in a file-split
    /// extension (`LibraryStatsRepository+Hygiene.swift`) and read through it.
    let database: Database

    /// Creates a repository backed by `database`.
    public init(database: Database) {
        self.database = database
    }

    /// Fetches all summary figures in a single read transaction with one
    /// direct `sqlite3_step` scan over `tracks` and one lightweight scan over
    /// `albums`.
    public func fetchSummary() async throws -> LibrarySummaryStats {
        try await self.database.read { db in
            let maxAlbumHint = try Self.maxRowID(db, table: "albums")
            var albumArtistMap = CompactInt64Map(capacityHint: maxAlbumHint)
            try Self.forEachRow(
                db,
                sql: "SELECT id, album_artist_id FROM albums"
            ) { stmt in
                if sqlite3_column_type(stmt, 1) != SQLITE_NULL {
                    let albumID = sqlite3_column_int64(stmt, 0)
                    let artistID = sqlite3_column_int64(stmt, 1)
                    albumArtistMap.set(albumID, value: artistID)
                }
            }

            let maxArtistHint = try Self.maxRowID(db, table: "artists")
            var seenAlbums = CompactIDSet(capacityHint: maxAlbumHint)
            var seenArtists = CompactIDSet(capacityHint: maxArtistHint)
            var seenAlbumArtists = CompactIDSet(capacityHint: maxArtistHint)
            var songs = 0
            var duration = 0.0

            try Self.forEachRow(
                db,
                sql: "SELECT album_id, artist_id, duration FROM tracks WHERE disabled = 0"
            ) { stmt in
                songs &+= 1
                if sqlite3_column_type(stmt, 0) != SQLITE_NULL {
                    let albumID = sqlite3_column_int64(stmt, 0)
                    if seenAlbums.insert(albumID) {
                        if let albumArtistID = albumArtistMap.get(albumID) {
                            _ = seenAlbumArtists.insert(albumArtistID)
                        }
                    }
                }
                if sqlite3_column_type(stmt, 1) != SQLITE_NULL {
                    _ = seenArtists.insert(sqlite3_column_int64(stmt, 1))
                }
                if sqlite3_column_type(stmt, 2) != SQLITE_NULL {
                    duration += sqlite3_column_double(stmt, 2)
                }
            }

            return LibrarySummaryStats(
                songCount: songs,
                albumCount: seenAlbums.count,
                artistCount: seenArtists.count,
                albumArtistCount: seenAlbumArtists.count,
                totalDuration: duration
            )
        }
    }
}

// MARK: - Internal SQLite & compact aggregation helpers

extension LibraryStatsRepository {
    /// Prepares `sql`, steps through every returned row invoking `onRow`, and
    /// finalizes the statement on exit. Avoids GRDB `Row` boxing overhead.
    static func forEachRow(
        _ db: GRDB.Database,
        sql: String,
        bind: ((OpaquePointer) throws -> Void)? = nil,
        _ onRow: (OpaquePointer) throws -> Void
    ) throws {
        guard let conn = db.sqliteConnection else {
            throw DatabaseError(
                resultCode: .SQLITE_MISUSE,
                message: "Missing SQLite connection",
                sql: sql
            )
        }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(conn, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else {
            throw DatabaseError(
                resultCode: ResultCode(rawValue: rc),
                message: String(cString: sqlite3_errmsg(conn)),
                sql: sql
            )
        }
        defer { sqlite3_finalize(stmt) }
        if let bind {
            try bind(stmt)
        }
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_ROW {
                try onRow(stmt)
            } else if step == SQLITE_DONE {
                break
            } else {
                throw DatabaseError(
                    resultCode: ResultCode(rawValue: step),
                    message: String(cString: sqlite3_errmsg(conn)),
                    sql: sql
                )
            }
        }
    }

    static func forEachIDChunk(
        _ db: GRDB.Database,
        ids: [Int64],
        chunkSize: Int = 500,
        sqlBuilder: (String) -> String,
        _ onRow: (OpaquePointer) throws -> Void
    ) throws {
        guard !ids.isEmpty else { return }
        var start = 0
        while start < ids.count {
            let end = min(start + chunkSize, ids.count)
            let count = end - start
            let placeholders = Array(repeating: "?", count: count).joined(separator: ",")
            try Self.forEachRow(
                db,
                sql: sqlBuilder(placeholders),
                bind: { stmt in
                    for i in 0 ..< count {
                        sqlite3_bind_int64(stmt, Int32(i + 1), ids[start + i])
                    }
                },
                onRow
            )
            start = end
        }
    }

    static func maxRowID(_ db: GRDB.Database, table: String) throws -> Int {
        guard let conn = db.sqliteConnection else { return 0 }
        let sql = "SELECT MAX(id) FROM \(table)"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(conn, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return 0
        }
        defer { sqlite3_finalize(stmt) }
        if sqlite3_step(stmt) == SQLITE_ROW, sqlite3_column_type(stmt, 0) != SQLITE_NULL {
            let val = sqlite3_column_int64(stmt, 0)
            if val > 0, val <= 500_000 {
                return Int(val)
            }
        }
        return 0
    }

    @inline(__always)
    static func columnString(_ stmt: OpaquePointer, _ index: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt, index) else { return "" }
        let len = Int(sqlite3_column_bytes(stmt, index))
        if len == 0 { return "" }
        return String(decoding: UnsafeBufferPointer(start: ptr, count: len), as: UTF8.self)
    }

    @inline(__always)
    static func columnOptionalString(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return Self.columnString(stmt, index)
    }

    @inline(__always)
    static func columnOptionalInt(_ stmt: OpaquePointer, _ index: Int32) -> Int? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return Int(sqlite3_column_int64(stmt, index))
    }

    @inline(__always)
    static func columnOptionalInt64(_ stmt: OpaquePointer, _ index: Int32) -> Int64? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return sqlite3_column_int64(stmt, index)
    }

    @inline(__always)
    static func columnOptionalDouble(_ stmt: OpaquePointer, _ index: Int32) -> Double? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return sqlite3_column_double(stmt, index)
    }

    /// SQLite's default BINARY collation: raw UTF-8 byte order.
    @inline(__always)
    static func binaryPrecedes(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf8.lexicographicallyPrecedes(rhs.utf8)
    }

    @inline(__always)
    static func binaryBytesPrecedes(_ lhs: UnsafeBufferPointer<UInt8>, _ rhs: UnsafeBufferPointer<UInt8>) -> Bool {
        let n = min(lhs.count, rhs.count)
        for i in 0 ..< n {
            if lhs[i] != rhs[i] { return lhs[i] < rhs[i] }
        }
        return lhs.count < rhs.count
    }

    /// FNV-1a 64-bit hash over ASCII-lowercased bytes.
    @inline(__always)
    static func fnv1aASCIILower(_ bytes: UnsafeBufferPointer<UInt8>) -> UInt64 {
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        for b in bytes {
            let lb = (b >= 65 && b <= 90) ? (b &+ 32) : b
            h ^= UInt64(lb)
            h &*= 0x0100_0000_01B3
        }
        return h
    }

    /// Matches SQLite's `lower(text)`: lowercases ASCII A-Z only, leaving
    /// non-ASCII UTF-8 bytes intact.
    static func sqliteLowerString(_ bytes: UnsafeBufferPointer<UInt8>) -> String {
        if bytes.isEmpty { return "" }
        var hasUpper = false
        for b in bytes where b >= 65 && b <= 90 {
            hasUpper = true
            break
        }
        if !hasUpper {
            return String(decoding: bytes, as: UTF8.self)
        }
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: bytes.count) { buf in
            for i in 0 ..< bytes.count {
                let b = bytes[i]
                buf[i] = (b >= 65 && b <= 90) ? (b &+ 32) : b
            }
            return String(decoding: buf, as: UTF8.self)
        }
    }

    /// Trims leading and trailing ASCII spaces (0x20), matching SQLite's
    /// single-argument `trim(x)`.
    @inline(__always)
    static func sqliteTrimmedSlice(_ bytes: UnsafeBufferPointer<UInt8>) -> UnsafeBufferPointer<UInt8> {
        var start = 0
        var end = bytes.count
        while start < end, bytes[start] == 0x20 { start &+= 1 }
        while end > start, bytes[end &- 1] == 0x20 { end &-= 1 }
        if start == 0, end == bytes.count { return bytes }
        guard let base = bytes.baseAddress else { return UnsafeBufferPointer(start: nil, count: 0) }
        return UnsafeBufferPointer(start: base.advanced(by: start), count: end - start)
    }

    /// Fast dense bitset for non-negative row IDs with `Set<Int64>` fallback
    /// for sparse/large/negative IDs.
    struct CompactIDSet {
        private var bits: [UInt64]
        private let limit: Int
        private var denseCount = 0
        private var overflow = Set<Int64>()

        init(capacityHint: Int) {
            let cap = min(max(capacityHint + 1, 64), 500_001)
            self.limit = cap
            self.bits = Array(repeating: 0, count: (cap + 63) >> 6)
        }

        var count: Int {
            self.denseCount + self.overflow.count
        }

        @inline(__always)
        mutating func insert(_ id: Int64) -> Bool {
            if id >= 0, id < Int64(self.limit) {
                let idx = Int(id)
                let word = idx >> 6
                let mask: UInt64 = 1 << (idx & 63)
                if self.bits[word] & mask != 0 { return false }
                self.bits[word] |= mask
                self.denseCount &+= 1
                return true
            }
            return self.overflow.insert(id).inserted
        }
    }

    /// Fast dense array map for `Int64 -> Int64` with `Dictionary` fallback.
    struct CompactInt64Map {
        private var values: [Int64]
        private var present: [UInt64]
        private let limit: Int
        private var overflow: [Int64: Int64] = [:]

        init(capacityHint: Int) {
            let cap = min(max(capacityHint + 1, 64), 500_001)
            self.limit = cap
            self.values = Array(repeating: 0, count: cap)
            self.present = Array(repeating: 0, count: (cap + 63) >> 6)
        }

        @inline(__always)
        mutating func set(_ key: Int64, value: Int64) {
            if key >= 0, key < Int64(self.limit) {
                let idx = Int(key)
                self.values[idx] = value
                self.present[idx >> 6] |= 1 << (idx & 63)
            } else {
                self.overflow[key] = value
            }
        }

        @inline(__always)
        func get(_ key: Int64) -> Int64? {
            if key >= 0, key < Int64(self.limit) {
                let idx = Int(key)
                if self.present[idx >> 6] & (1 << (idx & 63)) != 0 {
                    return self.values[idx]
                }
                return nil
            }
            return self.overflow[key]
        }
    }

    /// Zero-allocation byte interner keyed by ASCII-lowercased UTF-8 bytes
    /// (matching SQLite's `LOWER()`). Returns dense integer IDs `0..<count`.
    struct ASCIILowerInterner {
        private struct Entry {
            var offset: Int = 0
            var length: Int = 0
            var hash: UInt64 = 0
            var id: Int = -1
        }

        private var arena: [UInt8] = []
        private var slots: [Entry]
        private var mask: Int
        private(set) var strings: [String] = []

        init(initialBuckets: Int = 64) {
            var cap = 16
            while cap < initialBuckets { cap <<= 1 }
            self.slots = Array(repeating: Entry(), count: cap)
            self.mask = cap - 1
        }

        var count: Int {
            self.strings.count
        }

        @inline(__always)
        mutating func intern(_ raw: UnsafeBufferPointer<UInt8>) -> Int {
            let hash = LibraryStatsRepository.fnv1aASCIILower(raw)
            var idx = Int(truncatingIfNeeded: hash) & self.mask
            while true {
                let entry = self.slots[idx]
                if entry.id == -1 {
                    break
                }
                if entry.hash == hash, entry.length == raw.count, self.matches(entry, raw) {
                    return entry.id
                }
                idx = (idx &+ 1) & self.mask
            }
            let newID = self.strings.count
            let offset = self.arena.count
            self.arena.reserveCapacity(offset + raw.count)
            for b in raw {
                self.arena.append((b >= 65 && b <= 90) ? (b &+ 32) : b)
            }
            let str = raw.isEmpty ? "" : String(decoding: self.arena[offset ..< (offset + raw.count)], as: UTF8.self)
            self.strings.append(str)
            self.slots[idx] = Entry(offset: offset, length: raw.count, hash: hash, id: newID)
            if self.strings.count * 2 >= self.slots.count {
                self.grow()
            }
            return newID
        }

        @inline(__always)
        private func matches(_ entry: Entry, _ raw: UnsafeBufferPointer<UInt8>) -> Bool {
            self.arena.withUnsafeBufferPointer { buf in
                for i in 0 ..< entry.length {
                    let b = raw[i]
                    let lb = (b >= 65 && b <= 90) ? (b &+ 32) : b
                    if buf[entry.offset &+ i] != lb { return false }
                }
                return true
            }
        }

        private mutating func grow() {
            let newCap = self.slots.count << 1
            let newMask = newCap - 1
            var newSlots = Array(repeating: Entry(), count: newCap)
            for entry in self.slots where entry.id != -1 {
                var idx = Int(truncatingIfNeeded: entry.hash) & newMask
                while newSlots[idx].id != -1 {
                    idx = (idx &+ 1) & newMask
                }
                newSlots[idx] = entry
            }
            self.slots = newSlots
            self.mask = newMask
        }
    }

    /// Fast local-time calendar bucketer matching SQLite's
    /// `strftime(..., ts, 'unixepoch', 'localtime')`. Caches `tm_gmtoff` per
    /// UTC day when the day's start and end share the same offset (true for
    /// ~363/365 days/year), and falls back directly to `localtime_r` on DST
    /// transition days or dates outside 1970...2100.
    struct LocalTimeBucketer {
        struct Components {
            let year: Int
            let month: Int
            let weekday: Int // 0 = Sun ... 6 = Sat
            let hour: Int
        }

        // Flat day-offset cache: day -> offsetSeconds (sentinel Int32.min = unknown, Int32.max = variable/DST day)
        private var dayCache: [Int64: Int32] = [:]
        var lastDay: Int64 = Int64.min
        var lastOffset: Int32 = 0
        // Fast flat array covering 2015-01-01 .. 2031-12-31 (~6210 days, ~24 KB, L1-friendly).
        // Sentinels: Int32.min = uncached, Int32.max = DST transition day (call localtime_r).
        private static let flatBaseDay: Int64 = 16_436 // 2015-01-01
        private static let flatDayCount = 6_210
        private var flatDays: [Int32]

        init() {
            tzset()
            self.flatDays = Array(repeating: Int32.min, count: Self.flatDayCount)
        }

        @inline(__always)
        mutating func decompose(_ epoch: Int64) -> Components {
            if epoch >= 0, epoch <= 4_102_444_800 {
                let day = epoch / 86_400
                let offset: Int32
                if day == self.lastDay {
                    offset = self.lastOffset
                } else {
                    let flatIdx = Int(day - Self.flatBaseDay)
                    if flatIdx >= 0, flatIdx < Self.flatDayCount {
                        let cached = self.flatDays[flatIdx]
                        if cached == Int32.max {
                            return self.decomposeSlow(epoch)
                        } else if cached != Int32.min {
                            offset = cached
                            self.lastDay = day
                            self.lastOffset = cached
                        } else {
                            guard let off = self.resolveDayOffset(day) else {
                                self.flatDays[flatIdx] = Int32.max
                                return self.decomposeSlow(epoch)
                            }
                            self.flatDays[flatIdx] = off
                            self.lastDay = day
                            self.lastOffset = off
                            offset = off
                        }
                    } else if let cached = self.dayCache[day] {
                        if cached == Int32.max {
                            return self.decomposeSlow(epoch)
                        }
                        offset = cached
                        self.lastDay = day
                        self.lastOffset = cached
                    } else {
                        guard let off = self.resolveDayOffset(day) else {
                            self.dayCache[day] = Int32.max
                            return self.decomposeSlow(epoch)
                        }
                        self.dayCache[day] = off
                        self.lastDay = day
                        self.lastOffset = off
                        offset = off
                    }
                }
                let localEpoch = epoch + Int64(offset)
                let localDay = Self.floorDiv(localEpoch, 86_400)
                let secOfDay = localEpoch - localDay * 86_400
                let weekday = Int(((localDay + 4) % 7 + 7) % 7)
                let hour = Int(secOfDay / 3600)
                let (year, month) = Self.civilYearMonth(fromDays: localDay)
                return Components(year: year, month: month, weekday: weekday, hour: hour)
            }
            return self.decomposeSlow(epoch)
        }

        private func resolveDayOffset(_ day: Int64) -> Int32? {
            var t0 = time_t(day * 86_400)
            var t1 = time_t(day * 86_400 + 86_399)
            var tm0 = tm()
            var tm1 = tm()
            localtime_r(&t0, &tm0)
            localtime_r(&t1, &tm1)
            return tm0.tm_gmtoff == tm1.tm_gmtoff ? Int32(tm0.tm_gmtoff) : nil
        }

        @inline(__always)
        mutating func year(of epoch: Int64) -> Int {
            self.decompose(epoch).year
        }

        private func decomposeSlow(_ epoch: Int64) -> Components {
            var t = time_t(epoch)
            var out = tm()
            localtime_r(&t, &out)
            return Components(
                year: Int(out.tm_year) + 1900,
                month: Int(out.tm_mon) + 1,
                weekday: Int(out.tm_wday),
                hour: Int(out.tm_hour)
            )
        }

        @inline(__always)
        private static func floorDiv(_ a: Int64, _ b: Int64) -> Int64 {
            let q = a / b
            let r = a % b
            return (r != 0 && (r < 0) != (b < 0)) ? (q - 1) : q
        }

        /// Howard Hinnant's proleptic Gregorian civil_from_days algorithm.
        @inline(__always)
        private static func civilYearMonth(fromDays zInput: Int64) -> (Int, Int) {
            let z = zInput + 719_468
            let era = (z >= 0 ? z : z - 146_096) / 146_097
            let doe = z - era * 146_097
            let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
            let y = yoe + era * 400
            let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
            let mp = (5 * doy + 2) / 153
            let m = mp < 10 ? mp + 3 : mp - 9
            let year = y + (m <= 2 ? 1 : 0)
            return (Int(year), Int(m))
        }
    }
}
