import Foundation
import Observability
import Persistence

// MARK: - LibraryViewModel + Navigation

extension LibraryViewModel {
    func loadDestination(_ destination: SidebarDestination) async {
        let query = self.searchQuery.trimmingCharacters(in: .whitespaces)
        switch destination {
        case .songs:
            await self.loadSongsDestination(query: query)

        case .albums:
            await self.loadAlbumsDestination(query: query)

        case .artists:
            await self.loadArtistsDestination(query: query)

        case .genres, .composers:
            // GenresView and ComposersView query TrackRepository / AlbumRepository
            // directly and never read `library.tracks`; avoid loading the entire
            // library into `TracksViewModel`.
            break

        case .recentlyAdded:
            await self.loadSmartFolder { try await $0.recentlyAdded() }

        case .recentlyPlayed:
            await self.loadSmartFolder { try await $0.recentlyPlayed() }

        case .mostPlayed:
            await self.loadSmartFolder { try await $0.mostPlayed() }

        case let .artist(id):
            await self.artists.load()
            await self.tracks.load(artistID: id)
            await self.albums.load(albumArtistID: id)

        case let .album(id):
            await self.tracks.load(albumID: id)

        case let .genre(genre):
            await self.tracks.load(genre: genre)

        case let .composer(c):
            await self.tracks.load(composer: c)

        case .playlist, .folder, .smartPlaylist, .upNext, .radio, .history:
            break // each destination manages its own loading

        case let .search(searchQuery):
            self.searchQuery = searchQuery
            let trimmed = searchQuery.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                await self.tracks.load()
            } else {
                await self.tracks.search(query: trimmed)
            }

        case .subsonicRoot, .subsonicSongs, .subsonicAlbums, .subsonicArtists, .subsonicGenres,
             .subsonicPlaylists, .subsonicPlaylist, .subsonicStarred,
             .subsonicRandom, .subsonicRecentlyAdded, .subsonicMostPlayed,
             .subsonicInternetRadio, .subsonicPodcasts, .subsonicBookmarks,
             .subsonicArtist, .subsonicAlbum,
             .jellyfinRoot, .jellyfinSongs, .jellyfinAlbums, .jellyfinArtists, .jellyfinGenres,
             .jellyfinPlaylists, .jellyfinStarred, .jellyfinRandom, .jellyfinRecentlyAdded,
             .jellyfinMostPlayed, .jellyfinPlaylist, .jellyfinArtist, .jellyfinAlbum:
            // Per-server Subsonic and Jellyfin (ADR-097) destinations manage their
            // own loading via dedicated view models. Nothing to fan out here.
            break

        case .podcasts, .podcastDownloads:
            // The Downloaded list observes its own rows while it is on screen;
            // it needs the shows (titles, play targets) and the rail from here.
            await self.podcasts.loadSubscribed()

        case let .podcastShow(id):
            await self.podcasts.loadShow(id)
        }
    }

    /// The structural parent of a drill-down destination (#378): where Esc
    /// backs out to. Nil for section roots and for destinations whose parent
    /// cannot be derived from the destination alone (playlist folders nest,
    /// so their parent lives in the sidebar tree, not the destination).
    nonisolated static func parentDestination(of destination: SidebarDestination) -> SidebarDestination? {
        switch destination {
        case .artist:
            .artists

        case .album:
            .albums

        case .genre:
            .genres

        case .composer:
            .composers

        case .podcastShow:
            .podcasts

        case let .subsonicArtist(server, _):
            .subsonicArtists(server)

        case let .subsonicAlbum(server, _):
            .subsonicAlbums(server)

        case let .subsonicPlaylist(server, _):
            .subsonicPlaylists(server)

        case let .jellyfinArtist(server, _):
            .jellyfinArtists(server)

        case let .jellyfinAlbum(server, _):
            .jellyfinAlbums(server)

        case let .jellyfinPlaylist(server, _):
            .jellyfinPlaylists(server)

        default:
            nil
        }
    }

    /// Whether `candidate` is a view the user plausibly opened `destination`
    /// from: the containers a drill-down legitimately belongs to. An album's
    /// containers include any artist, genre, or composer page as well as the
    /// Albums root and Recently Added; the Subsonic drill-downs require the same
    /// server. Esc follows history only when it passes this check, so an
    /// implausible previous entry (Podcasts behind an album, say) can never make
    /// Esc teleport across sidebar sections.
    nonisolated static func isPlausibleContainer(
        _ candidate: SidebarDestination,
        of destination: SidebarDestination
    ) -> Bool {
        switch destination {
        case .album:
            self.isAlbumContainer(candidate)

        case .artist:
            candidate == .artists

        case .genre:
            candidate == .genres

        case .composer:
            candidate == .composers

        case .podcastShow:
            // Go to Show from the Downloaded list backs out to that list.
            candidate == .podcasts || candidate == .podcastDownloads

        case let .subsonicAlbum(server, _):
            self.isSubsonicAlbumContainer(candidate, server: server)

        case let .subsonicArtist(server, _):
            candidate == .subsonicArtists(server)

        case let .subsonicPlaylist(server, _):
            candidate == .subsonicPlaylists(server)

        case let .jellyfinAlbum(server, _):
            self.isJellyfinAlbumContainer(candidate, server: server)

        case let .jellyfinArtist(server, _):
            candidate == .jellyfinArtists(server)

        case let .jellyfinPlaylist(server, _):
            candidate == .jellyfinPlaylists(server)

        default:
            false
        }
    }

    /// The containers a Jellyfin album is opened from: the Albums list, an artist
    /// page, or the Recently Added grid, on the same server.
    private nonisolated static func isJellyfinAlbumContainer(
        _ candidate: SidebarDestination,
        server: UUID
    ) -> Bool {
        switch candidate {
        case .jellyfinAlbums(server), .jellyfinArtist(server, _), .jellyfinRecentlyAdded(server):
            true

        default:
            false
        }
    }

    private nonisolated static func isAlbumContainer(_ candidate: SidebarDestination) -> Bool {
        switch candidate {
        case .albums, .artist, .genre, .composer, .recentlyAdded:
            true

        default:
            false
        }
    }

    private nonisolated static func isSubsonicAlbumContainer(
        _ candidate: SidebarDestination,
        server: UUID
    ) -> Bool {
        switch candidate {
        case .subsonicAlbums(server), .subsonicArtist(server, _):
            true

        default:
            false
        }
    }

    /// Esc drill-out (#378): prefers the history entry the user came from
    /// when it is a plausible container of the current drill-down (an album
    /// opened from its artist returns to that artist, popping history so
    /// mouse-forward still returns to the album), and falls back to the
    /// structural parent otherwise. At a section root with an active search,
    /// Esc clears the filter instead — the field's own Esc handling only
    /// works while it has focus, and a filter you can't dismiss reads as
    /// broken. Returns false only when there is nothing left to peel, so the
    /// caller can pass the event through.
    @discardableResult
    public func drillOutToParent() -> Bool {
        let current = self.selectedDestination
        if let previous = self.lastHistoryEntry, Self.isPlausibleContainer(previous, of: current) {
            Task { await self.goBack() }
            return true
        }
        if let parent = Self.parentDestination(of: current) {
            Task { await self.selectDestination(parent) }
            return true
        }
        // History filters on its own query, so Esc there clears that one and
        // leaves the library query alone (ADR-094).
        if current == .history {
            guard !self.history.query.isEmpty else { return false }
            self.history.clearQuery()
            return true
        }
        guard !self.searchQuery.isEmpty else { return false }
        self.searchQuery = ""
        return true
    }

    /// Jumps to a track's album, then selects and scrolls to the track: the
    /// Library Summary's reveal path, so an offender row lands the user on
    /// the exact song, not just its album. Selection survives the detail
    /// view's own reload because loads never touch `tracks.selection`.
    public func revealTrack(_ trackID: Int64, inAlbum albumID: Int64) async {
        await self.selectDestination(.album(albumID))
        self.tracks.selection = [trackID]
        self.tracks.requestScroll(to: trackID)
    }

    // MARK: - Destination helpers

    private func loadSongsDestination(query: String) async {
        if query.isEmpty {
            await self.tracks.load()
        } else {
            await self.tracks.search(query: query)
        }
    }

    private func loadAlbumsDestination(query: String) async {
        if query.isEmpty {
            await self.albums.load()
        } else {
            await self.albums.search(query: query)
        }
    }

    private func loadArtistsDestination(query: String) async {
        if query.isEmpty {
            await self.artists.load()
        } else {
            await self.artists.search(query: query)
        }
    }

    private func loadSmartFolder(_ fetch: (TrackRepository) async throws -> [Track]) async {
        let trackRepo = TrackRepository(database: database)
        let result: [Track]
        do {
            result = try await fetch(trackRepo)
        } catch {
            // An empty smart folder and one whose query failed look the same on
            // screen, so the difference has to reach the log (#491).
            self.log.warning("library.smartFolder.failed", ["error": String(reflecting: error)])
            result = []
        }
        self.tracks.setTracks(result)
    }
}
