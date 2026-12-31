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
            var duration = SQLiteSum()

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
                    duration.add(sqlite3_column_double(stmt, 2))
                }
            }

            return LibrarySummaryStats(
                songCount: songs,
                albumCount: seenAlbums.count,
                artistCount: seenArtists.count,
                albumArtistCount: seenAlbumArtists.count,
                totalDuration: duration.value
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
        onRow: (OpaquePointer) throws -> Void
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
        onRow: (OpaquePointer) throws -> Void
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
                        try Self.bindInt64(stmt, Int32(i + 1), ids[start + i])
                    }
                },
                onRow: onRow
            )
            start = end
        }
    }

    static func maxRowID(_ db: GRDB.Database, table: String) throws -> Int {
        guard let conn = db.sqliteConnection else {
            throw DatabaseError(resultCode: .SQLITE_MISUSE, message: "Missing SQLite connection")
        }
        let sql = "SELECT MAX(id) FROM \(table)"
        var stmt: OpaquePointer?
        let prepare = sqlite3_prepare_v2(conn, sql, -1, &stmt, nil)
        guard prepare == SQLITE_OK, let stmt else {
            throw DatabaseError(
                resultCode: ResultCode(rawValue: prepare),
                message: String(cString: sqlite3_errmsg(conn)),
                sql: sql
            )
        }
        defer { sqlite3_finalize(stmt) }
        let step = sqlite3_step(stmt)
        if step == SQLITE_ROW, sqlite3_column_type(stmt, 0) != SQLITE_NULL {
            let val = sqlite3_column_int64(stmt, 0)
            if val > 0, val <= 500_000 {
                return Int(val)
            }
            return 0
        }
        guard step == SQLITE_DONE || step == SQLITE_ROW else {
            throw DatabaseError(
                resultCode: ResultCode(rawValue: step),
                message: String(cString: sqlite3_errmsg(conn)),
                sql: sql
            )
        }
        return 0
    }

    static func bindInt64(_ stmt: OpaquePointer, _ index: Int32, _ value: Int64) throws {
        let rc = sqlite3_bind_int64(stmt, index, value)
        guard rc == SQLITE_OK else {
            throw DatabaseError(
                resultCode: ResultCode(rawValue: rc),
                message: String(cString: sqlite3_errmsg(sqlite3_db_handle(stmt)))
            )
        }
    }

    static func bindDouble(_ stmt: OpaquePointer, _ index: Int32, _ value: Double) throws {
        let rc = sqlite3_bind_double(stmt, index, value)
        guard rc == SQLITE_OK else {
            throw DatabaseError(
                resultCode: ResultCode(rawValue: rc),
                message: String(cString: sqlite3_errmsg(sqlite3_db_handle(stmt)))
            )
        }
    }

    @inline(__always)
    static func columnString(_ stmt: OpaquePointer, _ index: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt, index) else { return "" }
        let len = Int(sqlite3_column_bytes(stmt, index))
        if len == 0 {
            return ""
        }
        return String(bytes: UnsafeBufferPointer(start: ptr, count: len), encoding: .utf8) ?? ""
    }

    @inline(__always)
    static func columnOptionalString(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return self.columnString(stmt, index)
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
        let count = min(lhs.count, rhs.count)
        for idx in 0 ..< count where lhs[idx] != rhs[idx] {
            return lhs[idx] < rhs[idx]
        }
        return lhs.count < rhs.count
    }

    /// FNV-1a 64-bit hash over ASCII-lowercased bytes.
    @inline(__always)
    static func fnv1aASCIILower(_ bytes: UnsafeBufferPointer<UInt8>) -> UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in bytes {
            let lower = (byte >= 65 && byte <= 90) ? (byte &+ 32) : byte
            hash ^= UInt64(lower)
            hash &*= 0x0100_0000_01B3
        }
        return hash
    }

    /// Matches SQLite's `lower(text)`: lowercases ASCII A-Z only, leaving
    /// non-ASCII UTF-8 bytes intact.
    static func sqliteLowerString(_ bytes: UnsafeBufferPointer<UInt8>) -> String {
        if bytes.isEmpty {
            return ""
        }
        var hasUpper = false
        for byte in bytes where byte >= 65 && byte <= 90 {
            hasUpper = true
            break
        }
        if !hasUpper {
            return String(bytes: bytes, encoding: .utf8) ?? ""
        }
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: bytes.count) { buf in
            for idx in 0 ..< bytes.count {
                let byte = bytes[idx]
                buf[idx] = (byte >= 65 && byte <= 90) ? (byte &+ 32) : byte
            }
            return String(bytes: buf, encoding: .utf8) ?? ""
        }
    }

    /// Trims leading and trailing ASCII spaces (0x20), matching SQLite's
    /// single-argument `trim(x)`.
    @inline(__always)
    static func sqliteTrimmedSlice(_ bytes: UnsafeBufferPointer<UInt8>) -> UnsafeBufferPointer<UInt8> {
        var start = 0
        var end = bytes.count
        while start < end, bytes[start] == 0x20 {
            start &+= 1
        }
        while end > start, bytes[end &- 1] == 0x20 {
            end &-= 1
        }
        if start == 0, end == bytes.count {
            return bytes
        }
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
                if self.bits[word] & mask != 0 {
                    return false
                }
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
}
