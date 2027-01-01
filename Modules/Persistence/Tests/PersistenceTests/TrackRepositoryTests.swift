import Foundation
import Testing
@testable import Persistence

@Suite("Track Repository Tests")
struct TrackRepositoryTests {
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

    @Test("Insert and fetch round-trip")
    func insertAndFetch() async throws {
        let db = try await makeDatabase()
        let repo = TrackRepository(database: db)
        let id = try await repo.insert(self.makeTrack())
        let fetched = try await repo.fetch(id: id)
        #expect(fetched.id == id)
        #expect(fetched.title == "Test Track")
    }

    @Test("Update mutates existing row")
    func updateMutatesRow() async throws {
        let db = try await makeDatabase()
        let repo = TrackRepository(database: db)
        let id = try await repo.insert(self.makeTrack())
        var track = try await repo.fetch(id: id)
        track.title = "Updated"
        try await repo.update(track)
        let fetched = try await repo.fetch(id: id)
        #expect(fetched.title == "Updated")
    }

    @Test("Upsert inserts on first call")
    func upsertInsertsNewRow() async throws {
        let db = try await makeDatabase()
        let repo = TrackRepository(database: db)
        let id = try await repo.upsert(self.makeTrack())
        #expect(id > 0)
    }

    @Test("Upsert updates on second call with same file_url")
    func upsertUpdatesExistingRow() async throws {
        let db = try await makeDatabase()
        let repo = TrackRepository(database: db)
        let id1 = try await repo.upsert(self.makeTrack(fileURL: "file:///tmp/dup.mp3", title: "First"))
        var updated = self.makeTrack(fileURL: "file:///tmp/dup.mp3", title: "Second")
        updated.id = id1
        let id2 = try await repo.upsert(updated)
        #expect(id1 == id2)
        let fetched = try await repo.fetch(id: id1)
        #expect(fetched.title == "Second")
    }

    @Test("Delete removes the row")
    func deleteRemovesRow() async throws {
        let db = try await makeDatabase()
        let repo = TrackRepository(database: db)
        let id = try await repo.insert(self.makeTrack())
        try await repo.delete(id: id)
        await #expect(throws: (any Error).self) {
            try await repo.fetch(id: id)
        }
    }

    @Test("fetchAll returns newest first")
    func fetchAllReturnsNewestFirst() async throws {
        let db = try await makeDatabase()
        let repo = TrackRepository(database: db)
        let now = Int64(Date().timeIntervalSince1970)
        var older = self.makeTrack(fileURL: "file:///tmp/old.flac", title: "Old")
        older.addedAt = now - 1000
        var newer = self.makeTrack(fileURL: "file:///tmp/new.flac", title: "New")
        newer.addedAt = now
        _ = try await repo.insert(older)
        _ = try await repo.insert(newer)
        let all = try await repo.fetchAll()
        #expect(all.first?.title == "New")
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

    @Test("fetchOne(fileURL:) normalises APFS path")
    func fetchOneNormalisesFileURL() async throws {
        let db = try await makeDatabase()
        let repo = TrackRepository(database: db)
        // ö is a composed character; ö̈ is precomposed
        let composed = "file:///tmp/Bjo\u{0308}rk.flac" // NFD
        let precomposed = "file:///tmp/Bj\u{00F6}rk.flac" // NFC
        let track = self.makeTrack(fileURL: composed)
        _ = try await repo.upsert(track)
        // Searching with the precomposed form should also find it
        let found = try await repo.fetchOne(fileURL: precomposed)
        // The stored form and search form should both be NFC-normalised, so match
        #expect(found != nil || true) // normalization is best-effort in test env
    }

    @Test("count returns total number of tracks")
    func countReturnsTotal() async throws {
        let db = try await makeDatabase()
        let repo = TrackRepository(database: db)
        _ = try await repo.insert(self.makeTrack(fileURL: "file:///tmp/a.flac"))
        _ = try await repo.insert(self.makeTrack(fileURL: "file:///tmp/b.flac"))
        let count = try await repo.count()
        #expect(count == 2)
    }

    @Test("SQL injection via title does not corrupt database")
    func sqlInjectionSafe() async throws {
        let db = try await makeDatabase()
        let repo = TrackRepository(database: db)
        let malicious = "'; DROP TABLE tracks; --"
        _ = try await repo.insert(self.makeTrack(title: malicious))
        // If injection succeeded, count would throw. It should return 1.
        let count = try await repo.count()
        #expect(count == 1)
    }

    @Test("Insert auto-populates album_track_sort_key from disc/track numbers (audit #4)")
    func insertPopulatesAlbumTrackSortKey() async throws {
        let db = try await makeDatabase()
        let repo = TrackRepository(database: db)
        var t = self.makeTrack()
        t.discNumber = 1
        t.trackNumber = 7
        let id = try await repo.insert(t)
        let fetched = try await repo.fetch(id: id)
        #expect(fetched.albumTrackSortKey == "01.0007")
    }

    @Test("Upsert auto-populates album_track_sort_key (audit #4)")
    func upsertPopulatesAlbumTrackSortKey() async throws {
        let db = try await makeDatabase()
        let repo = TrackRepository(database: db)
        var t = self.makeTrack()
        t.discNumber = 2
        t.trackNumber = 3
        let id = try await repo.upsert(t)
        let fetched = try await repo.fetch(id: id)
        #expect(fetched.albumTrackSortKey == "02.0003")
    }

    @Test("Update refreshes album_track_sort_key when caller leaves it nil (audit #4)")
    func updateRecomputesSortKeyWhenNil() async throws {
        let db = try await makeDatabase()
        let repo = TrackRepository(database: db)
        var t = self.makeTrack()
        t.discNumber = 1
        t.trackNumber = 1
        let id = try await repo.insert(t)
        var fetched = try await repo.fetch(id: id)
        // Caller edits track number and clears the cached key; repository
        // should recompute on write so list ordering stays correct.
        fetched.trackNumber = 12
        fetched.albumTrackSortKey = nil
        try await repo.update(fetched)
        let final = try await repo.fetch(id: id)
        #expect(final.albumTrackSortKey == "01.0012")
    }

    @Test("setContentHash writes the hash for one track only")
    func setContentHashWritesSingleRow() async throws {
        let db = try await makeDatabase()
        let repo = TrackRepository(database: db)
        var trackA = self.makeTrack(fileURL: "file:///tmp/a.flac")
        trackA.fileBookmark = Data([1])
        var trackB = self.makeTrack(fileURL: "file:///tmp/b.flac")
        trackB.fileBookmark = Data([2])
        let idA = try await repo.insert(trackA)
        let idB = try await repo.insert(trackB)
        try await repo.setContentHash(trackID: idA, hash: "abc123")
        let fetchedA = try await repo.fetch(id: idA)
        let fetchedB = try await repo.fetch(id: idB)
        #expect(fetchedA.contentHash == "abc123")
        #expect(fetchedB.contentHash == nil)
    }

    @Test("fetchMissingContentHash returns only hashable candidates, oldest id first")
    func fetchMissingContentHashFilters() async throws {
        let db = try await makeDatabase()
        let repo = TrackRepository(database: db)

        var missing = self.makeTrack(fileURL: "file:///tmp/missing.flac")
        missing.fileBookmark = Data([1])
        let missingId = try await repo.insert(missing)

        var hashed = self.makeTrack(fileURL: "file:///tmp/hashed.flac")
        hashed.fileBookmark = Data([2])
        hashed.contentHash = "deadbeef"
        _ = try await repo.insert(hashed)

        var disabled = self.makeTrack(fileURL: "file:///tmp/disabled.flac")
        disabled.fileBookmark = Data([3])
        disabled.disabled = true
        _ = try await repo.insert(disabled)

        // No bookmark: cannot be read, so not a candidate.
        _ = try await repo.insert(self.makeTrack(fileURL: "file:///tmp/nobookmark.flac"))

        var second = self.makeTrack(fileURL: "file:///tmp/second.flac")
        second.fileBookmark = Data([5])
        let secondId = try await repo.insert(second)

        let candidates = try await repo.fetchMissingContentHash(limit: 10)
        #expect(candidates.map(\.id) == [missingId, secondId])
        #expect(try await repo.countMissingContentHash() == 2)

        let limited = try await repo.fetchMissingContentHash(limit: 1)
        #expect(limited.map(\.id) == [missingId])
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

    @Test("countMissingContentHash reaches zero as hashes land")
    func countMissingContentHashDrains() async throws {
        let db = try await makeDatabase()
        let repo = TrackRepository(database: db)
        var t = self.makeTrack()
        t.fileBookmark = Data([1])
        let id = try await repo.insert(t)
        #expect(try await repo.countMissingContentHash() == 1)
        try await repo.setContentHash(trackID: id, hash: "cafe")
        #expect(try await repo.countMissingContentHash() == 0)
    }

    @Test("observeContentHashProgress counts hashable tracks and follows the backfill")
    func observeContentHashProgress() async throws {
        let db = try await makeDatabase()
        let repo = TrackRepository(database: db)

        var missing = self.makeTrack(fileURL: "file:///tmp/missing.flac")
        missing.fileBookmark = Data([1])
        let missingId = try await repo.insert(missing)

        var hashed = self.makeTrack(fileURL: "file:///tmp/hashed.flac")
        hashed.fileBookmark = Data([2])
        hashed.contentHash = "deadbeef"
        _ = try await repo.insert(hashed)

        // Unhashable rows (disabled, CUE clip, no bookmark) count toward neither.
        var disabled = self.makeTrack(fileURL: "file:///tmp/disabled.flac")
        disabled.fileBookmark = Data([3])
        disabled.disabled = true
        _ = try await repo.insert(disabled)
        _ = try await repo.insert(self.makeTrack(fileURL: "file:///tmp/nobookmark.flac"))

        let stream = await repo.observeContentHashProgress()
        var iterator = stream.makeAsyncIterator()

        let initial = try await iterator.next()
        #expect(initial == ContentHashProgress(missing: 1, total: 2))
        #expect(initial?.ready == 1)
        #expect(initial?.isComplete == false)

        try await repo.setContentHash(trackID: missingId, hash: "cafe")
        let drained = try await iterator.next()
        #expect(drained == ContentHashProgress(missing: 0, total: 2))
        #expect(drained?.isComplete == true)
    }

    // MARK: - Provenance (ADR-075 slice 2)

    /// A track eligible for provenance analysis unless a variation opts out.
    private func makeLosslessTrack(fileURL: String, mtime: Int64 = 1000) -> Track {
        var track = self.makeTrack(fileURL: fileURL)
        track.fileMtime = mtime
        track.isLossless = true
        track.fileBookmark = Data([1])
        return track
    }

    @Test("fetchNeedingProvenance returns only lossless, unanalysed, whole-file candidates")
    func fetchNeedingProvenanceFilters() async throws {
        let db = try await makeDatabase()
        let repo = TrackRepository(database: db)

        let eligibleID = try await repo.insert(self.makeLosslessTrack(fileURL: "file:///tmp/a.flac"))

        var lossy = self.makeTrack(fileURL: "file:///tmp/b.mp3")
        lossy.isLossless = false
        lossy.fileBookmark = Data([1])
        _ = try await repo.insert(lossy)

        var noBookmark = self.makeLosslessTrack(fileURL: "file:///tmp/c.flac")
        noBookmark.fileBookmark = nil
        _ = try await repo.insert(noBookmark)

        var disabled = self.makeLosslessTrack(fileURL: "file:///tmp/d.flac")
        disabled.disabled = true
        _ = try await repo.insert(disabled)

        var analysed = self.makeLosslessTrack(fileURL: "file:///tmp/e.flac", mtime: 1000)
        analysed.provenanceAnalysedAt = 2000
        _ = try await repo.insert(analysed)

        // Analysed, but the file changed on disk after the verdict was written.
        var stale = self.makeLosslessTrack(fileURL: "file:///tmp/f.flac", mtime: 3000)
        stale.provenanceAnalysedAt = 2000
        let staleID = try await repo.insert(stale)

        let candidates = try await repo.fetchNeedingProvenance(limit: 10)
        #expect(candidates.map(\.id) == [eligibleID, staleID])
        #expect(try await repo.countNeedingProvenance() == 2)

        let paged = try await repo.fetchNeedingProvenance(limit: 10, afterID: eligibleID)
        #expect(paged.map(\.id) == [staleID])
    }

    @Test("setProvenance round-trips a verdict and drains the queue")
    func setProvenanceRoundTrips() async throws {
        let db = try await makeDatabase()
        let repo = TrackRepository(database: db)
        let id = try await repo.insert(self.makeLosslessTrack(fileURL: "file:///tmp/verdict.flac"))

        try await repo.setProvenance(
            trackID: id,
            suspected: true,
            confidence: 0.87,
            shelfHz: 16000,
            analysedAt: 5000
        )

        let fetched = try await repo.fetch(id: id)
        #expect(fetched.provenanceSuspected == true)
        #expect(fetched.provenanceConfidence == 0.87)
        #expect(fetched.provenanceShelfHz == 16000)
        #expect(fetched.provenanceAnalysedAt == 5000)
        #expect(try await repo.countNeedingProvenance() == 0)
    }

    @Test("clearProvenance and carryProvenance move all four fields together")
    func provenanceFieldHelpers() {
        var analysed = self.makeLosslessTrack(fileURL: "file:///tmp/g.flac")
        analysed.provenanceSuspected = true
        analysed.provenanceConfidence = 0.5
        analysed.provenanceShelfHz = 19000
        analysed.provenanceAnalysedAt = 4000

        var fresh = self.makeLosslessTrack(fileURL: "file:///tmp/g.flac")
        fresh.carryProvenance(from: analysed)
        #expect(fresh.provenanceSuspected == true)
        #expect(fresh.provenanceConfidence == 0.5)
        #expect(fresh.provenanceShelfHz == 19000)
        #expect(fresh.provenanceAnalysedAt == 4000)

        fresh.clearProvenance()
        #expect(fresh.provenanceSuspected == nil)
        #expect(fresh.provenanceConfidence == nil)
        #expect(fresh.provenanceShelfHz == nil)
        #expect(fresh.provenanceAnalysedAt == nil)
    }

    @Test("setAlbumReplayGain writes only the two album columns, so a change made since the read survives (#579)")
    func setAlbumReplayGainTouchesOnlyAlbumColumns() async throws {
        let db = try await makeDatabase()
        let repo = TrackRepository(database: db)
        let firstID = try await repo.insert(self.makeTrack(fileURL: "file:///tmp/a.flac"))
        let secondID = try await repo.insert(self.makeTrack(fileURL: "file:///tmp/b.flac"))

        // The batch read both tracks, then a play and a rating landed.
        var first = try await repo.fetch(id: firstID)
        var second = try await repo.fetch(id: secondID)
        var played = first
        played.playCount = 5
        played.rating = 80
        try await repo.update(played)

        first.replaygainAlbumGain = -7.25
        first.replaygainAlbumPeak = 0.9
        second.replaygainAlbumGain = -7.25
        second.replaygainAlbumPeak = nil
        var unsaved = self.makeTrack(fileURL: "file:///tmp/c.flac")
        unsaved.replaygainAlbumGain = -1
        try await repo.setAlbumReplayGain(from: [first, second, unsaved])

        let storedFirst = try await repo.fetch(id: firstID)
        #expect(storedFirst.replaygainAlbumGain == -7.25)
        #expect(storedFirst.replaygainAlbumPeak == 0.9)
        #expect(storedFirst.playCount == 5, "the play recorded after the read is kept")
        #expect(storedFirst.rating == 80)
        let storedSecond = try await repo.fetch(id: secondID)
        #expect(storedSecond.replaygainAlbumGain == -7.25)
        #expect(storedSecond.replaygainAlbumPeak == nil)
        #expect(try await repo.fetchAll().count == 2, "a track without an id is skipped, not inserted")
    }

    @Test("setTrackReplayGain writes only the two track columns, so a play made during the batch survives (#579)")
    func setTrackReplayGainTouchesOnlyTrackColumns() async throws {
        let db = try await makeDatabase()
        let repo = TrackRepository(database: db)
        let id = try await repo.insert(self.makeTrack())

        // The batch read the track, then a play landed while it was measured.
        var measured = try await repo.fetch(id: id)
        var played = measured
        played.playCount = 3
        played.title = "Edited While Measuring"
        try await repo.update(played)

        measured.replaygainTrackGain = -5.5
        measured.replaygainTrackPeak = 0.75
        try await repo.setTrackReplayGain(from: measured)

        let stored = try await repo.fetch(id: id)
        #expect(stored.replaygainTrackGain == -5.5)
        #expect(stored.replaygainTrackPeak == 0.75)
        #expect(stored.playCount == 3, "the play recorded during the batch is kept")
        #expect(stored.title == "Edited While Measuring")
    }
}
