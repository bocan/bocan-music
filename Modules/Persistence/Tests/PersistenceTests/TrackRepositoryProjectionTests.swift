import Foundation
import Testing
@testable import Persistence

@Suite("Track Repository Projection Tests")
struct TrackRepositoryProjectionTests {
    private func makeDatabase() async throws -> Database {
        try await Database(location: .inMemory)
    }

    private func makeTrack(
        fileURL: String = "file:///tmp/test.flac",
        title: String? = "Test Track"
    ) -> Track {
        let now = Int64(Date().timeIntervalSince1970)
        return Track(
            fileURL: fileURL,
            fileSize: 1024,
            fileMtime: now,
            fileFormat: "flac",
            duration: 180,
            title: title,
            addedAt: now,
            updatedAt: now
        )
    }

    @Test("fetchAllForList keeps the full-query ordering for artist, genre, and composer")
    func fetchAllForListMatchesFullOrdering() async throws {
        let db = try await makeDatabase()
        let repo = TrackRepository(database: db)
        let artist = try await ArtistRepository(database: db).findOrCreate(name: "Artist")
        let artistID = try #require(artist.id)
        let album = try await AlbumRepository(database: db).findOrCreate(
            title: "Album",
            albumArtistID: artistID
        )
        let now: Int64 = 1_700_000_000

        var secondTrack = self.makeTrack(fileURL: "file:///tmp/zulu.flac", title: "Zulu")
        secondTrack.artistID = artistID
        secondTrack.albumID = album.id
        secondTrack.trackNumber = 2
        secondTrack.genre = "Rock"
        secondTrack.composer = "Shared"
        secondTrack.addedAt = now + 10
        secondTrack.updatedAt = now + 10
        let secondID = try await repo.insert(secondTrack)

        var firstTrack = self.makeTrack(fileURL: "file:///tmp/alpha.flac", title: "Alpha")
        firstTrack.artistID = artistID
        firstTrack.albumID = album.id
        firstTrack.trackNumber = 1
        firstTrack.genre = "Rock"
        firstTrack.composer = "Shared"
        firstTrack.addedAt = now
        firstTrack.updatedAt = now
        let firstID = try await repo.insert(firstTrack)

        let fullArtist = try await repo.fetchAll(artistID: artistID).compactMap(\.id)
        let listArtist = try await repo.fetchAllForList(artistID: artistID).compactMap(\.id)
        #expect(listArtist == fullArtist)
        #expect(listArtist == [firstID, secondID])

        let fullGenre = try await repo.fetchAll(genre: "Rock").compactMap(\.id)
        let listGenre = try await repo.fetchAllForList(genre: "Rock").compactMap(\.id)
        #expect(listGenre == fullGenre)
        #expect(listGenre == [firstID, secondID])

        let fullComposer = try await repo.fetchAll(composer: "Shared").compactMap(\.id)
        let listComposer = try await repo.fetchAllForList(composer: "Shared").compactMap(\.id)
        #expect(listComposer == fullComposer)
        #expect(listComposer == [firstID, secondID])
    }

    @Test("fetchByIDs preserves requested order and skips missing IDs")
    func fetchByIDsPreservesOrder() async throws {
        let db = try await makeDatabase()
        let repo = TrackRepository(database: db)
        let firstID = try await repo.insert(self.makeTrack(fileURL: "file:///tmp/a.flac", title: "A"))
        let secondID = try await repo.insert(self.makeTrack(fileURL: "file:///tmp/b.flac", title: "B"))
        let thirdID = try await repo.insert(self.makeTrack(fileURL: "file:///tmp/c.flac", title: "C"))

        let fetched = try await repo.fetchByIDs([thirdID, 999_999, firstID])
        #expect(fetched.map { $0.id } == [thirdID, firstID])
        #expect(Set(fetched.map { $0.id }) == Set([firstID, thirdID]))
        #expect(!fetched.contains { $0.id == secondID })
    }

    @Test("fetchMissingContentHashTargets matches the count and progress predicate")
    func fetchMissingContentHashTargetsMatchesPredicate() async throws {
        let db = try await makeDatabase()
        let repo = TrackRepository(database: db)

        var missing = self.makeTrack(fileURL: "file:///tmp/missing.flac")
        missing.fileBookmark = Data([1])
        let missingID = try await repo.insert(missing)

        var nonFile = self.makeTrack(fileURL: "https://example.test/stream.mp3")
        nonFile.fileBookmark = Data([2])
        let nonFileID = try await repo.insert(nonFile)

        var hashed = self.makeTrack(fileURL: "file:///tmp/hashed.flac")
        hashed.fileBookmark = Data([3])
        hashed.contentHash = "deadbeef"
        _ = try await repo.insert(hashed)

        var disabled = self.makeTrack(fileURL: "file:///tmp/disabled.flac")
        disabled.fileBookmark = Data([4])
        disabled.disabled = true
        _ = try await repo.insert(disabled)

        // No bookmark: the service cannot read it, so it is not a candidate.
        _ = try await repo.insert(self.makeTrack(fileURL: "file:///tmp/nobookmark.flac"))

        let targets = try await repo.fetchMissingContentHashTargets(limit: 10)
        #expect(targets.map(\.id) == [missingID, nonFileID])
        #expect(try await repo.countMissingContentHash() == targets.count)
        let stream = await repo.observeMissingContentHashCount()
        var iterator = stream.makeAsyncIterator()
        #expect(try await iterator.next() == targets.count)

        let limited = try await repo.fetchMissingContentHashTargets(limit: 1)
        #expect(limited.map(\.id) == [missingID])
    }
}
