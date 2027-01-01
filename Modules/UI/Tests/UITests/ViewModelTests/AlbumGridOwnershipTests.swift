import Foundation
import Persistence
import Testing
@testable import UI

// MARK: - AlbumGridOwnershipTests

/// Regression checks for #750: Recently Added and the collection grids must use
/// album view models owned by `LibraryViewModel`, so their saved scroll offsets
/// survive `ContentPane` switching to `AlbumDetailView` and back.
@Suite("Album grid ownership")
@MainActor
struct AlbumGridOwnershipTests {
    private func makeVM() async throws -> LibraryViewModel {
        let db = try await Database(location: .inMemory)
        return LibraryViewModel(database: db, engine: MockTransport())
    }

    @Test("Each grid has its own library-owned view model")
    func gridModelsAreDistinct() async throws {
        let vm = try await self.makeVM()
        #expect(vm.recentlyAddedAlbums !== vm.albums)
        #expect(vm.genreAlbums !== vm.albums)
        #expect(vm.composerAlbums !== vm.albums)
        #expect(vm.genreAlbums !== vm.composerAlbums)
    }

    @Test("Saved grid scroll offsets survive album navigation and back")
    func gridScrollOffsetsSurviveNavigation() async throws {
        let vm = try await self.makeVM()
        vm.recentlyAddedAlbums.gridScrollOffset = 420
        vm.genreAlbums.gridScrollOffset = 310
        vm.composerAlbums.gridScrollOffset = 220

        await vm.selectDestination(.recentlyAdded)
        await vm.selectDestination(.album(7))
        #expect(vm.recentlyAddedAlbums.gridScrollOffset == 420)
        await vm.goBack()
        #expect(vm.selectedDestination == .recentlyAdded)
        #expect(vm.recentlyAddedAlbums.gridScrollOffset == 420)

        await vm.selectDestination(.genre("Ambient"))
        await vm.selectDestination(.album(8))
        await vm.goBack()
        #expect(vm.selectedDestination == .genre("Ambient"))
        #expect(vm.genreAlbums.gridScrollOffset == 310)

        await vm.selectDestination(.composer("Eno"))
        await vm.selectDestination(.album(9))
        await vm.goBack()
        #expect(vm.selectedDestination == .composer("Eno"))
        #expect(vm.composerAlbums.gridScrollOffset == 220)
    }
}
