import Foundation
import Persistence

// MARK: - Sort column mapping

extension TracksViewModel {
    /// Builds the `KeyPathComparator` that matches a persisted `(column, order)` pair.
    static func comparator(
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

    static let keyPathToColumn: [AnyKeyPath: TrackSortColumn] = [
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

    /// Reverse of `comparator(for:order:)` for persisting `UIStateV1`.
    static func column(for comparator: KeyPathComparator<TrackRow>) -> TrackSortColumn? {
        self.keyPathToColumn[comparator.keyPath]
    }
}
