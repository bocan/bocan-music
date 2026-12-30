import Foundation
import Testing
@testable import UI

// MARK: - GlobalSearchFilterConventionTests

/// Source-convention checks that the toolbar search field filters every
/// browse destination, not just Songs / Albums / Artists (#398): Genres,
/// Composers, Radio, and the Podcasts surfaces filter client-side on a
/// `searchQuery` value passed down from `ContentPane`. The filtering itself
/// cannot be exercised host-less, so these pin the structural wiring.
@Suite("Global search filter source conventions")
struct GlobalSearchFilterConventionTests {
    private func source(_ relativePath: String) throws -> String {
        let url = URL(filePath: #filePath)
            .deletingLastPathComponent() // UITests/
            .deletingLastPathComponent() // Tests/
            .deletingLastPathComponent() // Modules/UI/
            .appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    @Test("ContentPane passes the query into every filtering destination")
    func contentPanePassesQuery() throws {
        let source = try self.source("Sources/UI/AppRoot/ContentPane.swift")
        for call in [
            "GenresView(library: self.vm, searchQuery: self.vm.searchQuery)",
            "ComposersView(library: self.vm, searchQuery: self.vm.searchQuery)",
            " RadioView(library: self.vm, searchQuery: self.vm.searchQuery)",
        ] {
            #expect(source.contains(call), "\(call) must receive the live query")
        }
        // Multi-line calls; the parameter is enough to pin the wiring.
        for view in ["PodcastsHomeView(", "PodcastShowView("] {
            let call = try #require(source.range(of: view))
            #expect(
                source[call.lowerBound...].prefix(220).contains("searchQuery: self.vm.searchQuery"),
                "\(view) must receive the live query"
            )
        }
    }

    @Test("genre and composer listings render the filtered arrays in both modes")
    func genresComposersFilter() throws {
        let genres = try self.source("Sources/UI/Browse/GenresView.swift")
        #expect(genres.contains("List(self.visibleGenres"))
        #expect(genres.contains("models: self.visibleGenres.map"))
        let composers = try self.source("Sources/UI/Browse/ComposersView.swift")
        #expect(composers.contains("List(self.visibleComposers"))
        #expect(composers.contains("models: self.visibleComposers.map"))
    }

    @Test("radio filters stations on name, stream URL, and home page")
    func radioFilter() throws {
        let source = try self.source("Sources/UI/Browse/Radio/RadioView.swift")
        #expect(source.contains("ForEach(self.visibleStations)"))
        #expect(source.contains("station.name.localizedCaseInsensitiveContains(query)"))
        #expect(source.contains("station.streamURL.localizedCaseInsensitiveContains(query)"))
        #expect(source.contains("station.homePageURL?.localizedCaseInsensitiveContains(query)"))
    }

    @Test("podcast grid renders the filtered shows and the episode list honours the query")
    func podcastsFilter() throws {
        let home = try self.source("Sources/UI/Browse/Podcasts/PodcastsHomeView.swift")
        #expect(home.contains("show.title.localizedCaseInsensitiveContains(query)"))
        #expect(home.contains("show.author?.localizedCaseInsensitiveContains(query)"))
        let grid = try self.source("Sources/UI/Browse/Podcasts/PodcastsGridView.swift")
        #expect(grid.contains("ForEach(self.shows"), "the grid must render the filtered shows, not the raw VM array")
        let episodes = try self.source("Sources/UI/Browse/Podcasts/EpisodeList.swift")
        #expect(episodes.contains("global.isEmpty || title.localizedCaseInsensitiveContains(global)"))
    }

    @Test("every filtered listing offers a no-results empty state")
    func noResultsStates() throws {
        for path in [
            "Sources/UI/Browse/GenresView.swift",
            "Sources/UI/Browse/ComposersView.swift",
            "Sources/UI/Browse/Radio/RadioView.swift",
            "Sources/UI/Browse/Podcasts/PodcastsHomeView.swift",
        ] {
            let source = try self.source(path)
            #expect(
                source.contains("L10n.string(\"No Results\")"),
                "\(path) must distinguish a filtered-empty state from a truly empty one"
            )
        }
    }
}

// MARK: - PreSearchScrollAnchorConventionTests

/// Clearing a search in place returns the gallery to where the user was when
/// the search began, instead of the top (#399). Scroll behaviour cannot be
/// exercised host-less, so these pin the structural wiring: the transitions
/// are detected, the anchor is snapshotted and consumed, and filtered reloads
/// never re-apply the drill-in offset.
@Suite("Pre-search scroll anchor source conventions")
struct PreSearchScrollAnchorConventionTests {
    private func source(_ relativePath: String) throws -> String {
        let url = URL(filePath: #filePath)
            .deletingLastPathComponent() // UITests/
            .deletingLastPathComponent() // Tests/
            .deletingLastPathComponent() // Modules/UI/
            .appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    @Test("the albums grid snapshots on search begin and hands back on clear")
    func albumsGridAnchor() throws {
        let source = try self.source("Sources/UI/Browse/AlbumsGridView.swift")
        #expect(source.contains("self.vm.preSearchScrollOffset = Double(self.liveScrollOffset)"))
        #expect(source.contains("self.vm.gridScrollOffset = self.vm.preSearchScrollOffset ?? 0"))
        #expect(
            source.contains(".onChange(of: self.searchQuery)"),
            "the transition hook must watch the query, so Esc, backspace, and the clear button all restore"
        )
    }

    @Test("the albums anchor lives on the view model, surviving drill-in and back")
    func anchorSurvivesRemount() throws {
        let source = try self.source("Sources/UI/ViewModels/AlbumsViewModel.swift")
        #expect(
            source.contains("public var preSearchScrollOffset: Double?"),
            "view @State would be lost when a drill-in unmounts the grid mid-search"
        )
    }

    @Test("the card grid owns the same transition for Artists, Genres, and Composers")
    func cardGridAnchor() throws {
        let grid = try self.source("Sources/UI/Components/CollectionCardGrid.swift")
        #expect(grid.contains("self.preSearchOffset = Double(self.liveScrollOffset)"))
        #expect(grid.contains("self.scrollOffset = anchor"))
        for caller in [
            "Sources/UI/Browse/GenresView.swift",
            "Sources/UI/Browse/ComposersView.swift",
            "Sources/UI/Browse/ArtistsGridContent.swift",
        ] {
            let source = try self.source(caller)
            #expect(
                source.contains("searchQuery: self.searchQuery"),
                "\(caller) must thread the live query into CollectionCardGrid"
            )
        }
    }

    @Test("filtered reloads never re-apply the drill-in scroll offset")
    func filteredReloadsReadFromTop() throws {
        let albums = try self.source("Sources/UI/Browse/AlbumsGridView.swift")
        let albumsGuard = try #require(albums.range(
            of: "guard self.searchQuery.trimmingCharacters(in: .whitespaces).isEmpty else { return }"
        ))
        let albumsRestore = try #require(albums.range(of: "self.restoreScrollOffset()", range: albumsGuard.upperBound ..< albums.endIndex))
        #expect(albumsGuard.upperBound <= albumsRestore.lowerBound)
        let grid = try self.source("Sources/UI/Components/CollectionCardGrid.swift")
        #expect(grid.contains("guard self.trimmedQuery.isEmpty else { return }"))
    }
}
