import AppKit
import Library
import Persistence
import SwiftUI

// MARK: - TrackTableCoordinator

/// NSViewRepresentable coordinator for `TrackTable`.
@MainActor
public final class TrackTableCoordinator: NSObject, NSTableViewDelegate {
    var parent: TrackTable

    // Row data — kept in sync with the diffable snapshot.
    // Maps ID -> index in `rows` (4 B value vs ~768 B TrackRow copy, cutting
    // dictionary RAM by ~67× on large libraries).
    var rows: [TrackRow] = []
    var rowIndexByID: [Int64: Int32] = [:]

    /// What the last `updateNSView` applied: rows version, IDs, highlight,
    /// selection. `TrackTableUpdatePlan` diffs the next inputs against it (#450).
    var applied = TrackTableUpdatePlan.Applied()
    var hasAppliedInitialSnapshot = false
    /// Tracks the last scroll-request counter processed to avoid re-scrolling.
    var lastScrollRequest: Int = -1

    // Guards against feedback loops when syncing selection / sort.
    var isSyncingSelection = false
    var isSyncingSort = false

    /// Tracks the last-applied density so updateNSView can detect changes.
    var lastRowDensity = UserDefaults.standard.string(forKey: "appearance.rowDensity") ?? "spacious"

    // Owned AppKit objects — weak/strong to avoid retain cycles.
    weak var tableView: NSTableView?
    var dataSource: TrackDiffableDataSource?

    init(parent: TrackTable) {
        self.parent = parent
    }

    // MARK: Row data

    func updateRows(_ newRows: [TrackRow]) {
        self.rows = newRows
        // The same track can repeat in a playlist; keep one entry per ID
        // (last-writer-wins) for cell rendering.
        var index: [Int64: Int32] = [:]
        index.reserveCapacity(newRows.count)
        for (i, row) in newRows.enumerated() {
            if let id = row.id {
                index[id] = Int32(i)
            }
        }
        self.rowIndexByID = index
    }

    @inline(__always)
    func row(forID id: Int64) -> TrackRow? {
        guard let idx = self.rowIndexByID[id], Int(idx) < self.rows.count else { return nil }
        return self.rows[Int(idx)]
    }

    /// On-disk file URL for a local track row, to support dragging out to Finder (#311); nil for streamed sources.
    func fileURL(forTrackID id: Int64) -> URL? {
        guard let row = self.row(forID: id),
              let url = URL(string: row.track.fileURL),
              url.isFileURL else { return nil }
        return url
    }

    // MARK: Cell population

    func cellView(
        for column: NSTableColumn,
        trackID: Int64,
        in tableView: NSTableView
    ) -> NSView? {
        guard let row = self.row(forID: trackID) else { return nil }
        let isNowPlaying = self.parent.nowPlayingTrackID == row.id

        if column.identifier == .albumArt {
            return self.coverArtCell(for: row, in: tableView)
        }

        if column.identifier == .shuffleExclude {
            return self.shuffleCell(for: row, in: tableView)
        }

        if column.identifier == .loved {
            return self.loveCell(for: row, in: tableView)
        }

        let cellID = NSUserInterfaceItemIdentifier("textCell.\(column.identifier.rawValue)")
        let cell = TableCells.text(cellID, in: tableView, truncatesLastVisibleLine: true)
        let displayed = TrackTable.displayValue(for: column.identifier, row: row)
        cell.textField?.stringValue = displayed
        // preferredFont(forTextStyle:) scales with macOS text size settings.
        let baseFont = NSFont.preferredFont(forTextStyle: .body)
        TableAppearance.styleTextCell(
            cell,
            baseFont: baseFont,
            role: TrackTable.textRole(for: column.identifier),
            alignment: TrackTable.textAlignment(for: column.identifier),
            isNowPlaying: isNowPlaying
        )
        if column.identifier == .year, row.yearText != displayed, !row.yearText.isEmpty {
            cell.toolTip = row.yearText
        } else {
            cell.toolTip = nil
        }
        let spoken = self.spokenLabel(
            for: column,
            row: row,
            shownValue: displayed,
            isNowPlaying: isNowPlaying,
            in: tableView
        )
        cell.setAccessibilityLabel(spoken)
        return cell
    }

    /// The columns whose cells are controls or art, so they cannot carry a
    /// spoken row status.
    private static let nonTextColumns: Set<NSUserInterfaceItemIdentifier> = [.albumArt, .shuffleExclude, .loved]

    /// The column name, then the value; rating speaks as "3 stars". One cell
    /// of the playing row also says so (#300, #694).
    private func spokenLabel(
        for column: NSTableColumn,
        row: TrackRow,
        shownValue: String,
        isNowPlaying: Bool,
        in tableView: NSTableView
    ) -> String {
        let colTitle = TrackTable.columnSpecs.first { $0.id == column.identifier }?.title ?? column.title
        let spokenValue: String
        if column.identifier == .rating {
            let stars = Formatters.stars(from: row.rating)
            spokenValue = stars == 0 ? L10n.string("Not rated") : L10n.string("\(stars) stars")
        } else {
            spokenValue = shownValue
        }
        let label = L10n.string("\(colTitle): \(spokenValue)")
        guard isNowPlaying,
              TableRowStatus.carrierColumn(in: tableView, title: .title, excluding: Self.nonTextColumns)
              == column.identifier else { return label }
        return L10n.string("Now playing, ") + label
    }

    private func coverArtCell(for row: TrackRow, in tableView: NSTableView) -> NSView {
        let cell = TableCells.coverArt(NSUserInterfaceItemIdentifier("artCell.albumArt"), in: tableView)
        let path = row.coverArtPath
        // Track rows show art at roughly row height (~36 pt); request a
        // matching thumbnail rather than decoding the full-resolution cover.
        // Check the in-memory cache synchronously first so row reloads (e.g.
        // skipping tracks / now-playing highlight) never flash the placeholder.
        let cached = path.flatMap { ArtworkLoader.shared.cachedImage(at: $0, maxDimensionPoints: 40) }
        var load: CoverArtTableCell.Load?
        if cached == nil, let path {
            load = { await ArtworkLoader.shared.image(at: path, maxDimensionPoints: 40) }
        }
        cell.configure(
            title: row.title,
            hasArt: path != nil,
            artKey: path,
            cachedImage: cached,
            load: load
        )
        return cell
    }

    private func shuffleCell(for row: TrackRow, in tableView: NSTableView) -> NSView {
        let cellID = NSUserInterfaceItemIdentifier("checkCell.shuffleExclude")
        let cell = (tableView.makeView(withIdentifier: cellID, owner: nil) as? ShuffleCheckCell)
            ?? ShuffleCheckCell()
        cell.configure(row: row, action: self.parent.actions.toggleShuffle)
        return cell
    }

    private func loveCell(for row: TrackRow, in tableView: NSTableView) -> NSView {
        let cellID = NSUserInterfaceItemIdentifier("loveCell.loved")
        let cell = (tableView.makeView(withIdentifier: cellID, owner: nil) as? LoveButtonCell)
            ?? LoveButtonCell()
        cell.configure(row: row, action: self.parent.actions.love)
        return cell
    }

    // MARK: NSTableViewDelegate — sort / selection / layout

    public func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        TableAppearance.rowHeight(for: UserDefaults.standard.string(forKey: "appearance.rowDensity"))
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        guard !self.isSyncingSelection else { return }
        guard let tv = notification.object as? NSTableView else { return }
        let newIDs = Set(
            tv.selectedRowIndexes.compactMap { idx -> Track.ID? in
                self.dataSource?.itemIdentifier(forRow: idx)
            }
        )
        // Defer to avoid publishing inside AppKit's table layout (SwiftUI runtime fault).
        Task { @MainActor [weak self] in self?.parent.selection = newIDs }
    }

    func handleSortDescriptorsDidChange(in tableView: NSTableView) {
        guard self.parent.sortable, !self.isSyncingSort else { return }
        // AppKit has already prepended the clicked column, so the head is what
        // the user just clicked and the columns clicked before it are the ones
        // remembered here, not whatever tie-breakers the last chain carried.
        // A click means "sort by this column". The chain behind it is derived,
        // not accumulated, so nothing has to be remembered between clicks.
        guard let clicked = tableView.sortDescriptors.first, clicked.key != nil else { return }
        let newOrder = TrackSortChain.compose(clicked: clicked)
            .compactMap { TrackTable.comparator(from: $0) }
        guard !newOrder.isEmpty else { return }
        self.parent.sortOrder = newOrder
    }

    /// Writes the whole chain back, not just its head (ADR-093).
    ///
    /// This used to assign a one-element array built from `sortOrder.first`,
    /// which truncated the list AppKit had accumulated. The next header click
    /// then composed on the truncated version, so two keys was the ceiling and
    /// a third click pushed the oldest out. What is written back must equal
    /// what `handleSortDescriptorsDidChange` would read, or the user sees one
    /// chain and clicks against another.
    func syncSortIfNeeded(sortOrder: [KeyPathComparator<TrackRow>]) {
        guard let tv = tableView else { return }
        let desired = sortOrder.compactMap { comparator -> NSSortDescriptor? in
            guard let key = TrackTable.sortKey(for: comparator) else { return nil }
            return NSSortDescriptor(key: key, ascending: comparator.order == .forward)
        }
        guard !desired.isEmpty else {
            // Empty sort => manual order: clear any lingering column indicator.
            guard !tv.sortDescriptors.isEmpty else { return }
            self.isSyncingSort = true
            tv.sortDescriptors = []
            self.isSyncingSort = false
            return
        }
        guard tv.sortDescriptors != desired else { return }
        self.isSyncingSort = true
        tv.sortDescriptors = desired
        self.isSyncingSort = false
    }

    // MARK: Actions

    @objc func doubleClickAction(_ sender: NSTableView) {
        let row = sender.clickedRow
        guard row >= 0, let id = dataSource?.itemIdentifier(forRow: row),
              let trackRow = self.row(forID: id) else { return }
        // Option-double-click plays just this track; plain double-click replays
        // the surrounding browse-view context.
        if NSApp.currentEvent?.modifierFlags.contains(.option) == true {
            self.parent.actions.playSingle(trackRow.track)
        } else {
            self.parent.actions.playNow(trackRow.track)
        }
    }

    @objc func toggleColumnVisibility(_ sender: NSMenuItem) {
        guard let col = sender.representedObject as? NSTableColumn else { return }
        col.isHidden.toggle()
        sender.state = col.isHidden ? .off : .on
        // Persist visibility (autosaveTableColumns only saves width and order).
        if let autosaveName = tableView?.autosaveName {
            TrackTable.saveColumnVisibility(autosaveName: autosaveName, column: col)
        }
        // The cell that speaks "Now playing" may have just changed.
        if let nowPlayingID = self.applied.nowPlayingID, let dataSource = self.dataSource {
            TrackTable.reload(rows: [nowPlayingID], coordinator: self, dataSource: dataSource)
        }
    }

    // MARK: Context menu: TrackTableCoordinator+ContextMenu.swift
}
