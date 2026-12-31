import AppKit
import Library

// MARK: - Column identifiers

extension NSUserInterfaceItemIdentifier {
    static let albumArt = NSUserInterfaceItemIdentifier("col.albumArt")
    static let databaseID = NSUserInterfaceItemIdentifier("col.databaseID")
    static let trackNumber = NSUserInterfaceItemIdentifier("col.trackNumber")
    static let trackTotal = NSUserInterfaceItemIdentifier("col.trackTotal")
    static let discNumber = NSUserInterfaceItemIdentifier("col.discNumber")
    static let discTotal = NSUserInterfaceItemIdentifier("col.discTotal")
    static let title = NSUserInterfaceItemIdentifier("col.title")
    static let artist = NSUserInterfaceItemIdentifier("col.artist")
    static let album = NSUserInterfaceItemIdentifier("col.album")
    static let year = NSUserInterfaceItemIdentifier("col.year")
    static let genre = NSUserInterfaceItemIdentifier("col.genre")
    static let duration = NSUserInterfaceItemIdentifier("col.duration")
    static let playCount = NSUserInterfaceItemIdentifier("col.playCount")
    static let rating = NSUserInterfaceItemIdentifier("col.rating")
    static let addedAt = NSUserInterfaceItemIdentifier("col.addedAt")
    static let fileFormat = NSUserInterfaceItemIdentifier("col.fileFormat")
    static let bitrate = NSUserInterfaceItemIdentifier("col.bitrate")
    static let sampleRate = NSUserInterfaceItemIdentifier("col.sampleRate")
    static let shuffleExclude = NSUserInterfaceItemIdentifier("col.shuffleExclude")
    static let loved = NSUserInterfaceItemIdentifier("col.loved")
    static let composer = NSUserInterfaceItemIdentifier("col.composer")
    static let bpm = NSUserInterfaceItemIdentifier("col.bpm")
    static let key = NSUserInterfaceItemIdentifier("col.key")
    static let bitDepth = NSUserInterfaceItemIdentifier("col.bitDepth")
    static let channelCount = NSUserInterfaceItemIdentifier("col.channelCount")
    static let isLossless = NSUserInterfaceItemIdentifier("col.isLossless")
    static let skipCount = NSUserInterfaceItemIdentifier("col.skipCount")
    static let lastPlayedAt = NSUserInterfaceItemIdentifier("col.lastPlayedAt")
    static let fileSize = NSUserInterfaceItemIdentifier("col.fileSize")
    static let fileMtime = NSUserInterfaceItemIdentifier("col.fileMtime")
    static let musicBrainzID = NSUserInterfaceItemIdentifier("col.musicBrainzID")
}

// MARK: - TrackTable static helpers

extension TrackTable {
    /// Adds every spec'd column. `autosaveName` arrives as a parameter because
    /// the table's own `autosaveName` must stay unset until the columns exist
    /// (arming it earlier breaks order/width restore; see `makeNSView`).
    static func addColumns(to tableView: NSTableView, sortable: Bool, autosaveName: String) {
        for spec in columnSpecs {
            let col = NSTableColumn(identifier: spec.id)
            col.title = spec.title
            col.headerCell.title = spec.title
            col.headerCell.alignment = spec.alignment
            col.headerCell.setAccessibilityLabel(spec.title)
            col.minWidth = spec.minWidth
            col.width = spec.idealWidth
            col.maxWidth = spec.maxWidth
            col.isHidden = self.savedColumnVisibility(autosaveName: autosaveName, id: spec.id) ?? spec.hidden
            if sortable, let key = spec.sortKey {
                col.sortDescriptorPrototype = NSSortDescriptor(key: key, ascending: true)
            }
            tableView.addTableColumn(col)
        }
    }

    /// Re-asserts the persisted per-column hidden state on top of whatever
    /// `NSTableView`'s autosave restore applied. The header-menu store is the
    /// authority for visibility; autosave owns only order and width.
    static func applySavedVisibility(to tableView: NSTableView, autosaveName: String) {
        for col in tableView.tableColumns {
            if let hidden = self.savedColumnVisibility(autosaveName: autosaveName, id: col.identifier) {
                col.isHidden = hidden
            }
        }
    }

    // MARK: Column visibility persistence

    /// Persists a column's hidden state to UserDefaults so it survives view recreation.
    /// `NSTableView.autosaveTableColumns` only saves width and order, not visibility.
    static func saveColumnVisibility(autosaveName: String, column: NSTableColumn) {
        let key = "bocan.col.hidden.\(autosaveName).\(column.identifier.rawValue)"
        UserDefaults.standard.set(column.isHidden, forKey: key)
    }

    /// Returns the persisted hidden state for a column, or `nil` if not yet saved.
    private static func savedColumnVisibility(
        autosaveName: String,
        id: NSUserInterfaceItemIdentifier
    ) -> Bool? {
        let key = "bocan.col.hidden.\(autosaveName).\(id.rawValue)"
        guard UserDefaults.standard.object(forKey: key) != nil else { return nil }
        return UserDefaults.standard.bool(forKey: key)
    }

    static func buildHeaderMenu(for tableView: NSTableView, coordinator: TrackTableCoordinator) {
        let menu = NSMenu()
        for col in tableView.tableColumns {
            let item = NSMenuItem(
                title: col.title,
                action: #selector(TrackTableCoordinator.toggleColumnVisibility(_:)),
                keyEquivalent: ""
            )
            item.representedObject = col
            item.state = col.isHidden ? .off : .on
            item.target = coordinator
            menu.addItem(item)
        }
        tableView.headerView?.menu = menu
    }

    // MARK: Sort helpers

    /// Every sortable column as its descriptor key and the comparator that
    /// sorts it in a given order. `sortKey(for:)` walks this table; the
    /// inverse mapping below still spells each case out.
    private static let sortKeyTable: [(key: String, make: (SortOrder) -> KeyPathComparator<TrackRow>)] = [
        ("trackNumber", { KeyPathComparator(\TrackRow.trackNumber, order: $0) }),
        ("trackTotal", { KeyPathComparator(\TrackRow.trackTotal, order: $0) }),
        ("discNumber", { KeyPathComparator(\TrackRow.discNumber, order: $0) }),
        ("discTotal", { KeyPathComparator(\TrackRow.discTotal, order: $0) }),
        ("databaseID", { KeyPathComparator(\TrackRow.databaseID, order: $0) }),
        ("title", { KeyPathComparator(\TrackRow.title, comparator: .localizedStandard, order: $0) }),
        ("artistName", { KeyPathComparator(\TrackRow.artistName, comparator: .localizedStandard, order: $0) }),
        ("albumName", { KeyPathComparator(\TrackRow.albumName, comparator: .localizedStandard, order: $0) }),
        ("yearText", { KeyPathComparator(\TrackRow.yearText, comparator: .localizedStandard, order: $0) }),
        ("genre", { KeyPathComparator(\TrackRow.genre, comparator: .localizedStandard, order: $0) }),
        ("duration", { KeyPathComparator(\TrackRow.duration, order: $0) }),
        ("playCount", { KeyPathComparator(\TrackRow.playCount, order: $0) }),
        ("rating", { KeyPathComparator(\TrackRow.rating, order: $0) }),
        ("addedAt", { KeyPathComparator(\TrackRow.addedAt, order: $0) }),
        ("fileFormat", { KeyPathComparator(\TrackRow.fileFormat, comparator: .localizedStandard, order: $0) }),
        ("bitrate", { KeyPathComparator(\TrackRow.bitrate, order: $0) }),
        ("sampleRate", { KeyPathComparator(\TrackRow.sampleRate, order: $0) }),
        ("shuffleSortKey", { KeyPathComparator(\TrackRow.shuffleSortKey, order: $0) }),
        ("lovedSortKey", { KeyPathComparator(\TrackRow.lovedSortKey, order: $0) }),
        ("composer", { KeyPathComparator(\TrackRow.composer, comparator: .localizedStandard, order: $0) }),
        ("bpm", { KeyPathComparator(\TrackRow.bpm, order: $0) }),
        ("key", { KeyPathComparator(\TrackRow.key, comparator: .localizedStandard, order: $0) }),
        ("bitDepth", { KeyPathComparator(\TrackRow.bitDepth, order: $0) }),
        ("channelCount", { KeyPathComparator(\TrackRow.channelCount, order: $0) }),
        ("isLossless", { KeyPathComparator(\TrackRow.isLossless, order: $0) }),
        ("skipCount", { KeyPathComparator(\TrackRow.skipCount, order: $0) }),
        ("lastPlayedAt", { KeyPathComparator(\TrackRow.lastPlayedAt, order: $0) }),
        ("fileSize", { KeyPathComparator(\TrackRow.fileSize, order: $0) }),
        ("fileMtime", { KeyPathComparator(\TrackRow.fileMtime, order: $0) }),
        ("musicBrainzID", {
            KeyPathComparator(\TrackRow.musicBrainzRecordingID, comparator: .localizedStandard, order: $0)
        }),
    ]

    /// The most sort keys a chain carries (ADR-093).
    ///
    /// `NSTableView` accumulates the chain itself on a header click and caps
    /// nothing, so the cap is ours. Five is what the longest sensible chain
    /// needs: a column, then whose it is and from what, then the disc and
    /// track pair that must never be split. Four cut Genre and Year off after
    /// disc, which sorts nothing a reader can see.
    static let maxSortKeys = 5

    /// The sort chain `NSTableView` has built, constrained to what the table
    /// will honour: no key twice, keeping the first occurrence, and no more
    /// than `maxSortKeys` of them.
    ///
    /// AppKit dedupes by key on a header click, so the dedupe here is belt and
    /// braces for that path; it earns its place once a chain is composed from
    /// per-column tie-breakers, which can propose a key the user already chose.
    static func constrainedChain(from descriptors: [NSSortDescriptor]) -> [NSSortDescriptor] {
        var seen = Set<String>()
        let deduped = descriptors.filter { descriptor in
            guard let key = descriptor.key else { return false }
            return seen.insert(key).inserted
        }
        return Array(deduped.prefix(self.maxSortKeys))
    }

    /// Maps a `KeyPathComparator<TrackRow>` to the sort descriptor key string.
    static func sortKey(for comparator: KeyPathComparator<TrackRow>) -> String? {
        let ord = comparator.order
        return Self.sortKeyTable.first { comparator == $0.make(ord) }?.key
    }

    // swiftlint:disable function_body_length
    /// Maps a sort descriptor back to a `KeyPathComparator<TrackRow>`.
    static func comparator(from descriptor: NSSortDescriptor) -> KeyPathComparator<TrackRow>? {
        let order: SortOrder = descriptor.ascending ? .forward : .reverse
        switch descriptor.key {
        case "trackNumber":
            return KeyPathComparator(\TrackRow.trackNumber, order: order)

        case "trackTotal":
            return KeyPathComparator(\TrackRow.trackTotal, order: order)

        case "discNumber":
            return KeyPathComparator(\TrackRow.discNumber, order: order)

        case "discTotal":
            return KeyPathComparator(\TrackRow.discTotal, order: order)

        case "databaseID":
            return KeyPathComparator(\TrackRow.databaseID, order: order)

        case "title":
            return KeyPathComparator(\TrackRow.title, comparator: .localizedStandard, order: order)

        case "artistName":
            return KeyPathComparator(\TrackRow.artistName, comparator: .localizedStandard, order: order)

        case "albumName":
            return KeyPathComparator(\TrackRow.albumName, comparator: .localizedStandard, order: order)

        case "yearText":
            return KeyPathComparator(\TrackRow.yearText, comparator: .localizedStandard, order: order)

        case "genre":
            return KeyPathComparator(\TrackRow.genre, comparator: .localizedStandard, order: order)

        case "duration":
            return KeyPathComparator(\TrackRow.duration, order: order)

        case "playCount":
            return KeyPathComparator(\TrackRow.playCount, order: order)

        case "rating":
            return KeyPathComparator(\TrackRow.rating, order: order)

        case "addedAt":
            return KeyPathComparator(\TrackRow.addedAt, order: order)

        case "fileFormat":
            return KeyPathComparator(\TrackRow.fileFormat, comparator: .localizedStandard, order: order)

        case "bitrate":
            return KeyPathComparator(\TrackRow.bitrate, order: order)

        case "sampleRate":
            return KeyPathComparator(\TrackRow.sampleRate, order: order)

        case "shuffleSortKey":
            return KeyPathComparator(\TrackRow.shuffleSortKey, order: order)

        case "lovedSortKey":
            return KeyPathComparator(\TrackRow.lovedSortKey, order: order)

        case "composer":
            return KeyPathComparator(\TrackRow.composer, comparator: .localizedStandard, order: order)

        case "bpm":
            return KeyPathComparator(\TrackRow.bpm, order: order)

        case "key":
            return KeyPathComparator(\TrackRow.key, comparator: .localizedStandard, order: order)

        case "bitDepth":
            return KeyPathComparator(\TrackRow.bitDepth, order: order)

        case "channelCount":
            return KeyPathComparator(\TrackRow.channelCount, order: order)

        case "isLossless":
            return KeyPathComparator(\TrackRow.isLossless, order: order)

        case "skipCount":
            return KeyPathComparator(\TrackRow.skipCount, order: order)

        case "lastPlayedAt":
            return KeyPathComparator(\TrackRow.lastPlayedAt, order: order)

        case "fileSize":
            return KeyPathComparator(\TrackRow.fileSize, order: order)

        case "fileMtime":
            return KeyPathComparator(\TrackRow.fileMtime, order: order)

        case "musicBrainzID":
            return KeyPathComparator(\TrackRow.musicBrainzRecordingID, comparator: .localizedStandard, order: order)

        default:
            return nil
        }
    }

    // swiftlint:enable function_body_length

    // swiftlint:disable function_body_length
    /// Returns the display string for a column/row combination.
    static func displayValue(for colID: NSUserInterfaceItemIdentifier, row: TrackRow) -> String {
        switch colID {
        case .databaseID:
            return row.databaseID == 0 ? "" : String(row.databaseID)

        case .trackNumber:
            return row.trackNumber == 0 ? "" : String(row.trackNumber)

        case .trackTotal:
            return row.trackTotal == 0 ? "" : String(row.trackTotal)

        case .discNumber:
            return row.discNumber == 0 ? "" : String(row.discNumber)

        case .discTotal:
            return row.discTotal == 0 ? "" : String(row.discTotal)

        case .title:
            return row.title.isEmpty ? L10n.string("Unknown") : row.title

        case .artist:
            return row.artistName

        case .album:
            return row.albumName

        case .year:
            return self.displayYear(yearText: row.yearText, year: row.year)

        case .genre:
            return row.genre

        case .duration:
            return Formatters.duration(row.duration)

        case .playCount:
            return row.playCount == 0 ? "" : String(row.playCount)

        case .rating:
            let n = Formatters.stars(from: row.rating)
            return n > 0 ? String(repeating: "★", count: n) : ""

        case .addedAt:
            return Formatters.shortDate(epochSeconds: row.addedAt)

        case .fileFormat:
            return row.fileFormat

        case .bitrate:
            return row.bitrate > 0 ? L10n.string("\(row.bitrate) kbps") : ""

        case .sampleRate:
            return self.formatSampleRate(row.sampleRate)

        case .loved:
            // Rendered by LoveButtonCell; text fallback for accessibility/copy.
            return row.loved ? "♥" : ""

        case .composer:
            return row.composer

        case .bpm:
            return row.bpm > 0 ? String(format: "%.0f", row.bpm) : ""

        case .key:
            return row.key

        case .bitDepth:
            return row.bitDepth > 0 ? L10n.string("\(row.bitDepth)-bit") : ""

        case .channelCount:
            // The shared label (#525): Mono, Stereo, 5.1, 7.1, else a count.
            // No compact form: the named layouts are as short as the old
            // "N ch", and the layouts that read "4 channels" are rare.
            return row.channelCount > 0 ? ChannelLayoutLabel.text(for: row.channelCount) : ""

        case .isLossless:
            guard row.bitDepth > 0 || !row.fileFormat.isEmpty else { return "" }
            return row.isLossless == 1 ? "✓" : "✗"

        case .skipCount:
            return row.skipCount == 0 ? "" : String(row.skipCount)

        case .lastPlayedAt:
            return Formatters.shortDate(epochSeconds: row.lastPlayedAt)

        case .fileSize:
            return Formatters.fileSize(row.fileSize)

        case .fileMtime:
            return Formatters.shortDate(epochSeconds: row.fileMtime)

        case .musicBrainzID:
            return row.musicBrainzRecordingID

        default:
            return ""
        }
    }

    // swiftlint:enable function_body_length

    static func formatSampleRate(_ hz: Int) -> String {
        guard hz > 0 else { return "" }
        return SampleRateLabel.text(for: hz)
    }

    /// Formats a release year for narrow table cells, collapsing ISO-style date
    /// prefixes like `2024-06-14` or `1980-08` to their four-digit year.
    static func displayYear(yearText: String, year: Int) -> String {
        let trimmed = yearText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 5 {
            let prefix = trimmed.prefix(4)
            let separator = trimmed[trimmed.index(trimmed.startIndex, offsetBy: 4)]
            if prefix.allSatisfy({ $0.isASCII && $0.isNumber }),
               separator == "-" || separator == "/" || separator.isWhitespace {
                return String(prefix)
            }
        }
        if !trimmed.isEmpty {
            return trimmed
        }
        return year > 0 ? String(year) : ""
    }

    /// Maps a column identifier to its visual hierarchy role.
    static func textRole(for colID: NSUserInterfaceItemIdentifier) -> TableAppearance.TextColumnRole {
        switch colID {
        case .title:
            .primary

        case .rating:
            .rating

        case .databaseID, .year, .duration, .trackNumber, .trackTotal, .discNumber,
             .discTotal, .playCount, .bitrate, .sampleRate, .bpm, .bitDepth,
             .skipCount, .fileSize, .addedAt, .lastPlayedAt, .fileMtime:
            .numeric

        default:
            .secondary
        }
    }

    /// Returns the horizontal text alignment configured for `colID`.
    static func textAlignment(for colID: NSUserInterfaceItemIdentifier) -> NSTextAlignment {
        self.columnSpecs.first { $0.id == colID }?.alignment ?? .left
    }
}
