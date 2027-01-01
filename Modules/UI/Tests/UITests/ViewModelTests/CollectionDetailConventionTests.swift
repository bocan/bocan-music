import Foundation
import Testing

// MARK: - CollectionDetailConventionTests

/// Source-convention checks for the genre/composer destination Songs / Albums
/// switch (ADR-074). These wire-ups can't be exercised host-less.
@Suite("Collection detail (Songs/Albums) conventions")
struct CollectionDetailConventionTests {
    private func uiSource(_ relativePath: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // ViewModelTests/
            .deletingLastPathComponent() // UITests/
            .deletingLastPathComponent() // Tests/
            .deletingLastPathComponent() // Modules/UI/
            .appendingPathComponent("Sources/UI/\(relativePath)")
        return try String(contentsOf: url, encoding: .utf8)
    }

    @Test("ContentPane reads the per-section detail modes and routes to CollectionDetailView")
    func contentPaneWiring() throws {
        let source = try self.uiSource("AppRoot/ContentPane.swift")
        #expect(source.contains("@AppStorage(\"genres.detailMode\")"))
        #expect(source.contains("@AppStorage(\"composers.detailMode\")"))
        #expect(source.contains("CollectionDetailView(name: genre, kind: .genre"))
        #expect(source.contains("CollectionDetailView(name: c, kind: .composer"))
    }

    @Test("The destination presents the shared Songs / Albums toggle")
    func detailModePicker() throws {
        let source = try self.uiSource("Browse/CollectionDetailView.swift")
        #expect(source.contains("CollectionDetailModeToggle(mode: self.$mode)"))
    }

    @Test("The shared mode toggles render segmented pickers with the right icons")
    func toggleComponentShape() throws {
        let source = try self.uiSource("Components/CollectionModeToggle.swift")
        // List / Grid toggle.
        #expect(source.contains(".pickerStyle(.segmented)"))
        #expect(source.contains("list.bullet") && source.contains("square.grid.2x2"))
        #expect(source.contains("CollectionViewMode.list") && source.contains("CollectionViewMode.grid"))
        // Songs / Albums toggle.
        #expect(source.contains("music.note.list"))
        #expect(source.contains("CollectionDetailMode.songs") && source.contains("CollectionDetailMode.albums"))
    }

    @Test("Albums mode uses a library-owned view model filtered by the collection")
    func albumsModeFilteredLoad() throws {
        let source = try self.uiSource("Browse/CollectionDetailView.swift")
        // Library-owned VM so a filtered load never corrupts the shared Albums grid
        // and its scroll offset survives an album visit (#750).
        #expect(!source.contains("@StateObject"), "the grid VM must outlive the ContentPane switch branch")
        #expect(source.contains("self.library.genreAlbums"))
        #expect(source.contains("self.library.composerAlbums"))
        #expect(source.contains("self.albumsVM.load(genre: self.name)"))
        #expect(source.contains("self.albumsVM.load(composer: self.name)"))
        // Songs mode stays on the shared tracks VM (unchanged behaviour).
        #expect(source.contains("TracksView(vm: self.library.tracks, library: self.library, title: self.name)"))
        let library = try self.uiSource("ViewModels/LibraryViewModel.swift")
        #expect(library.contains("public let genreAlbums: AlbumsViewModel"))
        #expect(library.contains("public let composerAlbums: AlbumsViewModel"))
    }
}
