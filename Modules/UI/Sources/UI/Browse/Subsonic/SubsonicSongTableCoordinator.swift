import AppKit
import Foundation
import SwiftUI

// MARK: - Coordinator

@MainActor
final class SubsonicSongTableCoordinator: NSObject, NSTableViewDelegate, NSMenuDelegate {
    var parent: SubsonicSongTable

    // Row data
    var rows: [SubsonicSongTableRow] = []
    var rowIndexByID: [String: Int32] = [:]

    // Snapshot-tracking
    /// What the last `updateNSView` applied: rows version and the ID list in
    /// the table's own order, which a header-click sort rewrites (#455).
    var applied = SubsonicSongTableUpdatePlan.Applied()
    var hasAppliedInitialSnapshot = false
    /// Row ID last driven onto the selection by the now-playing sync. Tracked so
    /// the selection only follows the playing track when it actually changes,
    /// leaving the user free to select other rows in between.
    var lastNowPlayingRowID: String?
    var lastRowDensity = UserDefaults.standard.string(forKey: "appearance.rowDensity") ?? "spacious"

    weak var tableView: NSTableView?
    var dataSource: SubsonicSongDiffableDataSource?

    private var paginationCooldown = false

    init(parent: SubsonicSongTable) {
        self.parent = parent
    }

    func updateRows(_ newRows: [SubsonicSongTableRow]) {
        self.rows = newRows
        var index: [String: Int32] = [:]
        index.reserveCapacity(newRows.count)
        for (i, row) in newRows.enumerated() {
            index[row.id] = Int32(i)
        }
        self.rowIndexByID = index
    }

    @inline(__always)
    func row(forID id: String) -> SubsonicSongTableRow? {
        guard let idx = self.rowIndexByID[id], Int(idx) < self.rows.count else { return nil }
        return self.rows[Int(idx)]
    }

    /// Moves the table selection onto the now-playing row, but only when the
    /// now-playing identity changes. Mirrors the local library's
    /// `TracksView.syncSelectionToNowPlaying`: between track changes the user is
    /// free to select other rows. No-op when the row isn't loaded yet.
    func syncSelectionToNowPlaying(_ rowID: String?) {
        guard rowID != self.lastNowPlayingRowID else { return }
        self.lastNowPlayingRowID = rowID
        guard let rowID,
              let tableView = self.tableView,
              let index = self.applied.ids.firstIndex(of: rowID) else { return }
        guard tableView.selectedRowIndexes != IndexSet(integer: index) else { return }
        tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        tableView.scrollRowToVisible(index)
        TableAppearance.refreshNowPlayingRows(in: tableView) { row in
            guard let id = self.dataSource?.itemIdentifier(forRow: row) else { return false }
            return id == rowID
        }
    }

    /// Drag payload for a row, used to drag a streamed song into the queue (#332).
    func dragPayload(forID id: String) -> SubsonicSongDragPayload? {
        guard let row = self.row(forID: id) else { return nil }
        return SubsonicSongDragPayload(
            serverID: row.serverID,
            songID: row.song.id,
            title: row.title,
            artist: row.artist,
            album: row.album,
            genre: row.genre,
            durationSeconds: row.duration
        )
    }

    // MARK: Cell population

    func cellView(
        for column: NSTableColumn,
        songID: String,
        in tableView: NSTableView
    ) -> NSView? {
        guard let row = self.row(forID: songID) else { return nil }
        let colID = column.identifier.rawValue

        if colID == "scol.art" {
            return self.artCell(for: row, in: tableView)
        }

        if colID == "scol.starred" {
            return self.starCell(for: row, in: tableView)
        }

        let cellID = NSUserInterfaceItemIdentifier("sTextCell.\(colID)")
        let cell = TableCells.text(cellID, in: tableView)
        let displayed = self.displayValue(colID: colID, row: row)
        cell.textField?.stringValue = displayed
        let isNowPlaying = row.id == self.parent.nowPlayingRowID
        TableAppearance.styleTextCell(
            cell,
            baseFont: NSFont.preferredFont(forTextStyle: .body),
            role: Self.textRole(for: colID),
            alignment: Self.textAlignment(for: colID),
            isNowPlaying: isNowPlaying
        )
        cell.setAccessibilityLabel(L10n.string("\(column.title): \(displayed)"))
        return cell
    }

    private static func textRole(for colID: String) -> TableAppearance.TextColumnRole {
        switch colID {
        case "scol.title":
            .primary

        case "scol.rating":
            .rating

        case "scol.year", "scol.duration", "scol.trackNum", "scol.bitrate":
            .numeric

        default:
            .secondary
        }
    }

    private static func textAlignment(for colID: String) -> NSTextAlignment {
        switch colID {
        case "scol.year", "scol.duration", "scol.trackNum", "scol.bitrate":
            .right

        default:
            .left
        }
    }

    private func artCell(for row: SubsonicSongTableRow, in tableView: NSTableView) -> NSView {
        let cell = TableCells.coverArt(NSUserInterfaceItemIdentifier("sArtCell"), in: tableView)
        let artKey = row.coverArtEntityID.map { "\(row.serverID.uuidString):\($0)" }
        cell.configure(
            title: row.title,
            hasArt: row.coverArtEntityID != nil,
            artKey: artKey,
            load: CoverArtTableCell.subsonicLoad(
                provider: self.parent.coverArtProvider,
                serverID: row.serverID,
                entityID: row.coverArtEntityID
            )
        )
        return cell
    }

    private func starCell(for row: SubsonicSongTableRow, in tableView: NSTableView) -> NSView {
        let cellID = NSUserInterfaceItemIdentifier("sStarCell")
        let cell = (tableView.makeView(withIdentifier: cellID, owner: nil) as? SubsonicStarButtonCell)
            ?? SubsonicStarButtonCell()
        cell.configure(starred: row.starred, action: self.parent.actions.toggleStar, songID: row.id)
        return cell
    }

    private func displayValue(colID: String, row: SubsonicSongTableRow) -> String {
        switch colID {
        case "scol.title":
            return row.title.isEmpty ? L10n.string("Unknown") : row.title

        case "scol.artist":
            return row.artist

        case "scol.album":
            return row.album

        case "scol.year":
            return row.year > 0 ? String(row.year) : ""

        case "scol.genre":
            return row.genre

        case "scol.duration":
            let s = row.duration
            guard s > 0 else { return "" }
            return String(format: "%d:%02d", s / 60, s % 60)

        case "scol.trackNum":
            return row.trackNumber > 0 ? String(row.trackNumber) : ""

        case "scol.bitrate":
            return row.bitrate > 0 ? L10n.string("\(row.bitrate) kbps") : ""

        case "scol.rating":
            let n = row.rating
            return n > 0 ? String(repeating: "★", count: min(n, 5)) : ""

        case "scol.source":
            return row.serverName

        default:
            return ""
        }
    }

    // MARK: NSTableViewDelegate

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        TableAppearance.rowHeight(for: UserDefaults.standard.string(forKey: "appearance.rowDensity"))
    }

    // MARK: Sort

    func handleSortChanged(in tableView: NSTableView) {
        guard let desc = tableView.sortDescriptors.first else { return }
        let asc = desc.ascending
        switch desc.key {
        case "title":
            self.rows.sort { asc ? $0.title < $1.title : $0.title > $1.title }

        case "artist":
            self.rows.sort { asc ? $0.artist < $1.artist : $0.artist > $1.artist }

        case "album":
            self.rows.sort { asc ? $0.album < $1.album : $0.album > $1.album }

        case "year":
            self.rows.sort { asc ? $0.year < $1.year : $0.year > $1.year }

        case "genre":
            self.rows.sort { asc ? $0.genre < $1.genre : $0.genre > $1.genre }

        case "duration":
            self.rows.sort { asc ? $0.duration < $1.duration : $0.duration > $1.duration }

        case "trackNum":
            self.rows.sort { asc ? $0.trackNumber < $1.trackNumber : $0.trackNumber > $1.trackNumber }

        case "bitrate":
            self.rows.sort { asc ? $0.bitrate < $1.bitrate : $0.bitrate > $1.bitrate }

        case "rating":
            self.rows.sort { asc ? $0.rating < $1.rating : $0.rating > $1.rating }

        case "starred":
            self.rows.sort { asc ? (!$0.starred && $1.starred) : ($0.starred && !$1.starred) }

        case "source":
            self.rows.sort { asc ? $0.serverName < $1.serverName : $0.serverName > $1.serverName }

        default:
            return
        }

        self.updateRows(self.rows)
        let newIDs = self.rows.map(\.id)
        self.applied.ids = newIDs
        var snap = NSDiffableDataSourceSnapshot<Int, String>()
        snap.appendSections([0])
        snap.appendItems(newIDs)
        self.dataSource?.apply(snap, animatingDifferences: false)
    }

    // MARK: Actions

    @objc func doubleClickAction(_ sender: NSTableView) {
        let row = sender.clickedRow
        guard row >= 0 else { return }
        self.parent.actions.playNow(row)
    }

    @objc func toggleColumnVisibility(_ sender: NSMenuItem) {
        guard let col = sender.representedObject as? NSTableColumn else { return }
        col.isHidden.toggle()
        sender.state = col.isHidden ? .off : .on
        let key = "bocan.col.hidden.bocan.subsonicSongsTable.v1.\(col.identifier.rawValue)"
        UserDefaults.standard.set(col.isHidden, forKey: key)
    }

    // MARK: NSMenuDelegate — context menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let tv = self.tableView else { return }

        // Select the clicked row if it's not already selected.
        let clickedRow = tv.clickedRow
        if clickedRow >= 0, !tv.selectedRowIndexes.contains(clickedRow) {
            tv.selectRowIndexes(IndexSet(integer: clickedRow), byExtendingSelection: false)
        }

        let selectedRows = Array(tv.selectedRowIndexes).sorted()
        guard !selectedRows.isEmpty else { return }

        let playItem = ActionMenuItem(L10n.string("Play")) { [weak self] in
            guard let first = selectedRows.first else { return }
            self?.parent.actions.playNow(first)
        }
        menu.addItem(playItem)

        // Per-song annotation actions for single selection.
        if selectedRows.count == 1, let rowIdx = selectedRows.first, rowIdx < self.rows.count {
            let row = self.rows[rowIdx]
            menu.addItem(NSMenuItem.separator())

            let starTitle = row.starred ? L10n.string("Unstar") : L10n.string("Star")
            menu.addItem(ActionMenuItem(starTitle) { [weak self] in
                self?.parent.actions.toggleStar(row.id)
            })

            let ratingMenu = NSMenu(title: L10n.string("Rating"))
            for stars in 0 ... 5 {
                let label = stars == 0 ? L10n.string("None") : String(repeating: "★", count: stars)
                let rItem = ActionMenuItem(label) { [weak self] in
                    self?.parent.actions.setRating(row.id, stars)
                }
                if stars == row.rating {
                    rItem.state = .on
                }
                ratingMenu.addItem(rItem)
            }
            let ratingParent = NSMenuItem(title: L10n.string("Rating"), action: nil, keyEquivalent: "")
            ratingParent.submenu = ratingMenu
            menu.addItem(ratingParent)
        }
    }

    // MARK: Pagination

    @objc func scrollViewBoundsChanged(_ notification: Notification) {
        guard self.parent.hasMorePages,
              !self.parent.isLoading,
              !self.paginationCooldown else { return }
        guard let tv = self.tableView else { return }
        let visible = tv.rows(in: tv.visibleRect)
        guard NSMaxRange(visible) >= self.rows.count - 10 else { return }
        self.paginationCooldown = true
        self.parent.actions.loadMore()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.paginationCooldown = false
        }
    }
}
