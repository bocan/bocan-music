import AppKit

// MARK: - Column spec

extension TrackTable {
    /// Describes a single table column's identity, sizing, and sort binding.
    struct ColSpec {
        /// The `NSUserInterfaceItemIdentifier` used for the column.
        let id: NSUserInterfaceItemIdentifier
        /// The localised header title.
        let title: String
        /// Minimum column width in points.
        let minWidth: CGFloat
        /// Default column width in points.
        let idealWidth: CGFloat
        /// Maximum column width in points.
        let maxWidth: CGFloat
        /// The sort descriptor key string, or `nil` if not sortable.
        let sortKey: String?
        /// Whether the column starts hidden.
        let hidden: Bool
        /// Text alignment for both the header and body cells.
        var alignment: NSTextAlignment = .left
    }

    /// All columns in display order.  Visibility can be toggled via the header menu.
    static let columnSpecs: [ColSpec] = [
        ColSpec(
            id: .albumArt,
            title: L10n.string("Art"),
            minWidth: 18,
            idealWidth: 32,
            maxWidth: 44,
            sortKey: nil,
            hidden: false
        ),
        ColSpec(
            id: .databaseID,
            title: L10n.string("ID"),
            minWidth: 36,
            idealWidth: 52,
            maxWidth: 72,
            sortKey: "databaseID",
            hidden: false,
            alignment: .right
        ),
        ColSpec(
            id: .title,
            title: L10n.string("Title"),
            minWidth: 140,
            idealWidth: 220,
            maxWidth: 2000,
            sortKey: "title",
            hidden: false
        ),
        ColSpec(
            id: .artist,
            title: L10n.string("Artist"),
            minWidth: 100,
            idealWidth: 160,
            maxWidth: 2000,
            sortKey: "artistName",
            hidden: false
        ),
        ColSpec(
            id: .album,
            title: L10n.string("Album"),
            minWidth: 100,
            idealWidth: 160,
            maxWidth: 2000,
            sortKey: "albumName",
            hidden: false
        ),
        ColSpec(
            id: .year,
            title: L10n.string("Year"),
            minWidth: 48,
            idealWidth: 58,
            maxWidth: 120,
            sortKey: "yearText",
            hidden: false,
            alignment: .right
        ),
        ColSpec(
            id: .genre,
            title: L10n.string("Genre"),
            minWidth: 80,
            idealWidth: 120,
            maxWidth: 2000,
            sortKey: "genre",
            hidden: false
        ),
        ColSpec(
            id: .duration,
            title: L10n.string("Length"),
            minWidth: 48,
            idealWidth: 60,
            maxWidth: 72,
            sortKey: "duration",
            hidden: false,
            alignment: .right
        ),
        ColSpec(
            id: .trackNumber,
            title: L10n.string("Track"),
            minWidth: 28,
            idealWidth: 40,
            maxWidth: 56,
            sortKey: "trackNumber",
            hidden: false,
            alignment: .right
        ),
        ColSpec(
            id: .trackTotal,
            title: L10n.string("Of"),
            minWidth: 28,
            idealWidth: 40,
            maxWidth: 56,
            sortKey: "trackTotal",
            hidden: false,
            alignment: .right
        ),
        ColSpec(
            id: .discNumber,
            title: L10n.string("Disc"),
            minWidth: 28,
            idealWidth: 40,
            maxWidth: 56,
            sortKey: "discNumber",
            hidden: true,
            alignment: .right
        ),
        ColSpec(
            id: .discTotal,
            title: L10n.string("Discs"),
            minWidth: 28,
            idealWidth: 40,
            maxWidth: 56,
            sortKey: "discTotal",
            hidden: true,
            alignment: .right
        ),
        ColSpec(
            id: .playCount,
            title: L10n.string("Plays"),
            minWidth: 36,
            idealWidth: 48,
            maxWidth: 56,
            sortKey: "playCount",
            hidden: false,
            alignment: .right
        ),
        ColSpec(
            id: .rating,
            title: L10n.string("Rating"),
            minWidth: 52,
            idealWidth: 64,
            maxWidth: 72,
            sortKey: "rating",
            hidden: false
        ),
        ColSpec(
            id: .loved,
            title: L10n.string("\u{2665}"),
            minWidth: 24,
            idealWidth: 32,
            maxWidth: 40,
            sortKey: "lovedSortKey",
            hidden: false
        ),
        ColSpec(
            id: .addedAt,
            title: L10n.string("Date Added"),
            minWidth: 72,
            idealWidth: 88,
            maxWidth: 2000,
            sortKey: "addedAt",
            hidden: false
        ),
        ColSpec(
            id: .fileFormat,
            title: L10n.string("Codec"),
            minWidth: 40,
            idealWidth: 52,
            maxWidth: 64,
            sortKey: "fileFormat",
            hidden: false
        ),
        ColSpec(
            id: .bitrate,
            title: L10n.string("Bitrate"),
            minWidth: 64,
            idealWidth: 80,
            maxWidth: 96,
            sortKey: "bitrate",
            hidden: false,
            alignment: .right
        ),
        ColSpec(
            id: .sampleRate,
            title: L10n.string("Sample Rate"),
            minWidth: 64,
            idealWidth: 80,
            maxWidth: 96,
            sortKey: "sampleRate",
            hidden: true,
            alignment: .right
        ),
        ColSpec(
            id: .shuffleExclude,
            title: L10n.string("Shuffle Exclude"),
            minWidth: 48,
            idealWidth: 56,
            maxWidth: 64,
            sortKey: "shuffleSortKey",
            hidden: true
        ),
        ColSpec(
            id: .composer,
            title: L10n.string("Composer"),
            minWidth: 80,
            idealWidth: 140,
            maxWidth: 2000,
            sortKey: "composer",
            hidden: true
        ),
        ColSpec(
            id: .bpm,
            title: L10n.string("BPM"),
            minWidth: 40,
            idealWidth: 52,
            maxWidth: 72,
            sortKey: "bpm",
            hidden: true,
            alignment: .right
        ),
        ColSpec(
            id: .key,
            title: L10n.string("Key"),
            minWidth: 40,
            idealWidth: 56,
            maxWidth: 80,
            sortKey: "key",
            hidden: true
        ),
        ColSpec(
            id: .bitDepth,
            title: L10n.string("Bit Depth"),
            minWidth: 56,
            idealWidth: 64,
            maxWidth: 80,
            sortKey: "bitDepth",
            hidden: true,
            alignment: .right
        ),
        ColSpec(
            id: .channelCount,
            title: L10n.string("Channels"),
            minWidth: 56,
            idealWidth: 64,
            maxWidth: 80,
            sortKey: "channelCount",
            hidden: true
        ),
        ColSpec(
            id: .isLossless,
            title: L10n.string("Lossless"),
            minWidth: 40,
            idealWidth: 52,
            maxWidth: 64,
            sortKey: "isLossless",
            hidden: true
        ),
        ColSpec(
            id: .skipCount,
            title: L10n.string("Skips"),
            minWidth: 36,
            idealWidth: 48,
            maxWidth: 56,
            sortKey: "skipCount",
            hidden: true,
            alignment: .right
        ),
        ColSpec(
            id: .lastPlayedAt,
            title: L10n.string("Last Played"),
            minWidth: 72,
            idealWidth: 88,
            maxWidth: 2000,
            sortKey: "lastPlayedAt",
            hidden: true
        ),
        ColSpec(
            id: .fileSize,
            title: L10n.string("File Size"),
            minWidth: 64,
            idealWidth: 80,
            maxWidth: 96,
            sortKey: "fileSize",
            hidden: true,
            alignment: .right
        ),
        ColSpec(
            id: .fileMtime,
            title: L10n.string("Date Modified"),
            minWidth: 72,
            idealWidth: 88,
            maxWidth: 2000,
            sortKey: "fileMtime",
            hidden: true
        ),
        ColSpec(
            id: .musicBrainzID,
            title: L10n.string("MBID"),
            minWidth: 80,
            idealWidth: 240,
            maxWidth: 320,
            sortKey: "musicBrainzID",
            hidden: true
        ),
    ]
}
