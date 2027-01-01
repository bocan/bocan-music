import AppKit
import Foundation
import Observability
import Subsonic
import SwiftSonic
import SwiftUI

// MARK: - Row model

/// Decorated row for the Subsonic songs NSTableView, carrying every
/// field available from `Song` plus live star/rating state from the
/// `SubsonicAnnotationCoordinator`.
///
/// `serverID` / `serverName` are per-row so the table can present rows that
/// span multiple Subsonic servers (multi-source search results). For a
/// single-server destination view, every row shares the same pair.
struct SubsonicSongTableRow: Identifiable {
    let song: Song
    let serverID: UUID
    let serverName: String
    let starred: Bool
    let rating: Int

    /// Identifier scoped per server so multi-source rows can't collide when
    /// two servers expose the same upstream song ID.
    var id: String {
        Self.id(serverID: self.serverID, songID: self.song.id)
    }

    /// Composes the per-server row identifier from its parts. Used by the Songs
    /// and detail views to map the now-playing Subsonic stream onto a row ID.
    static func id(serverID: UUID, songID: String) -> String {
        "\(serverID.uuidString)::\(songID)"
    }

    /// Decorates one song, resolving the star and rating against the
    /// coordinator's optimistic overrides.
    ///
    /// Only the row-owning view models call this, once per change of their song
    /// list, the overrides or the server name. No view builds rows in its
    /// body: that put an O(n) map on every re-render, including ones caused by
    /// unrelated state such as a synced lyric line (#475).
    @MainActor
    static func make(
        song: Song,
        serverID: UUID,
        serverName: String,
        annotations: SubsonicAnnotationCoordinator?
    ) -> Self {
        Self(
            song: song,
            serverID: serverID,
            serverName: serverName,
            starred: annotations?.isStarred(songID: song.id, serverStarred: song.starred)
                ?? (song.starred != nil),
            rating: annotations?.rating(songID: song.id, serverRating: song.userRating)
                ?? (song.userRating ?? 0)
        )
    }

    var title: String {
        self.song.title
    }

    var artist: String {
        self.song.artist ?? ""
    }

    var album: String {
        self.song.album ?? ""
    }

    var year: Int {
        self.song.year ?? 0
    }

    var genre: String {
        self.song.genre ?? ""
    }

    var duration: Int {
        self.song.duration ?? 0
    }

    var trackNumber: Int {
        self.song.track ?? 0
    }

    var discNumber: Int {
        self.song.discNumber ?? 0
    }

    var bitrate: Int {
        self.song.bitRate ?? 0
    }

    var coverArtEntityID: String? {
        self.song.coverArt
    }

    // MARK: - Content equality

    /// `true` when every *displayed* value matches `other`.
    ///
    /// Row identity is the server plus the song ID, which is what the diffable
    /// data source keys on and what must stay stable across a reload. The
    /// table still needs to know when a row's rendered values moved in place,
    /// a rating or a star above all, so it can reload that one row (#476).
    /// Every displayed field derives from `song` plus the server pair, so
    /// comparing those covers the whole row.
    func hasSameContent(as other: Self) -> Bool {
        self.song == other.song
            && self.serverID == other.serverID
            && self.serverName == other.serverName
            && self.starred == other.starred
            && self.rating == other.rating
    }
}

// MARK: - Actions bag

/// Closures wired from `SubsonicSongsView` into the table and its coordinator.
struct SubsonicSongTableActions {
    /// Play the songs list starting at `index`.
    let playNow: (Int) -> Void
    /// Request the next page of songs.
    let loadMore: () -> Void
    /// Toggle the star state for the given song ID.
    let toggleStar: (String) -> Void
    /// Set a 0–5 rating for the given song ID.
    let setRating: (String, Int) -> Void
}

// MARK: - NSViewRepresentable

/// NSTableView-backed songs list for a Subsonic server, mirroring the
/// appearance and behaviour of the local library's `TrackTable`.
///
/// Rows now carry their own `serverID`, so this table can render either a
/// single-server destination (Songs view) or a multi-source search result
/// set. The `showsSource` flag adds a "Source" column the user can use to
/// see which server each row came from when results are aggregated.
struct SubsonicSongTable: NSViewRepresentable {
    let rows: [SubsonicSongTableRow]
    /// The owner's counter for `rows` (#455): `updateNSView` walks the rows
    /// only when this moved since the last apply. The rows are stored on a
    /// view model that rebuilds them when its song list, the annotation
    /// overrides or the server name change, and this is that model's
    /// `rowsVersion` (#475). Deliberately has no default: a caller that left
    /// it out would render its first rows and then never react to another
    /// change (#454).
    let rowsVersion: Int
    let isLoading: Bool
    let hasMorePages: Bool
    let coverArtProvider: SubsonicCoverArtProvider?
    let showsSource: Bool
    /// Row ID of the currently-playing Subsonic stream, or `nil`. When this
    /// changes the table moves its selection onto that row, mirroring the local
    /// library's `syncSelectionToNowPlaying`.
    var nowPlayingRowID: String?
    let actions: SubsonicSongTableActions

    typealias NSViewType = NSScrollView

    func makeCoordinator() -> SubsonicSongTableCoordinator {
        SubsonicSongTableCoordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = GlassTableScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        let tableView = NSTableView()
        tableView.setAccessibilityIdentifier(A11y.TracksTable.subsonicTable)
        tableView.rowSizeStyle = .custom
        tableView.allowsMultipleSelection = true
        tableView.allowsColumnReordering = true
        tableView.allowsColumnResizing = true
        tableView.allowsEmptySelection = true
        tableView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle

        let autosaveName = "bocan.subsonicSongsTable.v1"
        Self.addColumns(to: tableView, includingSource: self.showsSource, autosaveName: autosaveName)
        TableAppearance.applyHeaderCells(to: tableView)
        // Arm autosave only after the columns exist; setting `autosaveName`
        // triggers the order/width restore onto the current columns (#369,
        // same ordering bug as TrackTable).
        tableView.autosaveTableColumns = true
        tableView.autosaveName = autosaveName
        Self.buildHeaderMenu(for: tableView, coordinator: context.coordinator)

        let coordinator = context.coordinator
        let dataSource = SubsonicSongDiffableDataSource(tableView: tableView) { [weak coordinator] tv, col, _, id in
            coordinator?.cellView(for: col, songID: id, in: tv) ?? NSTableCellView()
        }
        // A diffable data source ignores the delegate's tableView(_:rowViewForRow:)
        // and uses rowViewProvider instead (docs/GOTCHAS.md).
        dataSource.rowViewProvider = { [weak coordinator] tableView, row, id in
            TableAppearance.makeRowView(
                in: tableView,
                row: row,
                isNowPlaying: (id as? String) == coordinator?.parent.nowPlayingRowID
            )
        }
        dataSource.coordinator = coordinator
        tableView.dataSource = dataSource
        tableView.delegate = coordinator
        // Allow streamed rows to be dragged out (e.g. into the Up Next queue) (#332).
        tableView.setDraggingSourceOperationMask(.copy, forLocal: true)

        tableView.target = coordinator
        tableView.doubleAction = #selector(SubsonicSongTableCoordinator.doubleClickAction(_:))

        // Build context menu
        let contextMenu = NSMenu()
        contextMenu.delegate = coordinator
        tableView.menu = contextMenu

        scrollView.documentView = tableView
        TableAppearance.configure(scrollView: scrollView, tableView: tableView)
        coordinator.tableView = tableView
        coordinator.dataSource = dataSource

        // Observe scroll position to trigger pagination.
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            coordinator,
            selector: #selector(SubsonicSongTableCoordinator.scrollViewBoundsChanged(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )

        return scrollView
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: SubsonicSongTableCoordinator) {
        NotificationCenter.default.removeObserver(coordinator)
        coordinator.tableView?.delegate = nil
        coordinator.tableView?.dataSource = nil
        coordinator.tableView?.menu?.delegate = nil
        coordinator.dataSource?.coordinator = nil
        coordinator.dataSource = nil
        coordinator.tableView = nil
        coordinator.rows = []
        coordinator.rowIndexByID = [:]
        coordinator.applied = SubsonicSongTableUpdatePlan.Applied()
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let dataSource = coordinator.dataSource else { return }

        // Decide what moved since the last apply (#455). The rows version
        // gates every per-row walk, so a parent re-render with unchanged rows
        // rebuilds neither the cell-lookup dictionary nor the ID sets. The
        // table keeps its own row order (a header-click sort rewrites it), so
        // the plan's ID list is compared against that order and a same-set,
        // different-order result is resolved below without a snapshot.
        // No highlight and no selection input: the now-playing row is handled
        // by `syncSelectionToNowPlaying`, which has its own change guard.
        let plan = SubsonicSongTableUpdatePlan.make(
            rowsVersion: self.rowsVersion,
            ids: { self.rows.map(\.id) },
            nowPlayingID: nil,
            selection: [],
            applied: coordinator.applied
        )
        switch plan.rowsWork {
        case .unchanged:
            break

        case .reconfigure:
            // Same rows, new content (a star or rating moved): refresh the
            // cell-lookup index that the star and text cells read from,
            // then reload the rows whose rendered values actually moved. The
            // star cell repaints itself on click, but the Rating cell is plain
            // text and used to keep the old value until it was scrolled out
            // and back (#476).
            let changed = Self.changedRowIDs(
                from: coordinator.rows,
                index: coordinator.rowIndexByID,
                to: self.rows
            )
            coordinator.updateRows(self.rows)
            Self.reload(rows: changed, dataSource: dataSource, tableView: coordinator.tableView)

        case .structural:
            // Preserve the existing order for already-loaded songs; append
            // new songs at the end. Keep the coordinator's rows in that same
            // order so rowIndexByID matches the snapshot after a sort.
            let newIDSet = Set(plan.ids ?? [])
            let currentIDSet = Set(coordinator.applied.ids)
            let keepIDs = coordinator.applied.ids.filter { newIDSet.contains($0) }
            let addIDs = self.rows.filter { !currentIDSet.contains($0.id) }.map(\.id)
            let orderedIDs = keepIDs + addIDs
            let rowsByID = Dictionary(self.rows.map { ($0.id, $0) }) { _, new in new }
            coordinator.updateRows(orderedIDs.compactMap { rowsByID[$0] })
            if orderedIDs != coordinator.applied.ids {
                var snap = NSDiffableDataSourceSnapshot<Int, String>()
                snap.appendSections([0])
                snap.appendItems(orderedIDs)
                dataSource.apply(snap, animatingDifferences: coordinator.hasAppliedInitialSnapshot)
                coordinator.hasAppliedInitialSnapshot = true
            }
            coordinator.applied.ids = orderedIDs
        }
        // Remember the version; the IDs were set above in the table's order.
        coordinator.applied.rowsVersion = self.rowsVersion

        // Once the snapshot reflects the current rows, move the selection onto
        // the now-playing row when it changes.
        coordinator.syncSelectionToNowPlaying(self.nowPlayingRowID)
    }

    // MARK: Reconfigure

    /// IDs of the rows whose rendered values differ from the ones the
    /// coordinator is still holding. A row the coordinator does not know is
    /// not a content change: the structural path owns new rows.
    static func changedRowIDs(
        from oldRows: [SubsonicSongTableRow],
        index oldIndexByID: [String: Int32],
        to rows: [SubsonicSongTableRow]
    ) -> [String] {
        rows.compactMap { row in
            guard let idx = oldIndexByID[row.id], Int(idx) < oldRows.count,
                  !oldRows[Int(idx)].hasSameContent(as: row) else { return nil }
            return row.id
        }
    }

    static func changedRowIDs(
        from oldRowsByID: [String: SubsonicSongTableRow],
        to rows: [SubsonicSongTableRow]
    ) -> [String] {
        rows.compactMap { row in
            guard let old = oldRowsByID[row.id], !old.hasSameContent(as: row) else { return nil }
            return row.id
        }
    }

    /// Reloads the given rows in place, ignoring IDs the snapshot does not
    /// hold and duplicates. A no-op for an empty list, which is the common
    /// case: most reconfigure passes move one row. The selection goes back on
    /// afterwards, since an applied reload drops it.
    private static func reload(
        rows changed: [String],
        dataSource: SubsonicSongDiffableDataSource,
        tableView: NSTableView?
    ) {
        guard !changed.isEmpty else { return }
        var snapshot = dataSource.snapshot()
        let existing = Set(snapshot.itemIdentifiers(inSection: 0))
        var seen = Set<String>()
        let valid = changed.filter { existing.contains($0) && seen.insert($0).inserted }
        guard !valid.isEmpty else { return }
        snapshot.reloadItems(valid)
        applyPreservingSelection(snapshot, to: dataSource, in: tableView)
    }

    // MARK: Column definitions

    private struct ColDef {
        let rawID: String
        let title: String
        let min: CGFloat
        let ideal: CGFloat
        let max: CGFloat
        let sortKey: String?
        var hidden = false
        var alignment: NSTextAlignment = .left
    }

    private static let colDefs: [ColDef] = [
        ColDef(rawID: "art", title: L10n.string("Art"), min: 18, ideal: 32, max: 44, sortKey: nil),
        ColDef(rawID: "title", title: L10n.string("Title"), min: 140, ideal: 220, max: 2000, sortKey: "title"),
        ColDef(rawID: "artist", title: L10n.string("Artist"), min: 80, ideal: 160, max: 2000, sortKey: "artist"),
        ColDef(rawID: "album", title: L10n.string("Album"), min: 80, ideal: 160, max: 2000, sortKey: "album"),
        ColDef(rawID: "year", title: L10n.string("Year"), min: 40, ideal: 56, max: 80, sortKey: "year", alignment: .right),
        ColDef(rawID: "genre", title: L10n.string("Genre"), min: 60, ideal: 120, max: 2000, sortKey: "genre"),
        ColDef(
            rawID: "duration",
            title: L10n.string("Length"),
            min: 48,
            ideal: 60,
            max: 72,
            sortKey: "duration",
            alignment: .right
        ),
        ColDef(
            rawID: "trackNum",
            title: L10n.string("Track"),
            min: 28,
            ideal: 40,
            max: 56,
            sortKey: "trackNum",
            alignment: .right
        ),
        ColDef(
            rawID: "bitrate",
            title: L10n.string("Bitrate"),
            min: 56,
            ideal: 72,
            max: 96,
            sortKey: "bitrate",
            hidden: true,
            alignment: .right
        ),
        ColDef(rawID: "rating", title: L10n.string("Rating"), min: 52, ideal: 64, max: 72, sortKey: "rating"),
        ColDef(rawID: "starred", title: "\u{2605}", min: 24, ideal: 32, max: 40, sortKey: "starred"),
    ]

    /// Optional column appended only when `showsSource` is `true` — i.e. the
    /// table is rendering multi-source search results and the user needs to
    /// distinguish rows by originating server.
    private static let sourceColDef = ColDef(
        rawID: "source", title: L10n.string("Source"), min: 80, ideal: 120, max: 240, sortKey: "source"
    )

    private static func addColumns(
        to tableView: NSTableView,
        includingSource: Bool,
        autosaveName: String
    ) {
        var defs = self.colDefs
        if includingSource {
            defs.append(self.sourceColDef)
        }
        for def in defs {
            let colID = NSUserInterfaceItemIdentifier("scol.\(def.rawID)")
            let col = NSTableColumn(identifier: colID)
            col.title = def.title
            col.headerCell.title = def.title
            col.headerCell.alignment = def.alignment
            col.headerCell.setAccessibilityLabel(def.title)
            col.minWidth = def.min
            col.width = def.ideal
            col.maxWidth = def.max
            if let key = def.sortKey {
                col.sortDescriptorPrototype = NSSortDescriptor(key: key, ascending: true)
            }
            // Restore persisted visibility, falling back to the spec default.
            let visKey = "bocan.col.hidden.\(autosaveName).scol.\(def.rawID)"
            col.isHidden = UserDefaults.standard.object(forKey: visKey) != nil
                ? UserDefaults.standard.bool(forKey: visKey)
                : def.hidden
            tableView.addTableColumn(col)
        }
    }

    private static func buildHeaderMenu(
        for tableView: NSTableView,
        coordinator: SubsonicSongTableCoordinator
    ) {
        let menu = NSMenu()
        for col in tableView.tableColumns {
            let item = NSMenuItem(
                title: col.title,
                action: #selector(SubsonicSongTableCoordinator.toggleColumnVisibility(_:)),
                keyEquivalent: ""
            )
            item.representedObject = col
            item.state = col.isHidden ? .off : .on
            item.target = coordinator
            menu.addItem(item)
        }
        tableView.headerView?.menu = menu
    }
}

// MARK: - Diffable data source

@MainActor
final class SubsonicSongDiffableDataSource: NSTableViewDiffableDataSource<Int, String> {
    weak var coordinator: SubsonicSongTableCoordinator?

    @objc func tableView(
        _ tableView: NSTableView,
        sortDescriptorsDidChange _: [NSSortDescriptor]
    ) {
        MainActor.assumeIsolated {
            self.coordinator?.handleSortChanged(in: tableView)
        }
    }

    /// Lets a streamed song be dragged out (into the Up Next queue) by writing a
    /// `SubsonicSongDragPayload` for the row (#332).
    @objc func tableView(
        _ tableView: NSTableView,
        pasteboardWriterForRow row: Int
    ) -> (any NSPasteboardWriting)? {
        // Resolve the (Sendable) payload on the main actor, then build the AppKit
        // pasteboard item outside the isolation boundary (NSPasteboardWriting is
        // not Sendable, so it must not cross out of assumeIsolated).
        let payload: SubsonicSongDragPayload? = MainActor.assumeIsolated {
            guard let id = itemIdentifier(forRow: row) else { return nil }
            return self.coordinator?.dragPayload(forID: id)
        }
        guard let payload else { return nil }
        return SubsonicSongDrag.pasteboardItem(for: [payload])
    }
}
