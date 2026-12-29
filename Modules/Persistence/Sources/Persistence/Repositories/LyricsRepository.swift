import GRDB
import Observability

/// Read/write access to the `lyrics` table.
public struct LyricsRepository: Sendable {
    // MARK: - Properties

    private let database: Database
    private let log = AppLogger.make(.persistence)

    // MARK: - Init

    /// Creates a repository backed by `database`.
    public init(database: Database) {
        self.database = database
    }

    // MARK: - Write

    /// Inserts or replaces lyrics for `trackID`.
    public func save(_ lyrics: Lyrics) async throws {
        try await self.database.write { db in
            try Self.save(db, lyrics)
        }
        self.log.debug("lyrics.save", ["track": lyrics.trackID, "source": lyrics.source ?? "nil"])
    }

    /// Inserts or replaces lyrics for `trackID` on an open connection.
    public static func save(_ db: GRDB.Database, _ lyrics: Lyrics) throws {
        try lyrics.save(db)
    }

    /// Deletes lyrics for `trackID`.
    public func delete(trackID: Int64) async throws {
        try await self.database.write { db in
            try db.execute(
                sql: "DELETE FROM lyrics WHERE track_id = ?",
                arguments: [trackID]
            )
        }
        self.log.debug("lyrics.delete", ["track": trackID])
    }

    // MARK: - Read

    /// Fetches the lyrics for `trackID`, or `nil` if none are stored.
    public func fetch(trackID: Int64) async throws -> Lyrics? {
        try await self.database.read { db in
            try Lyrics.fetchOne(db, key: trackID)
        }
    }

    /// Fetches all stored lyrics rows in a single query.
    public func fetchAll() async throws -> [Lyrics] {
        try await self.database.read { db in
            try Lyrics.fetchAll(db)
        }
    }

    // MARK: - Observation

    /// Returns a stream that emits the `Lyrics` row for `trackID` (or `nil`) on every change.
    public func observe(trackID: Int64) async -> AsyncThrowingStream<Lyrics?, Error> {
        await self.database.observe { db in
            try Lyrics.fetchOne(db, key: trackID)
        }
    }
}
