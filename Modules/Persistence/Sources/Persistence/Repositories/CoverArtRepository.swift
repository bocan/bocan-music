import GRDB
import Observability

/// Hash-deduplicating read/write access to the `cover_art` table.
///
/// All writes use `save()` (insert-or-ignore semantics keyed on `hash`).
/// Callers are responsible for reference-counting before deleting.
public struct CoverArtRepository: Sendable {
    // MARK: - Properties

    private let database: Database
    private let log = AppLogger.make(.persistence)

    // MARK: - Init

    /// Creates a repository backed by `database`.
    public init(database: Database) {
        self.database = database
    }

    // MARK: - Write

    /// Saves `art` by hash.  If an identical hash already exists, returns the
    /// stored path, filling in any NULL `width` / `height` / `byte_size` /
    /// `source` from `art` so rows persisted before those were recorded heal
    /// on the next rescan (#417). Non-NULL values are never overwritten.
    ///
    /// Returns the canonical path that callers should reference.
    @discardableResult
    public func save(_ art: CoverArt) async throws -> String {
        try await self.database.write { db in
            try Self.save(db, art)
        }
    }

    /// Saves `art` by hash on an open connection, preserving existing non-NULL
    /// fields and returning the canonical stored path.
    @discardableResult
    public static func save(_ db: GRDB.Database, _ art: CoverArt) throws -> String {
        if var existing = try CoverArt.fetchOne(db, key: art.hash) {
            let filled = CoverArt(
                hash: existing.hash,
                path: existing.path,
                width: existing.width ?? art.width,
                height: existing.height ?? art.height,
                format: existing.format ?? art.format,
                byteSize: existing.byteSize ?? art.byteSize,
                source: existing.source ?? art.source
            )
            if filled != existing {
                existing = filled
                try existing.update(db)
            }
            return existing.path
        }
        try art.save(db)
        return art.path
    }

    /// Deletes the cover-art row with `hash`.
    ///
    /// **Callers must check reference counts** before calling this.
    public func delete(hash: String) async throws {
        try await self.database.write { db in
            try db.execute(
                sql: "DELETE FROM cover_art WHERE hash = ?",
                arguments: [hash]
            )
        }
        self.log.debug("cover_art.delete", ["hash": hash])
    }

    // MARK: - Read

    /// Fetches the cover-art row for `hash`, or `nil` if absent.
    public func fetch(hash: String) async throws -> CoverArt? {
        try await self.database.read { db in
            try CoverArt.fetchOne(db, key: hash)
        }
    }

    /// The hashes an album or a track shows. One query, for the cache sweep,
    /// which must not evict a cover still in use: the eviction would clear the
    /// links, and a quick scan does not re-read an unchanged file (#576).
    public func hashesInUse() async throws -> Set<String> {
        try await self.database.read { db in
            try Set(String.fetchAll(db, sql: """
            SELECT cover_art_hash FROM albums WHERE cover_art_hash IS NOT NULL
            UNION
            SELECT cover_art_hash FROM tracks WHERE cover_art_hash IS NOT NULL
            """))
        }
    }

    /// The hashes of every row whose `source` is one of `sources`. One query,
    /// for the cache sweep that must keep art a rescan cannot rebuild (#570).
    public func hashes(withSourceIn sources: Set<String>) async throws -> Set<String> {
        guard !sources.isEmpty else { return [] }
        let values = sources.sorted()
        return try await self.database.read { db in
            try Set(String.fetchAll(
                db,
                sql: "SELECT hash FROM cover_art WHERE source IN (\(databaseQuestionMarks(count: values.count)))",
                arguments: StatementArguments(values)
            ))
        }
    }
}
