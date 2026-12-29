import Foundation
import Observability
import Observation
import Persistence

// MARK: - TracksViewModel

/// Manages the sorted, filtered list of tracks shown in `TracksView`.
///
/// Owned by `LibraryViewModel` and injected into `TracksView`. All mutation
/// happens on `@MainActor`.
///
/// ## Sorting
///
/// Sort state has a single source of truth: `sortOrder`, an array of
/// `KeyPathComparator<TrackRow>`. When it changes (column-header click or
/// programmatic `setSort`), `rows` is resorted in place; nothing else re-sorts
/// the array behind the Table's back.
@Observable
@MainActor
public final class TracksViewModel {
    // MARK: - State

    /// Decorated, already-sorted rows rendered by `Table`.
    public private(set) var rows: [TrackRow] = [] {
        didSet { self.rowsVersion &+= 1 }
    }

    /// Moves on every write to `rows`, in-place ones included, via `didSet` so no
    /// path can forget it; `TrackTable` skips its per-row walks while it holds (#450).
    public private(set) var rowsVersion = 0
    /// Moves once per `removeRows` that took rows out; the artist page reloads its albums on it.
    public private(set) var removalVersion = 0
    /// `true` while a load or search is in flight.
    public private(set) var isLoading = false
    /// The currently selected track IDs.
    public var selection: Set<Track.ID> = []

    /// Full stack of active comparators. Owned by `TracksView` as `@State` and
    /// pushed in via `applySort(_:)`; keeping the Table's binding writes out of
    /// the observation path prevents a SwiftUI-reentrant update cycle that
    /// otherwise pins the CPU and allocates ~1 GB every few seconds.
    public private(set) var sortOrder: [KeyPathComparator<TrackRow>] = TracksViewModel.defaultSortOrder

    /// Free-text filter (operates client-side for in-memory arrays).
    public var filterText = ""

    /// Maps `artistID → artist name` for column display.  Refreshed on every load.
    public private(set) var artistNames: [Int64: String] = [:]

    /// Maps `albumID → album title` for column display.  Refreshed on every load.
    public private(set) var albumNames: [Int64: String] = [:]

    /// Maps `albumID → cover art file-system path` for the art column.  Refreshed on every load.
    private var albumArtPaths: [Int64: String] = [:]

    /// Incremented when a caller wants the table to scroll a row into view;
    /// `TrackTable.updateNSView` reacts with `scrollRowToVisible`. Mutated,
    /// with `scrollTargetTrackID`, by the request functions in
    /// `TracksViewModel+Scrolling.swift`, hence internal(set).
    public internal(set) var scrollRequest = 0

    /// The track a pending scroll request targets; `nil` means now-playing.
    public internal(set) var scrollTargetTrackID: Int64?

    // MARK: - Computed back-compat accessors

    /// The raw tracks in display order, for call sites that don't need the decorated rows.
    public var tracks: [Track] {
        self.rows.map(\.track)
    }

    /// The primary sort column, derived from `sortOrder.first`.  Used
    /// by `LibraryViewModel` when serialising `UIStateV1`.
    public var sortColumn: TrackSortColumn {
        guard let first = sortOrder.first else { return .addedAt }
        return Self.column(for: first) ?? .addedAt
    }

    /// `true` when the primary comparator sorts ascending.
    public var sortAscending: Bool {
        self.sortOrder.first?.order == .forward
    }

    /// `true` while the default sort (Date Added, descending) is active.
    /// The toolbar uses this to dim the "Reset Sort" affordance.
    public var isDefaultSortOrder: Bool {
        self.sortOrder == Self.defaultSortOrder
    }

    // MARK: - Default sort

    /// Default sort: artist → album → track number, matching the natural
    /// disc order a user expects when browsing the library.
    public static let defaultSortOrder: [KeyPathComparator<TrackRow>] = [
        KeyPathComparator(\TrackRow.artistName, comparator: .localizedStandard, order: .forward),
        KeyPathComparator(\TrackRow.albumName, comparator: .localizedStandard, order: .forward),
        KeyPathComparator(\TrackRow.trackNumber, order: .forward),
    ]

    // MARK: - Internal

    private let repository: TrackRepository
    private let artistRepository: ArtistRepository
    private let albumRepository: AlbumRepository
    private var allRows: [TrackRow] = []
    private var hasLoadedNameLookups = false
    private let log = AppLogger.make(.ui)

    // MARK: - Init

    /// Creates a new `TracksViewModel` backed by the given repositories.
    public init(
        repository: TrackRepository,
        artistRepository: ArtistRepository,
        albumRepository: AlbumRepository
    ) {
        self.repository = repository
        self.artistRepository = artistRepository
        self.albumRepository = albumRepository
    }

    // MARK: - Public API

    /// Selects all currently visible rows.
    public func selectAll() {
        self.selection = Set(self.rows.compactMap(\.id))
    }

    /// Clears the selection.
    public func deselectAll() {
        self.selection = []
    }

    /// (Re)loads all tracks from the database and applies current sort/filter.
    public func load() async {
        let endTimer = Telemetry.timer("tracks.load")
        defer { endTimer() }
        self.isLoading = true
        self.log.debug("tracks.load.start", [:])
        do {
            async let fetchedTask = self.repository.fetchAll()
            async let lookupsTask: Void = self.refreshNameLookups()
            let fetched = try await fetchedTask
            await lookupsTask
            self.rebuildAllRows(from: fetched)
            self.applyFilter()
            self.log.debug("tracks.load.end", ["count": fetched.count])
        } catch {
            self.log.error("tracks.load.failed", ["error": String(reflecting: error)])
        }
        self.isLoading = false
    }

    /// Loads a specific album, preserving the database disc/track order.
    public func load(albumID: Int64) async {
        self.isLoading = true
        do {
            let fetched = try await self.repository.fetchAll(albumID: albumID)
            await self.ensureNameLookups(for: fetched)
            self.rebuildAllRows(from: fetched)
            // Preserve the disc/track ordering returned by the database.
            self.rows = TrackRowFastSort.filterRows(self.allRows, matching: self.filterText)
        } catch {
            self.log.error("tracks.load(albumID).failed", ["error": String(reflecting: error)])
        }
        self.isLoading = false
    }

    /// Loads tracks for a specific artist.
    public func load(artistID: Int64) async {
        self.isLoading = true
        do {
            let fetched = try await self.repository.fetchAll(artistID: artistID)
            await self.ensureNameLookups(for: fetched)
            self.rebuildAllRows(from: fetched)
            self.applyFilter()
        } catch {
            self.log.error("tracks.load(artistID).failed", ["error": String(reflecting: error)])
        }
        self.isLoading = false
    }

    /// Loads tracks for a specific genre.
    public func load(genre: String) async {
        self.isLoading = true
        do {
            let fetched = try await self.repository.fetchAll(genre: genre)
            await self.ensureNameLookups(for: fetched)
            self.rebuildAllRows(from: fetched)
            self.applyFilter()
        } catch {
            self.log.error("tracks.load(genre).failed", ["error": String(reflecting: error)])
        }
        self.isLoading = false
    }

    /// Loads tracks for a specific composer.
    public func load(composer: String) async {
        self.isLoading = true
        do {
            let fetched = try await self.repository.fetchAll(composer: composer)
            await self.ensureNameLookups(for: fetched)
            self.rebuildAllRows(from: fetched)
            self.applyFilter()
        } catch {
            self.log.error("tracks.load(composer).failed", ["error": String(reflecting: error)])
        }
        self.isLoading = false
    }

    /// Update the displayed data for specific tracks without reloading the full list.
    ///
    /// Replaces the matching rows in `allRows` and `rows` in-place so the `Table`
    /// keeps its scroll position and selection intact.  Artist/album names are
    /// resolved from the current cached lookup dictionaries — if a name itself
    /// changed it will be corrected on the next full load.
    public func updateRows(for updatedTracks: [Track]) {
        guard !updatedTracks.isEmpty else { return }
        let artists = self.artistNames
        let albums = self.albumNames
        let artPaths = self.albumArtPaths
        let newRowsByID: [Int64: TrackRow] = updatedTracks.reduce(into: [:]) { dict, track in
            guard let id = track.id else { return }
            dict[id] = TrackRow(
                track: track,
                artistName: track.artistID.flatMap { artists[$0] },
                albumName: track.albumID.flatMap { albums[$0] },
                albumCoverArtPath: track.albumID.flatMap { artPaths[$0] }
            )
        }
        // One assignment each, never per matched row (#453; see +RowEdits).
        if let allRows = Self.replacing(self.allRows, with: newRowsByID) {
            self.allRows = allRows
        }
        if let rows = Self.replacing(self.rows, with: newRowsByID) {
            self.rows = rows
        }
    }

    /// Drops the given track ids in place, no database round trip: the reload a
    /// delete used to end in replaced the array and sent the table to the top.
    public func removeRows(ids: Set<Int64>) {
        guard !ids.isEmpty else { return }
        if let allRows = Self.removing(ids, from: self.allRows) {
            self.allRows = allRows
        }
        guard let rows = Self.removing(ids, from: self.rows) else { return }
        self.selection = self.selection.filter { $0.map { !ids.contains($0) } ?? true }
        self.rows = rows
        self.removalVersion &+= 1
    }

    /// Empties the list before a different destination loads into it: the table
    /// stays mounted while rows exist, so a move would show the place just left.
    public func clearRows() {
        guard !self.rows.isEmpty || !self.allRows.isEmpty else { return }
        self.allRows = []
        self.selection = []
        self.rows = []
    }

    /// Sets a pre-fetched track list directly (smart folders / search results).
    /// Pass `preserveOrder: true` when the caller owns the canonical ordering
    /// (e.g. a manual playlist): the list is not re-sorted by the current
    /// comparator, though the text filter still applies.
    public func setTracks(_ items: [Track], preserveOrder: Bool = false) {
        self.rebuildAllRows(from: items)
        if preserveOrder {
            self.rows = TrackRowFastSort.filterRows(self.allRows, matching: self.filterText)
        } else {
            self.applyFilter()
        }
    }

    /// FTS search: replaces the visible list with results matching `query`.
    public func search(query: String) async {
        self.isLoading = true
        do {
            async let resultsTask = self.repository.search(query: query)
            async let lookupsTask: Void = self.refreshNameLookups()
            let results = try await resultsTask
            await lookupsTask
            self.setTracks(results)
        } catch {
            self.log.error("tracks.search.failed", ["error": String(reflecting: error)])
        }
        self.isLoading = false
    }

    /// Maps a `(column, ascending)` pair onto `sortOrder`, so persisted
    /// `UIStateV1` values restore cleanly and existing tests stay green.
    public func setSort(column: TrackSortColumn, ascending: Bool) {
        let order: SortOrder = ascending ? .forward : .reverse
        self.applySort(Self.chain(for: Self.comparator(for: column, order: order)))
    }

    /// The full sort chain for a single comparator: the column itself, then
    /// the tie-breakers behind it (ADR-093 slice 3).
    ///
    /// A restored sort is one column and one direction, which is the whole
    /// truth of what the user chose, but applying it bare would leave every
    /// tie to the sort algorithm until the next header click. Recomposing here
    /// means a relaunch looks like the click that set it. Falls back to the
    /// comparator alone for a column the chain cannot name.
    static func chain(for comparator: KeyPathComparator<TrackRow>) -> [KeyPathComparator<TrackRow>] {
        guard let key = TrackTable.sortKey(for: comparator) else { return [comparator] }
        let descriptor = NSSortDescriptor(key: key, ascending: comparator.order == .forward)
        let composed = TrackSortChain.compose(clicked: descriptor)
            .compactMap { TrackTable.comparator(from: $0) }
        return composed.isEmpty ? [comparator] : composed
    }

    /// Seeds a multi-column sort from an ordered `(column, ascending)` list so
    /// the header arrows reflect the caller's ordering (e.g. a smart playlist's
    /// sort descriptors). No-op when empty, so callers can pass only mappable columns.
    public func setSort(columns: [(column: TrackSortColumn, ascending: Bool)]) {
        guard !columns.isEmpty else { return }
        let order = columns.map { pair in
            Self.comparator(for: pair.column, order: pair.ascending ? .forward : .reverse)
        }
        self.applySort(order)
    }

    /// Reverts to the default (Date Added, descending) sort order.
    public func resetSort() {
        self.applySort(Self.defaultSortOrder)
    }

    /// Clears any active column sort and restores the caller-provided baseline
    /// (a manual playlist's saved order): rows revert to `allRows` with the text
    /// filter still applied, and empty `sortOrder` clears the header arrow.
    public func restoreManualOrder() {
        self.sortOrder = []
        self.rows = TrackRowFastSort.filterRows(self.allRows, matching: self.filterText)
    }

    /// Called by `TracksView` whenever the Table's `@State sortOrder` changes.
    /// Deduplicates identical writes and resorts `rows` in place. Observation
    /// fires only for the `rows` reassignment, never for `sortOrder`, so the
    /// Table's per-frame binding writes cannot trigger a SwiftUI update cycle.
    public func applySort(_ order: [KeyPathComparator<TrackRow>]) {
        guard order != self.sortOrder else { return }
        self.sortOrder = order
        var sorted = self.rows
        TrackRowFastSort.sortRows(&sorted, using: order)
        self.rows = sorted
    }

    // MARK: - Private

    /// Lightweight `artistID -> name` map, recovered to empty on failure so the
    /// artist column blanks rather than the whole table (#491).
    private func fetchArtistNames() async -> (map: [Int64: String], succeeded: Bool) {
        do {
            return (try await self.albumRepository.fetchArtistNameMap(), true)
        } catch {
            self.log.warning("tracks.artistNames.failed", ["error": String(reflecting: error)])
            return ([:], false)
        }
    }

    /// Lightweight album title and cover-art maps without hydrating `Album` rows.
    private func fetchAlbumLookups() async -> (titles: [Int64: String], artPaths: [Int64: String], succeeded: Bool) {
        do {
            let result = try await self.albumRepository.fetchTitleAndCoverArtMap()
            return (result.titles, result.artPaths, true)
        } catch {
            self.log.warning("tracks.albumNames.failed", ["error": String(reflecting: error)])
            return ([:], [:], false)
        }
    }

    private func refreshNameLookups() async {
        async let artistsTask = self.fetchArtistNames()
        async let albumsTask = self.fetchAlbumLookups()
        let artists = await artistsTask
        let albums = await albumsTask
        self.artistNames = artists.map
        self.albumNames = albums.titles
        self.albumArtPaths = albums.artPaths
        self.hasLoadedNameLookups = artists.succeeded && albums.succeeded
    }

    /// Skips full-table artist/album reloads on scoped queries when cached lookups
    /// are already populated, fetching only any missing IDs referenced by `tracks`.
    private func ensureNameLookups(for tracks: [Track]) async {
        guard self.hasLoadedNameLookups else {
            await self.refreshNameLookups()
            return
        }
        var missingArtistIDs = Set<Int64>()
        var missingAlbumIDs = Set<Int64>()
        for track in tracks {
            if let id = track.artistID, self.artistNames[id] == nil {
                missingArtistIDs.insert(id)
            }
            if let id = track.albumID, self.albumNames[id] == nil {
                missingAlbumIDs.insert(id)
            }
        }
        for id in missingArtistIDs {
            do {
                let artist = try await self.artistRepository.fetch(id: id)
                self.artistNames[id] = artist.name
            } catch {
                self.log.warning("tracks.artistNames.failed", ["error": String(reflecting: error)])
            }
        }
        for id in missingAlbumIDs {
            do {
                let album = try await self.albumRepository.fetch(id: id)
                self.albumNames[id] = album.title
                if let path = album.coverArtPath {
                    self.albumArtPaths[id] = path
                }
            } catch {
                self.log.warning("tracks.albumNames.failed", ["error": String(reflecting: error)])
            }
        }
    }

    /// Rebuilds the unfiltered `allRows` backing array from `source`
    /// using the current artist/album name lookups.
    private func rebuildAllRows(from source: [Track]) {
        let artists = self.artistNames
        let albums = self.albumNames
        let artPaths = self.albumArtPaths
        self.allRows = source.map { track in
            TrackRow(
                track: track,
                artistName: track.artistID.flatMap { artists[$0] },
                albumName: track.albumID.flatMap { albums[$0] },
                albumCoverArtPath: track.albumID.flatMap { artPaths[$0] }
            )
        }
    }

    private func applyFilter() {
        var result = TrackRowFastSort.filterRows(self.allRows, matching: self.filterText)
        TrackRowFastSort.sortRows(&result, using: self.sortOrder)
        self.rows = result
    }

    // MARK: - Sort column mapping

    /// Builds the `KeyPathComparator` that matches a persisted
    /// `(column, order)` pair.  Strings use `.localizedStandard` so
    /// "Allman Brothers" sorts before "älfheim" the way users expect.
    private static func comparator(
        for column: TrackSortColumn,
        order: SortOrder
    ) -> KeyPathComparator<TrackRow> {
        switch column {
        case .title:
            KeyPathComparator(\TrackRow.title, comparator: .localizedStandard, order: order)

        case .artist:
            KeyPathComparator(\TrackRow.artistName, comparator: .localizedStandard, order: order)

        case .album:
            KeyPathComparator(\TrackRow.albumName, comparator: .localizedStandard, order: order)

        case .genre:
            KeyPathComparator(\TrackRow.genre, comparator: .localizedStandard, order: order)

        case .year:
            KeyPathComparator(\TrackRow.year, order: order)

        case .duration:
            KeyPathComparator(\TrackRow.duration, order: order)

        case .playCount:
            KeyPathComparator(\TrackRow.playCount, order: order)

        case .rating:
            KeyPathComparator(\TrackRow.rating, order: order)

        case .addedAt:
            KeyPathComparator(\TrackRow.addedAt, order: order)

        case .trackNumber:
            KeyPathComparator(\TrackRow.trackNumber, order: order)

        case .trackTotal:
            KeyPathComparator(\TrackRow.trackTotal, order: order)

        case .databaseID:
            KeyPathComparator(\TrackRow.databaseID, order: order)
        }
    }

    private static let keyPathToColumn: [AnyKeyPath: TrackSortColumn] = [
        \TrackRow.title: .title,
        \TrackRow.artistName: .artist,
        \TrackRow.albumName: .album,
        \TrackRow.genre: .genre,
        \TrackRow.year: .year,
        \TrackRow.duration: .duration,
        \TrackRow.playCount: .playCount,
        \TrackRow.rating: .rating,
        \TrackRow.addedAt: .addedAt,
        \TrackRow.trackNumber: .trackNumber,
        \TrackRow.trackTotal: .trackTotal,
        \TrackRow.databaseID: .databaseID,
    ]

    /// Reverse of `comparator(for:order:)` — recovers the persisted
    /// column identifier from a live comparator so `LibraryViewModel`
    /// can serialise `UIStateV1` without a parallel source of truth.
    private static func column(for comparator: KeyPathComparator<TrackRow>) -> TrackSortColumn? {
        self.keyPathToColumn[comparator.keyPath]
    }
}
