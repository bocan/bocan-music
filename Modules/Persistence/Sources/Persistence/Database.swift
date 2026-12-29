import Foundation
import GRDB
import Observability
import SQLite3
import Synchronization

/// Thread-safe, actor-isolated gateway to the SQLite database.
///
/// Wraps a `DatabasePool` (on-disk) or `DatabaseQueue` (in-memory) and runs
/// all migrations on first open.  Pass a `DatabaseLocation` to control where
/// the file lives; use `.inMemory` in tests.
///
/// ```swift
/// let db = try await Database(location: .application)
/// let tracks = try await db.read { db in try Track.fetchAll(db) }
/// ```
public actor Database {
    // MARK: - Types

    /// Where the SQLite file lives.
    public typealias Location = DatabaseLocation

    // MARK: - Properties

    private let writer: any DatabaseWriter
    private let log = AppLogger.make(.persistence)

    // MARK: - Init

    /// Opens (or creates) the database at `location` and applies all pending migrations.
    public init(location: Location = .application) async throws {
        let writer = try Self.makeWriter(location: location)
        self.writer = writer
        try await Self.configure(writer: writer)
    }

    // MARK: - Public read / write

    /// Runs `work` on a read-only database connection and returns the result.
    public func read<T: Sendable>(_ work: @Sendable (GRDB.Database) throws -> T) async throws -> T {
        try await self.writer.read(work)
    }

    /// Runs `work` on a write database connection, commits, and returns the result.
    public func write<T: Sendable>(_ work: @Sendable (GRDB.Database) throws -> T) async throws -> T {
        try await self.writer.write(work)
    }

    // MARK: - Typed fetch helpers

    /// Reads the record of type `Record` with primary key `id`, throwing
    /// `PersistenceError.notFound(entity:id:)` when no row matches.
    ///
    /// Folds the "fetch by primary key or throw not-found" body that otherwise
    /// recurs verbatim across the typed repositories' `fetch(id:)` methods.
    func fetchOne<Record: FetchableRecord & TableRecord & Sendable>(
        _: Record.Type,
        id: Int64,
        entity: String
    ) async throws -> Record {
        try await self.read { db in
            guard let record = try Record.fetchOne(db, key: id) else {
                throw PersistenceError.notFound(entity: entity, id: id)
            }
            return record
        }
    }

    // MARK: - Observation

    /// Returns a stream that emits the current value immediately and again on every change.
    ///
    /// The stream completes only if an error occurs or the consuming `Task` is cancelled.
    /// Uses `.mainActor` scheduling so GRDB uses `ValueMainObserver` instead of
    /// `ValueConcurrentObserver`. The latter takes a WAL snapshot via
    /// `WALSnapshotTransaction.commitAndRelease → reentrantSync → dispatch_sync`, which
    /// deadlocks due to a bug in GRDB 7.9.0+ (nested reentrant detection fails).
    ///
    /// The fix: set `requiresWriteAccess = true` so `DatabasePool._add` routes to
    /// `_addWriteOnly → ValueWriteOnlyObserver` instead of `_addConcurrent → ValueConcurrentObserver`.
    /// `ValueWriteOnlyObserver` fetches on the writer connection directly — no WAL snapshot,
    /// no deadlock. Reads and writes are serialized on the writer queue, which is acceptable
    /// because observations are infrequent and the app uses actor-isolated access anyway.
    public func observe<T: Sendable>(
        value: @escaping @Sendable (GRDB.Database) throws -> T
    ) -> AsyncThrowingStream<T, Error> {
        var observation = ValueObservation.tracking(value)
        observation.requiresWriteAccess = true // use ValueWriteOnlyObserver, avoid WAL snapshot deadlock
        let writer = self.writer
        return AsyncThrowingStream { continuation in
            let cancellable = observation.start(
                in: writer,
                scheduling: .async(onQueue: .main),
                onError: { continuation.finish(throwing: $0) },
                onChange: { continuation.yield($0) }
            )
            continuation.onTermination = { _ in cancellable.cancel() }
        }
    }

    /// Returns a stream that emits values whenever `regions` are modified.
    ///
    /// Use this overload when the observed region is known up front and should
    /// not be inferred from the fetch closure.
    /// Uses `requiresWriteAccess = true` — see `observe(value:)` for the full rationale.
    public func observe<T: Sendable>(
        regions: [any DatabaseRegionConvertible],
        value: @escaping @Sendable (GRDB.Database) throws -> T
    ) -> AsyncThrowingStream<T, Error> {
        var observation = ValueObservation.tracking(regions: regions, fetch: value)
        observation.requiresWriteAccess = true // use ValueWriteOnlyObserver, avoid WAL snapshot deadlock
        let writer = self.writer
        return AsyncThrowingStream { continuation in
            let cancellable = observation.start(
                in: writer,
                scheduling: .async(onQueue: .main),
                onError: { continuation.finish(throwing: $0) },
                onChange: { continuation.yield($0) }
            )
            continuation.onTermination = { _ in cancellable.cancel() }
        }
    }

    // MARK: - Internal observation bridge

    /// Starts a GRDB observation and returns a cancellable.
    /// Used by `AsyncObservation` to bridge from outside the actor.
    ///
    /// Uses `requiresWriteAccess = true` to route through `ValueWriteOnlyObserver`,
    /// avoiding the `ValueConcurrentObserver` WAL snapshot deadlock — see `observe(value:)`.
    func startObservation<T: Sendable>(
        observation: ValueObservation<ValueReducers.Fetch<T>>,
        continuation: AsyncThrowingStream<T, Error>.Continuation
    ) -> AnyDatabaseCancellable {
        var obs = observation
        obs.requiresWriteAccess = true // use ValueWriteOnlyObserver, avoid WAL snapshot deadlock
        return obs.start(
            in: self.writer,
            scheduling: .async(onQueue: .main),
            onError: { continuation.finish(throwing: $0) },
            onChange: { continuation.yield($0) }
        )
    }

    // MARK: - Maintenance

    /// Threshold below which `vacuum()` is a no-op.
    ///
    /// Reclaiming a few KB of free pages on every quit just churns disk and
    /// CloudKit-backed iCloud Drive backups; we only run it once the freelist
    /// has grown past 1 MB of unused space.
    private static let vacuumFreelistThresholdBytes: Int64 = 1 * 1024 * 1024

    /// Runs `PRAGMA incremental_vacuum` to reclaim free pages, but only when
    /// the freelist has grown past `vacuumFreelistThresholdBytes`.  Returns
    /// `true` if vacuuming actually ran.
    @discardableResult
    public func vacuum() async throws -> Bool {
        self.log.debug("vacuum.start")
        let didRun: Bool = try await self.writer.write { db in
            let pageSize = try Int64.fetchOne(db, sql: "PRAGMA page_size") ?? 0
            let freelist = try Int64.fetchOne(db, sql: "PRAGMA freelist_count") ?? 0
            let freeBytes = pageSize * freelist
            guard freeBytes >= Self.vacuumFreelistThresholdBytes else { return false }
            try db.execute(sql: "PRAGMA incremental_vacuum")
            return true
        }
        self.log.debug("vacuum.end", ["ran": didRun])
        return didRun
    }

    /// Runs `PRAGMA integrity_check` and throws if the result is not `ok`.
    public func integrityCheck() async throws {
        self.log.debug("integrity_check.start")
        let result: String = try await self.writer.read { db in
            let rows = try Row.fetchAll(db, sql: "PRAGMA integrity_check")
            return rows.first?["integrity_check"] ?? "error"
        }
        guard result == "ok" else {
            throw PersistenceError.integrityCheckFailed(details: result)
        }
        self.log.debug("integrity_check.end", ["result": result])
    }

    /// Returns the number of applied migrations.
    ///
    /// Reads from GRDB's bookkeeping table (`grdb_migrations`) rather than
    /// the SQLite `user_version` pragma — `user_version` is reserved for
    /// application use and should not be commandeered by infrastructure.
    public func schemaVersion() async throws -> Int {
        try await self.writer.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM grdb_migrations") ?? 0
        }
    }

    /// Backs up the live database into `destination` using SQLite's online
    /// backup API.  Writes are temporarily blocked while the snapshot copies,
    /// but the destination is a complete, self-contained file even when the
    /// source is in WAL mode.
    func backup(to destination: any DatabaseWriter) async throws {
        try self.writer.backup(to: destination)
    }

    // MARK: - Private helpers

    private static func makeWriter(location: Location) throws -> any DatabaseWriter {
        var config = Configuration()
        // Give GRDB's internal writer/reader queues .userInitiated QoS so that
        // @MainActor and other high-priority callers don't trigger the OS
        // thread-performance priority-inversion warning (GRDB Pool.swift:97).
        // GRDB propagates `targetQueue` through its entire queue hierarchy.
        config.targetQueue = DispatchQueue(
            label: "io.cloudcauldron.bocan.db",
            qos: .userInitiated
        )
        config.prepareDatabase { db in
            try Self.applyConnectionPragmas(in: db)
            Self.registerREGEXP(in: db)
        }
        guard let url = location.url else {
            // In-memory queues used by tests must apply the same per-connection
            // pragmas as the on-disk pool — otherwise FK enforcement, the
            // 5s busy timeout, and recursive triggers all silently differ
            // between production and tests.
            return try DatabaseQueue(configuration: config)
        }
        return try DatabasePool(path: url.path, configuration: config)
    }

    /// Per-connection PRAGMAs applied via `Configuration.prepareDatabase`.
    ///
    /// `foreign_keys` is per-connection in SQLite, so this must run on every
    /// database handle (every reader and writer in a `DatabasePool`, plus
    /// the single connection in a `DatabaseQueue`).
    private static func applyConnectionPragmas(in db: GRDB.Database) throws {
        try db.execute(sql: "PRAGMA foreign_keys = ON")
        try db.execute(sql: "PRAGMA busy_timeout = 5000")
        try db.execute(sql: "PRAGMA recursive_triggers = ON")
    }

    /// Registers the `REGEXP(pattern, value)` SQLite function directly via
    /// `sqlite3_create_function_v2` to eliminate per-row `DatabaseValue` boxing
    /// and Swift `String` bridging allocations.
    ///
    /// Uses a 1-entry raw-byte MRU fast path plus a bounded 64-entry LRU cache
    /// (`RegexCache`) per connection. Simple literal/alternation patterns get a
    /// single-pass 128-bit first-byte bitmask ASCII scanner on pure-ASCII input,
    /// falling back to cached `NSRegularExpression` for any non-ASCII bytes so
    /// Unicode case-folding semantics remain identical.
    private static func registerREGEXP(in db: GRDB.Database) {
        guard let conn = db.sqliteConnection else { return }
        let cache = RegexCache(capacity: 64)
        let userData = Unmanaged.passRetained(cache).toOpaque()
        let flags = SQLITE_UTF8 | SQLITE_DETERMINISTIC
        sqlite3_create_function_v2(
            conn,
            "REGEXP",
            2,
            flags,
            userData,
            { ctx, argc, argv in
                guard argc == 2,
                      let argv,
                      let v0 = argv[0],
                      let v1 = argv[1],
                      sqlite3_value_type(v0) != SQLITE_NULL,
                      sqlite3_value_type(v1) != SQLITE_NULL,
                      let rawUserData = sqlite3_user_data(ctx) else {
                    sqlite3_result_int(ctx, 0)
                    return
                }
                guard let patPtr = sqlite3_value_text(v0),
                      let valPtr = sqlite3_value_text(v1) else {
                    sqlite3_result_int(ctx, 0)
                    return
                }
                let patLen = Int(sqlite3_value_bytes(v0))
                let valLen = Int(sqlite3_value_bytes(v1))
                let cache = Unmanaged<RegexCache>.fromOpaque(rawUserData).takeUnretainedValue()
                let hit = cache.matchesUTF8(
                    patternPtr: patPtr,
                    patternLen: patLen,
                    valuePtr: valPtr,
                    valueLen: valLen
                )
                sqlite3_result_int(ctx, hit ? 1 : 0)
            },
            nil,
            nil,
            { rawUserData in
                guard let rawUserData else { return }
                Unmanaged<RegexCache>.fromOpaque(rawUserData).release()
            }
        )
    }

    /// Bounded per-connection cache for compiled `REGEXP` patterns.
    ///
    /// Guarded with an `NSLock` so the instance is safe across queues; on the
    /// hot path a single raw-byte MRU slot avoids both `String` allocation and
    /// dictionary hashing.
    private final class RegexCache: Sendable {
        final class ASCIIAlternations {
            let needles: [[UInt8]]
            let maskLo: UInt64 // bytes 0..63 (case-folded)
            let maskHi: UInt64 // bytes 64..127 (case-folded)
            let minLen: Int

            init(needles: [[UInt8]]) {
                self.needles = needles
                var lo: UInt64 = 0
                var hi: UInt64 = 0
                var minLen = Int.max
                for n in needles {
                    let b = n[0]
                    if b < 64 {
                        lo |= 1 << UInt64(b)
                    } else if b < 128 {
                        hi |= 1 << UInt64(b - 64)
                    }
                    if n.count < minLen { minLen = n.count }
                }
                self.maskLo = lo
                self.maskHi = hi
                self.minLen = minLen
            }
        }

        struct Entry {
            let patternBytes: [UInt8]
            let regex: NSRegularExpression?
            let ascii: ASCIIAlternations?
            var stamp: UInt64
        }

        struct CacheState: @unchecked Sendable {
            var entries: [String: Entry] = [:]
            var lastEntry: Entry?
            var clock: UInt64 = 0
        }

        private let capacity: Int
        private let state: Mutex<CacheState>

        init(capacity: Int) {
            self.capacity = max(1, capacity)
            var initial = CacheState()
            initial.entries.reserveCapacity(self.capacity)
            self.state = Mutex(initial)
        }

        func matchesUTF8(
            patternPtr: UnsafePointer<UInt8>,
            patternLen: Int,
            valuePtr: UnsafePointer<UInt8>,
            valueLen: Int
        ) -> Bool {
            let entry = self.lookup(patternPtr: patternPtr, patternLen: patternLen)
            if let ascii = entry.ascii {
                let fast = Self.matchASCIIAlternations(ascii, ptr: valuePtr, len: valueLen)
                if fast >= 0 {
                    return fast != 0
                }
            }
            guard let regex = entry.regex else {
                return false
            }
            let value = String(decoding: UnsafeBufferPointer(start: valuePtr, count: valueLen), as: UTF8.self)
            let range = NSRange(location: 0, length: value.utf16.count)
            return regex.rangeOfFirstMatch(in: value, options: [], range: range).location != NSNotFound
        }

        private func lookup(patternPtr: UnsafePointer<UInt8>, patternLen: Int) -> Entry {
            self.state.withLock { st in
                if let last = st.lastEntry, last.patternBytes.count == patternLen {
                    let same = last.patternBytes.withUnsafeBufferPointer { buf -> Bool in
                        guard let base = buf.baseAddress else { return patternLen == 0 }
                        return memcmp(base, patternPtr, patternLen) == 0
                    }
                    if same { return last }
                }

                let patternBytes = Array(UnsafeBufferPointer(start: patternPtr, count: patternLen))
                let pattern = String(decoding: patternBytes, as: UTF8.self)
                st.clock &+= 1
                if var hit = st.entries[pattern] {
                    hit.stamp = st.clock
                    st.entries[pattern] = hit
                    st.lastEntry = hit
                    return hit
                }

                let compiled: NSRegularExpression?
                do {
                    compiled = try NSRegularExpression(pattern: pattern, options: .caseInsensitive)
                } catch {
                    compiled = nil
                }
                let ascii = compiled == nil ? nil : Self.compileASCIIAlternations(patternBytes).map {
                    ASCIIAlternations(needles: $0)
                }
                let entry = Entry(patternBytes: patternBytes, regex: compiled, ascii: ascii, stamp: st.clock)

                if st.entries.count >= self.capacity,
                   let victim = st.entries.min(by: { $0.value.stamp < $1.value.stamp })?.key {
                    st.entries.removeValue(forKey: victim)
                }
                st.entries[pattern] = entry
                st.lastEntry = entry
                return entry
            }
        }

        /// Compiles a pure printable-ASCII literal or `|`-alternation pattern
        /// (with optional leading `(?i)`) into lowercased UTF-8 needles.
        /// Returns `nil` for any pattern with regex metacharacters or non-ASCII bytes.
        private static func compileASCIIAlternations(_ patternBytes: [UInt8]) -> [[UInt8]]? {
            var start = 0
            if patternBytes.count >= 4,
               patternBytes[0] == 0x28, patternBytes[1] == 0x3F,
               patternBytes[2] == 0x69, patternBytes[3] == 0x29 {
                start = 4
            }
            guard start < patternBytes.count else { return nil }
            var needles: [[UInt8]] = []
            var current: [UInt8] = []
            for idx in start..<patternBytes.count {
                let byte = patternBytes[idx]
                if byte == 0x7C { // '|'
                    guard !current.isEmpty else { return nil }
                    needles.append(current)
                    current.removeAll(keepingCapacity: true)
                    continue
                }
                guard byte >= 0x20 && byte < 0x7F else { return nil }
                switch byte {
                case 0x2E, 0x5E, 0x24, 0x2A, 0x2B, 0x3F,
                     0x28, 0x29, 0x5B, 0x5D, 0x7B, 0x7D, 0x5C:
                    return nil
                default:
                    let lower = (byte >= 0x41 && byte <= 0x5A) ? (byte | 0x20) : byte
                    current.append(lower)
                }
            }
            guard !current.isEmpty else { return nil }
            needles.append(current)
            return needles
        }

        /// Single-pass matcher returning `1` (match), `0` (no match), or `-1`
        /// (non-ASCII byte encountered; caller falls back to `NSRegularExpression`).
        private static func matchASCIIAlternations(
            _ ascii: ASCIIAlternations,
            ptr: UnsafePointer<UInt8>,
            len: Int
        ) -> Int {
            let minLen = ascii.minLen
            if len < minLen {
                // Still check for non-ASCII? Wait: ICU can't match an ASCII
                // literal shorter than minLen except rare Unicode expansions (e.g. 'ß' -> "ss").
                var i = 0
                while i < len {
                    if ptr[i] >= 0x80 { return -1 }
                    i += 1
                }
                return 0
            }
            let maskLo = ascii.maskLo
            let maskHi = ascii.maskHi
            let needles = ascii.needles
            let needleCount = needles.count
            var i = 0
            while i < len {
                let raw = ptr[i]
                if raw >= 0x80 { return -1 }
                let bl = (raw >= 0x41 && raw <= 0x5A) ? (raw | 0x20) : raw
                let candidate: Bool
                if bl < 64 {
                    candidate = (maskLo & (1 << UInt64(bl))) != 0
                } else {
                    candidate = (maskHi & (1 << UInt64(bl - 64))) != 0
                }
                if candidate && (len - i) >= minLen {
                    var nIdx = 0
                    while nIdx < needleCount {
                        let needle = needles[nIdx]
                        let nLen = needle.count
                        if needle[0] == bl && (len - i) >= nLen {
                            var matched = true
                            var j = 1
                            while j < nLen {
                                let bj = ptr[i + j]
                                if bj >= 0x80 { return -1 }
                                let bjl = (bj >= 0x41 && bj <= 0x5A) ? (bj | 0x20) : bj
                                if bjl != needle[j] {
                                    matched = false
                                    break
                                }
                                j += 1
                            }
                            if matched { return 1 }
                        }
                        nIdx += 1
                    }
                }
                i += 1
            }
            return 0
        }
    }

    private static func configure(writer: any DatabaseWriter) async throws {
        // WAL mode for on-disk pools (no-op for in-memory queues).
        // wal_autocheckpoint: checkpoint after 400 pages (~1.6 MB) instead of the
        // SQLite default of 1,000. This prevents the WAL growing large enough that
        // ValueObservation delivers a stale (pre-WAL-replay) snapshot on the next
        // app launch, which surfaced as an empty library list despite rows being present.
        let log = AppLogger.make(.persistence)
        try await writer.write { db in
            do {
                try db.execute(sql: "PRAGMA journal_mode = WAL")
            } catch {
                // WAL is unavailable on read-only or network-mounted volumes.
                // Log a warning so degraded mode is visible; the app continues in DELETE journaling.
                log.warning("db.wal.unavailable", ["error": String(reflecting: error)])
            }
            try db.execute(sql: "PRAGMA wal_autocheckpoint = 400")
            try db.execute(sql: "PRAGMA auto_vacuum = INCREMENTAL")
        }
        var migrator = Migrator.make()
        try migrator.migrate(writer)
    }
}
