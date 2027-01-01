import Foundation
import GRDB
import SQLite3

// MARK: - LibraryHygieneReport

/// Library-hygiene findings for the Library Summary window (#373): tagging
/// and file problems a user can actually act on. All values are structured
/// data; user-facing prose is the UI layer's job (localization boundary).
public struct LibraryHygieneReport: Equatable, Sendable {
    /// An album whose enabled tracks skip one or more track numbers.
    public struct TrackGapAlbum: Equatable, Sendable, Identifiable {
        public let id: Int64
        public let albumTitle: String
        public let albumArtistName: String?
        /// Missing positions across all discs, ascending, capped by
        /// ``LibraryHygieneReport/maxExamples``.
        public let missingTrackNumbers: [Int]
    }

    /// A track whose year is implausible or disagrees with its album's year.
    public struct SuspiciousYearTrack: Equatable, Sendable, Identifiable {
        public let id: Int64
        public let trackTitle: String
        /// Navigation target for the offender row, when the track has one.
        public let albumID: Int64?
        public let albumTitle: String?
        public let year: Int
        /// The album's year when the problem is a disagreement, else `nil`.
        public let albumYear: Int?
    }

    /// A normalized album title that exists as several album rows with
    /// different album artists, at least one of them a one-or-two-track
    /// shard: the classic exploded-album symptom. Same-titled albums by
    /// genuinely different artists (every variant substantial) are not
    /// flagged.
    public struct SplitAlbumGroup: Equatable, Sendable, Identifiable {
        public var id: String {
            self.title
        }

        public let title: String
        public let variantCount: Int
        /// How many variants have two or fewer enabled tracks.
        public let shardCount: Int
        /// The variant with the most tracks: the navigation target that lands
        /// the user on the substantial copy rather than a shard.
        public let primaryAlbumID: Int64
    }

    /// A track row whose file has vanished (the scanner marked it disabled).
    public struct MissingFileTrack: Equatable, Sendable, Identifiable {
        public let id: Int64
        public let trackTitle: String
        /// Navigation target for the offender row, when the track has one.
        public let albumID: Int64?
        public let fileURL: String
    }

    /// Offender lists are capped at this many rows; the `*Count` fields carry
    /// the uncapped totals.
    public static let maxExamples = 50

    /// Albums with at least one enabled track (the completeness denominator).
    public let albumCount: Int
    public let albumsMissingArtwork: Int
    public let albumsMissingYear: Int
    public let albumsMissingMusicBrainzID: Int
    /// Albums whose art is smaller than `lowResolutionArtEdge` on its longest
    /// side. Art with unknown dimensions is not counted. Advisory: not part of
    /// `isClean`, since old rips legitimately carry small thumbnails.
    public let albumsLowResolutionArt: Int
    /// Longest-side pixel size below which cover art counts as low resolution.
    public static let lowResolutionArtEdge = 500

    public let trackGapAlbumCount: Int
    public let trackGapAlbums: [TrackGapAlbum]

    public let suspiciousYearCount: Int
    public let suspiciousYearTracks: [SuspiciousYearTrack]

    public let splitAlbumCount: Int
    public let splitAlbums: [SplitAlbumGroup]

    public let missingFileCount: Int
    public let missingFiles: [MissingFileTrack]

    /// True when every detector came back clean.
    public var isClean: Bool {
        self.albumsMissingArtwork == 0 && self.albumsMissingYear == 0
            && self.albumsMissingMusicBrainzID == 0 && self.trackGapAlbumCount == 0
            && self.suspiciousYearCount == 0 && self.splitAlbumCount == 0
            && self.missingFileCount == 0
    }
}

// MARK: - Hygiene queries

/// The Library Hygiene detectors (#373), split from the summary counts so
/// each file stays focused.
public extension LibraryStatsRepository {
    /// Runs every hygiene detector in one read transaction using a single
    /// `sqlite3_step` scan over `tracks` (handling both enabled and disabled
    /// rows) and one lightweight scan over `albums`.
    func fetchHygiene() async throws -> LibraryHygieneReport {
        let maxYear = Calendar.current.component(.year, from: Date()) + 1
        return try await self.database.read { db in
            try Self.computeHygiene(db, maxYear: maxYear)
        }
    }
}

private extension LibraryStatsRepository {
    /// Years earlier than this are treated as tagging junk (0, 190, 1900
    /// placeholders); commercial recordings barely predate it.
    static let earliestPlausibleYear = 1900

    struct AlbumMeta {
        let id: Int64
        let title: String
        let artistID: Int64?
        let artistName: String?
        let year: Int?
        let missingArt: Bool
        let missingYear: Bool
        let missingMBID: Bool
        let lowResArt: Bool

        // Mutable per-album accumulators populated during the single tracks scan
        var enabledTrackCount = 0
        var disc1Mask: UInt64 = 0
        var disc1Max = 0
        var extraDiscs: [Int: Set<Int>]?

        @inline(__always)
        mutating func recordTrackNumber(disc: Int, number: Int) {
            if disc == 1, number >= 1, number <= 64 {
                self.disc1Mask |= 1 << (number - 1)
                if number > self.disc1Max {
                    self.disc1Max = number
                }
            } else {
                if self.extraDiscs == nil {
                    self.extraDiscs = [:]
                }
                self.extraDiscs?[disc, default: []].insert(number)
            }
        }
    }

    private struct HygieneState {
        let denseAlbumLimit: Int
        let limit: Int
        let minYear: Int
        let maxYear: Int
        var albumIdxDense: [Int]
        var albumIdxOverflow: [Int64: Int] = [:]
        var albums: [AlbumMeta] = []
        var suspiciousCount = 0
        var suspiciousTop: [LibraryHygieneReport.SuspiciousYearTrack] = []
        var suspiciousYearCutoff = Int.max
        var missingCount = 0
        var missingTop: [LibraryHygieneReport.MissingFileTrack] = []
    }

    static func computeHygiene(_ db: GRDB.Database, maxYear: Int) throws -> LibraryHygieneReport {
        let maxAlbumHint = try Self.maxRowID(db, table: "albums")
        let denseLimit = min(max(maxAlbumHint + 1, 64), 500_001)
        var state = HygieneState(
            denseAlbumLimit: denseLimit,
            limit: LibraryHygieneReport.maxExamples,
            minYear: Self.earliestPlausibleYear,
            maxYear: maxYear,
            albumIdxDense: Array(repeating: -1, count: denseLimit)
        )
        state.albums.reserveCapacity(maxAlbumHint)
        state.suspiciousTop.reserveCapacity(state.limit + 1)
        state.missingTop.reserveCapacity(state.limit + 1)

        try Self.loadHygieneAlbums(db, into: &state)
        try Self.forEachRow(
            db,
            sql: "SELECT id, disabled, album_id, disc_number, track_number, year, title, file_url FROM tracks"
        ) { stmt in
            Self.ingestHygieneTrackRow(stmt, into: &state)
        }
        return Self.finalizeHygieneReport(from: state)
    }

    private static func loadHygieneAlbums(_ db: GRDB.Database, into state: inout HygieneState) throws {
        let lowResEdge = LibraryHygieneReport.lowResolutionArtEdge
        try Self.forEachRow(
            db,
            sql: """
            SELECT albums.id, albums.title, albums.album_artist_id, artists.name,
                   albums.year, albums.cover_art_hash, albums.cover_art_path,
                   albums.musicbrainz_release_group_id, albums.musicbrainz_release_id,
                   cover_art.width, cover_art.height
            FROM albums
            LEFT JOIN cover_art ON cover_art.hash = albums.cover_art_hash
            LEFT JOIN artists ON artists.id = albums.album_artist_id
            ORDER BY albums.id ASC
            """
        ) { stmt in
            let id = sqlite3_column_int64(stmt, 0)
            let width = Self.columnOptionalInt(stmt, 9)
            let height = Self.columnOptionalInt(stmt, 10)
            let lowRes = (width != nil && height != nil) ? max(width ?? 0, height ?? 0) < lowResEdge : false
            let missingArt = sqlite3_column_type(stmt, 5) == SQLITE_NULL && sqlite3_column_type(stmt, 6) == SQLITE_NULL
            let year = Self.columnOptionalInt(stmt, 4)
            let missingMBID = sqlite3_column_type(stmt, 7) == SQLITE_NULL && sqlite3_column_type(stmt, 8) == SQLITE_NULL
            let idx = state.albums.count
            state.albums.append(AlbumMeta(
                id: id,
                title: Self.columnString(stmt, 1),
                artistID: Self.columnOptionalInt64(stmt, 2),
                artistName: Self.columnOptionalString(stmt, 3),
                year: year,
                missingArt: missingArt,
                missingYear: year == nil,
                missingMBID: missingMBID,
                lowResArt: lowRes
            ))
            if id >= 0, id < Int64(state.denseAlbumLimit) {
                state.albumIdxDense[Int(id)] = idx
            } else {
                state.albumIdxOverflow[id] = idx
            }
        }
    }

    private static func ingestHygieneTrackRow(_ stmt: OpaquePointer, into state: inout HygieneState) {
        let disabledValue: Double
        switch sqlite3_column_type(stmt, 1) {
        case SQLITE_INTEGER:
            disabledValue = Double(sqlite3_column_int64(stmt, 1))

        case SQLITE_FLOAT:
            disabledValue = sqlite3_column_double(stmt, 1)

        default:
            return
        }
        if disabledValue == 1 {
            Self.recordMissingFile(stmt, into: &state)
            return
        }
        guard disabledValue == 0 else { return }

        var albumYear: Int?
        var albumTitle: String?
        let albumID = Self.columnOptionalInt64(stmt, 2)
        if let albumID {
            let aIdx = (albumID >= 0 && albumID < Int64(state.denseAlbumLimit))
                ? state.albumIdxDense[Int(albumID)]
                : (state.albumIdxOverflow[albumID] ?? -1)
            if aIdx >= 0 {
                state.albums[aIdx].enabledTrackCount &+= 1
                albumYear = state.albums[aIdx].year
                albumTitle = state.albums[aIdx].title
                if sqlite3_column_type(stmt, 4) != SQLITE_NULL {
                    let trackNum = Int(sqlite3_column_int64(stmt, 4))
                    if trackNum > 0 {
                        let disc = sqlite3_column_type(stmt, 3) != SQLITE_NULL ? Int(sqlite3_column_int64(stmt, 3)) : 1
                        state.albums[aIdx].recordTrackNumber(disc: disc, number: trackNum)
                    }
                }
            }
        }
        Self.recordSuspiciousYearIfNeeded(stmt, albumID: albumID, albumTitle: albumTitle, albumYear: albumYear, into: &state)
    }

    private static func recordMissingFile(_ stmt: OpaquePointer, into state: inout HygieneState) {
        state.missingCount &+= 1
        let title = Self.columnString(stmt, 6)
        guard state.missingTop.count < state.limit || Self.binaryPrecedes(title, state.missingTop[state.limit - 1].trackTitle) else {
            return
        }
        let row = LibraryHygieneReport.MissingFileTrack(
            id: sqlite3_column_int64(stmt, 0),
            trackTitle: title,
            albumID: Self.columnOptionalInt64(stmt, 2),
            fileURL: Self.columnString(stmt, 7)
        )
        var insertAt = state.missingTop.count
        while insertAt > 0, Self.binaryPrecedes(title, state.missingTop[insertAt - 1].trackTitle) {
            insertAt &-= 1
        }
        state.missingTop.insert(row, at: insertAt)
        if state.missingTop.count > state.limit {
            state.missingTop.removeLast()
        }
    }

    private static func recordSuspiciousYearIfNeeded(
        _ stmt: OpaquePointer,
        albumID: Int64?,
        albumTitle: String?,
        albumYear: Int?,
        into state: inout HygieneState
    ) {
        guard sqlite3_column_type(stmt, 5) != SQLITE_NULL else { return }
        let year = Int(sqlite3_column_int64(stmt, 5))
        let disagreesWithAlbum = albumYear.map { year != $0 } ?? false
        guard year < state.minYear || year > state.maxYear || disagreesWithAlbum else { return }
        state.suspiciousCount &+= 1
        guard state.suspiciousTop.count < state.limit || year <= state.suspiciousYearCutoff else { return }
        let title = Self.columnString(stmt, 6)
        if state.suspiciousTop.count >= state.limit {
            let last = state.suspiciousTop[state.limit - 1]
            guard year < last.year || (year == last.year && Self.binaryPrecedes(title, last.trackTitle)) else { return }
        }
        let row = LibraryHygieneReport.SuspiciousYearTrack(
            id: sqlite3_column_int64(stmt, 0),
            trackTitle: title,
            albumID: albumID,
            albumTitle: albumTitle,
            year: year,
            albumYear: albumYear == year ? nil : albumYear
        )
        var insertAt = state.suspiciousTop.count
        while insertAt > 0 {
            let prev = state.suspiciousTop[insertAt - 1]
            if year < prev.year || (year == prev.year && Self.binaryPrecedes(title, prev.trackTitle)) {
                insertAt &-= 1
            } else {
                break
            }
        }
        state.suspiciousTop.insert(row, at: insertAt)
        if state.suspiciousTop.count > state.limit {
            state.suspiciousTop.removeLast()
        }
        if state.suspiciousTop.count == state.limit {
            state.suspiciousYearCutoff = state.suspiciousTop[state.limit - 1].year
        }
    }

    private struct SplitVariant {
        let albumID: Int64
        let artistID: Int64?
        let trackCount: Int
    }

    private static func finalizeHygieneReport(from state: HygieneState) -> LibraryHygieneReport {
        var albumCount = 0
        var noArt = 0
        var noYear = 0
        var noMBID = 0
        var lowResArt = 0
        var gapOffenders: [LibraryHygieneReport.TrackGapAlbum] = []
        var splitGroups: [String: (display: String, variants: [SplitVariant])] = [:]
        for album in state.albums where album.enabledTrackCount > 0 {
            albumCount &+= 1
            noArt &+= album.missingArt ? 1 : 0
            noYear &+= album.missingYear ? 1 : 0
            noMBID &+= album.missingMBID ? 1 : 0
            lowResArt &+= album.lowResArt ? 1 : 0
            if let missing = Self.missingTrackNumbers(for: album, limit: state.limit), !missing.isEmpty {
                gapOffenders.append(.init(
                    id: album.id,
                    albumTitle: album.title,
                    albumArtistName: album.artistName,
                    missingTrackNumbers: missing
                ))
            }
            if !album.title.isEmpty {
                let key = album.title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                splitGroups[key, default: (album.title, [])].variants.append(
                    SplitVariant(albumID: album.id, artistID: album.artistID, trackCount: album.enabledTrackCount)
                )
            }
        }
        gapOffenders.sort { ($0.missingTrackNumbers.count, $0.albumTitle) > ($1.missingTrackNumbers.count, $1.albumTitle) }
        let splitOffenders = Self.collectSplitAlbums(from: splitGroups)
        return LibraryHygieneReport(
            albumCount: albumCount,
            albumsMissingArtwork: noArt,
            albumsMissingYear: noYear,
            albumsMissingMusicBrainzID: noMBID,
            albumsLowResolutionArt: lowResArt,
            trackGapAlbumCount: gapOffenders.count,
            trackGapAlbums: Array(gapOffenders.prefix(state.limit)),
            suspiciousYearCount: state.suspiciousCount,
            suspiciousYearTracks: state.suspiciousTop,
            splitAlbumCount: splitOffenders.count,
            splitAlbums: Array(splitOffenders.prefix(state.limit)),
            missingFileCount: state.missingCount,
            missingFiles: state.missingTop
        )
    }

    private static func collectSplitAlbums(
        from splitGroups: [String: (display: String, variants: [SplitVariant])]
    ) -> [LibraryHygieneReport.SplitAlbumGroup] {
        var splitOffenders: [LibraryHygieneReport.SplitAlbumGroup] = []
        for (_, group) in splitGroups where group.variants.count >= 2 && Set(group.variants.map { $0.artistID ?? -1 }).count >= 2 {
            let shards = group.variants.count { $0.trackCount <= 2 }
            if shards >= 1, let primary = group.variants.max(by: { $0.trackCount < $1.trackCount }) {
                splitOffenders.append(.init(
                    title: group.display,
                    variantCount: group.variants.count,
                    shardCount: shards,
                    primaryAlbumID: primary.albumID
                ))
            }
        }
        return splitOffenders.sorted { ($0.variantCount, $0.title) > ($1.variantCount, $1.title) }
    }

    @inline(__always)
    static func missingTrackNumbers(for album: AlbumMeta, limit: Int) -> [Int]? {
        // Ultra-fast branchless bitmask path for single-disc albums with track numbers 1...64.
        if album.extraDiscs == nil {
            let count = album.disc1Mask.nonzeroBitCount
            guard count >= 2 else { return nil }
            let fullMask: UInt64 = album.disc1Max == 64 ? ~0 : ((UInt64(1) << album.disc1Max) - 1)
            var missingMask = fullMask & ~album.disc1Mask
            if missingMask == 0 {
                return nil
            }
            var missing: [Int] = []
            while missingMask != 0, missing.count < limit {
                let bit = missingMask.trailingZeroBitCount
                missing.append(bit + 1)
                missingMask &= missingMask &- 1
            }
            return missing
        }

        // General path for multi-disc albums or track numbers > 64.
        var byDisc = album.extraDiscs ?? [:]
        if album.disc1Mask != 0 {
            var set1 = byDisc[1] ?? Set<Int>()
            var remainingMask = album.disc1Mask
            while remainingMask != 0 {
                let bit = remainingMask.trailingZeroBitCount
                set1.insert(bit + 1)
                remainingMask &= remainingMask &- 1
            }
            byDisc[1] = set1
        }
        return Self.collectMissingNumbers(byDisc: byDisc, limit: limit)
    }

    private static func collectMissingNumbers(byDisc: [Int: Set<Int>], limit: Int) -> [Int]? {
        guard byDisc.values.reduce(0, { $0 + $1.count }) >= 2 else { return nil }
        var missing: [Int] = []
        for (_, numbers) in byDisc.sorted(by: { $0.key < $1.key }) {
            guard let top = numbers.max() else { continue }
            for num in 1 ... top where !numbers.contains(num) {
                missing.append(num)
                if missing.count >= limit {
                    return missing
                }
            }
        }
        return missing.isEmpty ? nil : missing
    }
}
