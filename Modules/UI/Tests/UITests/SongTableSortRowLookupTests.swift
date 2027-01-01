import AppKit
import Foundation
import Jellyfin
import Subsonic
import SwiftSonic
import Testing
@testable import UI

@Suite("Song table sort lookup")
@MainActor
struct SongTableSortRowLookupTests {
    private let serverID = UUID()

    private func subsonicRow(_ id: String, title: String, rating: Int = 0) -> SubsonicSongTableRow {
        SubsonicSongTableRow(
            song: Song(id: id, title: title, artist: "Artist", duration: 60),
            serverID: self.serverID,
            serverName: "Server",
            starred: false,
            rating: rating
        )
    }

    private func jellyfinRow(_ id: String, title: String) -> JellyfinSongTableRow {
        JellyfinSongTableRow(
            song: JellyfinSong(id: id, title: title),
            serverID: self.serverID,
            serverName: "Server"
        )
    }

    @Test("Subsonic row lookup follows the sorted rows")
    func subsonicSortRebuildsLookup() {
        let rows = [self.subsonicRow("z", title: "Zulu"), self.subsonicRow("a", title: "Alpha")]
        let table = SubsonicSongTable(
            rows: rows,
            rowsVersion: 1,
            isLoading: false,
            hasMorePages: false,
            coverArtProvider: nil,
            showsSource: false,
            nowPlayingRowID: nil,
            actions: SubsonicSongTableActions(
                playNow: { _ in },
                loadMore: {},
                toggleStar: { _ in },
                setRating: { _, _ in }
            )
        )
        let coordinator = SubsonicSongTableCoordinator(parent: table)
        coordinator.updateRows(rows)
        let tableView = NSTableView()
        coordinator.tableView = tableView
        coordinator.dataSource = SubsonicSongDiffableDataSource(tableView: tableView) { _, _, _, _ in NSTableCellView() }
        tableView.sortDescriptors = [NSSortDescriptor(key: "title", ascending: true)]

        coordinator.handleSortChanged(in: tableView)

        #expect(coordinator.rows.map(\.title) == ["Alpha", "Zulu"])
        #expect(coordinator.row(forID: rows[0].id)?.title == "Zulu")
        #expect(coordinator.row(forID: rows[1].id)?.title == "Alpha")
    }

    @Test("Jellyfin row lookup follows the sorted rows")
    func jellyfinSortRebuildsLookup() {
        let rows = [self.jellyfinRow("z", title: "Zulu"), self.jellyfinRow("a", title: "Alpha")]
        let table = JellyfinSongTable(
            rows: rows,
            rowsVersion: 1,
            isLoading: false,
            hasMorePages: false,
            coverArtProvider: nil,
            showsSource: false,
            nowPlayingRowID: nil,
            actions: JellyfinSongTableActions(
                playNow: { _ in },
                loadMore: {},
                toggleStar: { _ in }
            )
        )
        let coordinator = JellyfinSongTableCoordinator(parent: table)
        coordinator.updateRows(rows)
        let tableView = NSTableView()
        coordinator.tableView = tableView
        coordinator.dataSource = JellyfinSongDiffableDataSource(tableView: tableView) { _, _, _, _ in NSTableCellView() }
        tableView.sortDescriptors = [NSSortDescriptor(key: "title", ascending: true)]

        coordinator.handleSortChanged(in: tableView)

        #expect(coordinator.rows.map(\.title) == ["Alpha", "Zulu"])
        #expect(coordinator.row(forID: rows[0].id)?.title == "Zulu")
        #expect(coordinator.row(forID: rows[1].id)?.title == "Alpha")
    }

    @Test("index-based changed row lookup matches the dictionary lookup")
    func changedRowsIndexOverload() {
        let before = [self.subsonicRow("a", title: "Alpha"), self.subsonicRow("b", title: "Beta")]
        let after = [before[0], self.subsonicRow("b", title: "Beta", rating: 4)]
        let index = Dictionary(uniqueKeysWithValues: before.enumerated().map { ($1.id, Int32($0)) })

        let changed = SubsonicSongTable.changedRowIDs(from: before, index: index, to: after)

        #expect(changed == [after[1].id])
    }
}
