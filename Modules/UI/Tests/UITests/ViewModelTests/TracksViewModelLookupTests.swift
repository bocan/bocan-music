import Foundation
import Persistence
import Testing
@testable import UI

// MARK: - TracksViewModelLookupTests

@Suite("TracksViewModel lookup freshness")
@MainActor
struct TracksViewModelLookupTests {
    private func makeVM(db: Database) -> TracksViewModel {
        TracksViewModel(
            repository: TrackRepository(database: db),
            artistRepository: ArtistRepository(database: db),
            albumRepository: AlbumRepository(database: db)
        )
    }

    private func makeTrack(
        title: String,
        artistID: Int64?,
        albumID: Int64?
    ) -> Track {
        Track(
            fileURL: "file:///tmp/\(title).flac",
            fileSize: 1024,
            fileMtime: 0,
            fileFormat: "flac",
            duration: 180,
            title: title,
            artistID: artistID,
            albumID: albumID,
            addedAt: 0,
            updatedAt: 0
        )
    }

    @Test("scoped album load refreshes cached title and cover art")
    func scopedAlbumLoadRefreshesLookup() async throws {
        let db = try await Database(location: .inMemory)
        let artistRepo = ArtistRepository(database: db)
        let albumRepo = AlbumRepository(database: db)
        let trackRepo = TrackRepository(database: db)

        let artistID = try await artistRepo.insert(Artist(name: "Artist"))
        let albumID = try await albumRepo.insert(Album(title: "Old Album", albumArtistID: artistID))
        var album = try await albumRepo.fetch(id: albumID)
        _ = try await trackRepo.insert(self.makeTrack(title: "Song", artistID: artistID, albumID: albumID))

        let vm = self.makeVM(db: db)
        await vm.load()
        #expect(vm.rows.first?.albumName == "Old Album")
        #expect(vm.rows.first?.coverArtPath == nil)

        album.title = "New Album"
        album.coverArtPath = "/tmp/new-cover.jpg"
        try await albumRepo.update(album)

        await vm.load(albumID: albumID)
        #expect(vm.rows.first?.albumName == "New Album")
        #expect(vm.rows.first?.coverArtPath == "/tmp/new-cover.jpg")
    }

    @Test("scoped artist load refreshes a renamed artist")
    func scopedArtistLoadRefreshesLookup() async throws {
        let db = try await Database(location: .inMemory)
        let artistRepo = ArtistRepository(database: db)
        let albumRepo = AlbumRepository(database: db)
        let trackRepo = TrackRepository(database: db)

        let artistID = try await artistRepo.insert(Artist(name: "Old Artist"))
        var artist = try await artistRepo.fetch(id: artistID)
        let albumID = try await albumRepo.insert(Album(title: "Album", albumArtistID: artistID))
        _ = try await trackRepo.insert(self.makeTrack(title: "Song", artistID: artistID, albumID: albumID))

        let vm = self.makeVM(db: db)
        await vm.load()
        #expect(vm.rows.first?.artistName == "Old Artist")

        artist.name = "New Artist"
        try await artistRepo.update(artist)

        await vm.load(artistID: artistID)
        #expect(vm.rows.first?.artistName == "New Artist")
    }

    @Test("scoped load fetches IDs added after the cached full load")
    func scopedLoadFetchesNewIDs() async throws {
        let db = try await Database(location: .inMemory)
        let artistRepo = ArtistRepository(database: db)
        let albumRepo = AlbumRepository(database: db)
        let trackRepo = TrackRepository(database: db)

        let firstArtist = try await artistRepo.insert(Artist(name: "Existing"))
        let firstAlbum = try await albumRepo.insert(Album(title: "Existing Album", albumArtistID: firstArtist))
        _ = try await trackRepo.insert(self.makeTrack(title: "Old", artistID: firstArtist, albumID: firstAlbum))

        let vm = self.makeVM(db: db)
        await vm.load()

        let newArtist = try await artistRepo.insert(Artist(name: "Added Artist"))
        let newAlbum = try await albumRepo.insert(Album(title: "Added Album", albumArtistID: newArtist))
        _ = try await trackRepo.insert(self.makeTrack(title: "New", artistID: newArtist, albumID: newAlbum))

        await vm.load(albumID: newAlbum)
        #expect(vm.rows.count == 1)
        #expect(vm.rows.first?.artistName == "Added Artist")
        #expect(vm.rows.first?.albumName == "Added Album")
    }
}
