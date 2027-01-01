import AudioEngine
import Foundation
import Persistence
import Testing
@testable import Playback

@Suite("QueuePlayer shuffle paths")
struct QueuePlayerShufflePathTests {
    private func makeFormat() -> AudioSourceFormat {
        AudioSourceFormat(
            sampleRate: 44100,
            bitDepth: 16,
            channelCount: 2,
            isInterleaved: false,
            codec: "flac"
        )
    }

    private func makeItem(trackID: Int64, excluded: Bool = false) -> QueueItem {
        QueueItem(
            trackID: trackID,
            bookmark: nil,
            fileURL: "/tmp/\(trackID).flac",
            duration: 60,
            sourceFormat: self.makeFormat(),
            excludedFromShuffle: excluded
        )
    }

    @Test("playAlbum shuffle preserves the album as source order when turned off")
    func playAlbumShuffleSourceOrder() async throws {
        let db = try await Database(location: .inMemory)
        let player = QueuePlayer(engine: AudioEngine(), database: db)
        await player.waitUntilActivated()

        let artist = try await ArtistRepository(database: db).findOrCreate(name: "Artist")
        let artistID = try #require(artist.id)
        let album = try await AlbumRepository(database: db).findOrCreate(
            title: "Album",
            albumArtistID: artistID
        )
        let albumID = try #require(album.id)
        let trackRepo = TrackRepository(database: db)
        var ids: [Int64] = []
        for number in 1 ... 4 {
            let track = Track(
                fileURL: "file:///tmp/album-\(number).flac",
                fileSize: 1,
                fileMtime: 1,
                fileFormat: "flac",
                duration: 60,
                title: "Track \(number)",
                artistID: artistID,
                albumID: albumID,
                trackNumber: number,
                excludedFromShuffle: number == 3,
                addedAt: 1,
                updatedAt: 1
            )
            try await ids.append(trackRepo.insert(track))
        }

        try? await player.playAlbum(albumID, shuffle: true)
        let shuffled = await player.queue.items
        #expect(shuffled.count == 3)
        #expect(!shuffled.contains { $0.trackID == ids[2] })
        let state = await player.queue.shuffleState
        if case .on = state {} else {
            Issue.record("expected shuffle on, got \(state)")
        }

        await player.setShuffle(false)
        let restored = await player.queue.items
        #expect(restored.map(\.trackID) == ids)
    }

    @Test("playArtist shuffle preserves the artist album order as source order")
    func playArtistShuffleSourceOrder() async throws {
        let db = try await Database(location: .inMemory)
        let player = QueuePlayer(engine: AudioEngine(), database: db)
        await player.waitUntilActivated()

        let artist = try await ArtistRepository(database: db).findOrCreate(name: "Artist")
        let artistID = try #require(artist.id)
        let album = try await AlbumRepository(database: db).findOrCreate(
            title: "Album",
            albumArtistID: artistID
        )
        let albumID = try #require(album.id)
        let trackRepo = TrackRepository(database: db)
        var ids: [Int64] = []
        for number in 1 ... 3 {
            let track = Track(
                fileURL: "file:///tmp/artist-\(number).flac",
                fileSize: 1,
                fileMtime: 1,
                fileFormat: "flac",
                duration: 60,
                title: "Track \(number)",
                artistID: artistID,
                albumID: albumID,
                trackNumber: number,
                addedAt: 1,
                updatedAt: 1
            )
            try await ids.append(trackRepo.insert(track))
        }

        try? await player.playArtist(artistID, shuffle: true)
        let shuffled = await player.queue.items
        #expect(shuffled.count == 3)
        let state = await player.queue.shuffleState
        if case .on = state {} else {
            Issue.record("expected shuffle on, got \(state)")
        }

        await player.setShuffle(false)
        let restored = await player.queue.items
        #expect(restored.map(\.trackID) == ids)
    }

    @Test("play(items:shuffle:true) keeps a chosen excluded track and drops other excluded tracks")
    func playItemsExcludedChosen() async throws {
        let db = try await Database(location: .inMemory)
        let player = QueuePlayer(engine: AudioEngine(), database: db)
        await player.waitUntilActivated()
        let items = [
            self.makeItem(trackID: 1),
            self.makeItem(trackID: 2, excluded: true),
            self.makeItem(trackID: 3, excluded: true),
            self.makeItem(trackID: 4),
        ]

        try? await player.play(items: items, startingAt: 1, shuffle: true)
        let queued = await player.queue.items
        #expect(queued.first?.trackID == 2)
        #expect(Set(queued.map(\.trackID)) == Set([1, 2, 4]))

        await player.setShuffle(false)
        let restored = await player.queue.items
        #expect(restored.map(\.trackID) == [1, 2, 3, 4])
    }
}
