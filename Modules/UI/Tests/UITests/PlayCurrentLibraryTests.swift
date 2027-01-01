import Foundation
import Persistence
import Testing
@testable import UI

@Suite("Play current library")
@MainActor
struct PlayCurrentLibraryTests {
    @Test("Play from Genres or Composers still loads the library into the shared track list")
    func playFromGenreOrComposerLoadsTracks() async throws {
        for destination in [SidebarDestination.genres, .composers] {
            let db = try await Database(location: .inMemory)
            _ = try await TrackRepository(database: db).upsert(Track(
                fileURL: "file:///tmp/play-current.flac",
                fileSize: 1,
                fileMtime: 0,
                fileFormat: "flac",
                duration: 60,
                title: "Track",
                addedAt: 0,
                updatedAt: 0
            ))
            let vm = LibraryViewModel(database: db, engine: MockTransport())
            await vm.selectDestination(destination)
            #expect(vm.tracks.rows.isEmpty)

            await vm.playCurrentLibrary()

            #expect(vm.tracks.rows.count == 1)
        }
    }
}
