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
        var enabledTrackCount: Int = 0
        var disc1Mask: UInt64 = 0
        var disc1Max: Int = 0
        var extraDiscs: [Int: Set<Int>]?

        @inline(__always)
        mutating func recordTrackNumber(disc: Int, number: Int) {
            if disc == 1, number >= 1, number <= 64 {
                self.disc1Mask |= 1 << (number - 1)
                if number > self.disc1Max { self.disc1Max = number }
            } else {
                if self.extraDiscs == nil { self.extraDiscs = [:] }
                self.extraDiscs?[disc, default: []].insert(number)
            }
        }
    }

    // swiftlint:disable function_body_length
    static func computeHygiene(_ db: GRDB.Database, maxYear: Int) throws -> LibraryHygieneReport {
        let lowResEdge = LibraryHygieneReport.lowResolutionArtEdge
        let maxAlbumHint = try Self.maxRowID(db, table: "albums")
        let denseAlbumLimit = min(max(maxAlbumHint + 1, 64), 500_001)
        var albumIdxDense = Array(repeating: -1, count: denseAlbumLimit)
        var albumIdxOverflow: [Int64: Int] = [:]
        var albums: [AlbumMeta] = []
        albums.reserveCapacity(maxAlbumHint)

        // 1. Single scan of albums + cover_art + artists (preserves albums.id order).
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
            let w = Self.columnOptionalInt(stmt, 9)
            let h = Self.columnOptionalInt(stmt, 10)
            let lowRes = if let w, let h { max(w, h) < lowResEdge } else { false }
            let missingArt = sqlite3_column_type(stmt, 5) == SQLITE_NULL
                && sqlite3_column_type(stmt, 6) == SQLITE_NULL
            let year = Self.columnOptionalInt(stmt, 4)
            let missingMBID = sqlite3_column_type(stmt, 7) == SQLITE_NULL
                && sqlite3_column_type(stmt, 8) == SQLITE_NULL

            let idx = albums.count
            albums.append(AlbumMeta(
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
            if id >= 0, id < Int64(denseAlbumLimit) {
                albumIdxDense[Int(id)] = idx
            } else {
                albumIdxOverflow[id] = idx
            }
        }

        // 2. Single scan over ALL tracks (enabled=0 AND disabled=1 in one pass).
        let minYear = Self.earliestPlausibleYear
        let limit = LibraryHygieneReport.maxExamples

        var suspiciousCount = 0
        var suspiciousTop: [LibraryHygieneReport.SuspiciousYearTrack] = []
        suspiciousTop.reserveCapacity(limit + 1)
        var suspiciousYearCutoff = Int.max

        var missingCount = 0
        var missingTop: [LibraryHygieneReport.MissingFileTrack] = []
        missingTop.reserveCapacity(limit + 1)

        try Self.forEachRow(
            db,
            sql: "SELECT id, disabled, album_id, disc_number, track_number, year, title, file_url FROM tracks"
        ) { stmt in
            let disabled = sqlite3_column_type(stmt, 1) != SQLITE_NULL ? sqlite3_column_int64(stmt, 1) : 0
            if disabled == 1 {
                missingCount &+= 1
                let title = Self.columnString(stmt, 6)
                if missingTop.count < limit || Self.binaryPrecedes(title, missingTop[limit - 1].trackTitle) {
                    let row = LibraryHygieneReport.MissingFileTrack(
                        id: sqlite3_column_int64(stmt, 0),
                        trackTitle: title,
                        albumID: Self.columnOptionalInt64(stmt, 2),
                        fileURL: Self.columnString(stmt, 7)
                    )
                    // Insert keeping sorted by title ASC (BINARY collation).
                    var insertAt = missingTop.count
                    while insertAt > 0, Self.binaryPrecedes(title, missingTop[insertAt - 1].trackTitle) {
                        insertAt &-= 1
                    }
                    missingTop.insert(row, at: insertAt)
                    if missingTop.count > limit {
                        missingTop.removeLast()
                    }
                }
                return
            }
            guard disabled == 0 else { return }

            var albumYear: Int?
            var albumTitle: String?
            let albumID = Self.columnOptionalInt64(stmt, 2)
            if let albumID {
                let aIdx: Int
                if albumID >= 0, albumID < Int64(denseAlbumLimit) {
                    aIdx = albumIdxDense[Int(albumID)]
                } else {
                    aIdx = albumIdxOverflow[albumID] ?? -1
                }
                if aIdx >= 0 {
                    albums[aIdx].enabledTrackCount &+= 1
                    albumYear = albums[aIdx].year
                    albumTitle = albums[aIdx].title
                    if sqlite3_column_type(stmt, 4) != SQLITE_NULL {
                        let n = Int(sqlite3_column_int64(stmt, 4))
                        if n > 0 {
                            let disc = sqlite3_column_type(stmt, 3) != SQLITE_NULL
                                ? Int(sqlite3_column_int64(stmt, 3))
                                : 1
                            albums[aIdx].recordTrackNumber(disc: disc, number: n)
                        }
                    }
                }
            }

            if sqlite3_column_type(stmt, 5) != SQLITE_NULL {
                let year = Int(sqlite3_column_int64(stmt, 5))
                let isSuspicious = year < minYear || year > maxYear
                    || (albumYear != nil && year != albumYear!)
                if isSuspicious {
                    suspiciousCount &+= 1
                    if suspiciousTop.count < limit || year <= suspiciousYearCutoff {
                        let title = Self.columnString(stmt, 6)
                        var shouldInsert = suspiciousTop.count < limit
                        if !shouldInsert {
                            let last = suspiciousTop[limit - 1]
                            shouldInsert = year < last.year
                                || (year == last.year && Self.binaryPrecedes(title, last.trackTitle))
                        }
                        if shouldInsert {
                            let row = LibraryHygieneReport.SuspiciousYearTrack(
                                id: sqlite3_column_int64(stmt, 0),
                                trackTitle: title,
                                albumID: albumID,
                                albumTitle: albumTitle,
                                year: year,
                                albumYear: albumYear == year ? nil : albumYear
                            )
                            var insertAt = suspiciousTop.count
                            while insertAt > 0 {
                                let prev = suspiciousTop[insertAt - 1]
                                if year < prev.year || (year == prev.year && Self.binaryPrecedes(title, prev.trackTitle)) {
                                    insertAt &-= 1
                                } else {
                                    break
                                }
                            }
                            suspiciousTop.insert(row, at: insertAt)
                            if suspiciousTop.count > limit {
                                suspiciousTop.removeLast()
                            }
                            if suspiciousTop.count == limit {
                                suspiciousYearCutoff = suspiciousTop[limit - 1].year
                            }
                        }
                    }
                }
            }
        }

        // 3. Roll up completeness, track gaps, and split albums over compact album array.
        var albumCount = 0
        var noArt = 0
        var noYear = 0
        var noMBID = 0
        var lowResArt = 0
        var gapOffenders: [LibraryHygieneReport.TrackGapAlbum] = []

        struct Variant {
            let albumID: Int64
            let artistID: Int64?
            let trackCount: Int
        }
        var splitGroups: [String: (display: String, variants: [Variant])] = [:]

        for album in albums where album.enabledTrackCount > 0 {
            albumCount &+= 1
            if album.missingArt { noArt &+= 1 }
            if album.missingYear { noYear &+= 1 }
            if album.missingMBID { noMBID &+= 1 }
            if album.lowResArt { lowResArt &+= 1 }

            // Track gaps check
            let missing = Self.missingTrackNumbers(for: album, limit: limit)
            if let missing, !missing.isEmpty {
                gapOffenders.append(LibraryHygieneReport.TrackGapAlbum(
                    id: album.id,
                    albumTitle: album.title,
                    albumArtistName: album.artistName,
                    missingTrackNumbers: missing
                ))
            }

            // Split albums grouping (preserving Swift Unicode lowercased + trim)
            if !album.title.isEmpty {
                let key = album.title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                let variant = Variant(
                    albumID: album.id,
                    artistID: album.artistID,
                    trackCount: album.enabledTrackCount
                )
                splitGroups[key, default: (album.title, [])].variants.append(variant)
            }
        }

        gapOffenders.sort {
            ($0.missingTrackNumbers.count, $0.albumTitle) > ($1.missingTrackNumbers.count, $1.albumTitle)
        }

        var splitOffenders: [LibraryHygieneReport.SplitAlbumGroup] = []
        for (_, group) in splitGroups {
            guard group.variants.count >= 2 else { continue }
            let distinctArtists = Set(group.variants.map { $0.artistID ?? -1 })
            guard distinctArtists.count >= 2 else { continue }
            let shards = group.variants.count { $0.trackCount <= 2 }
            guard shards >= 1,
                  let primary = group.variants.max(by: { $0.trackCount < $1.trackCount }) else { continue }
            splitOffenders.append(LibraryHygieneReport.SplitAlbumGroup(
                title: group.display,
                variantCount: group.variants.count,
                shardCount: shards,
                primaryAlbumID: primary.albumID
            ))
        }
        splitOffenders.sort { ($0.variantCount, $0.title) > ($1.variantCount, $1.title) }

        return LibraryHygieneReport(
            albumCount: albumCount,
            albumsMissingArtwork: noArt,
            albumsMissingYear: noYear,
            albumsMissingMusicBrainzID: noMBID,
            albumsLowResolutionArt: lowResArt,
            trackGapAlbumCount: gapOffenders.count,
            trackGapAlbums: Array(gapOffenders.prefix(limit)),
            suspiciousYearCount: suspiciousCount,
            suspiciousYearTracks: suspiciousTop,
            splitAlbumCount: splitOffenders.count,
            splitAlbums: Array(splitOffenders.prefix(limit)),
            missingFileCount: missingCount,
            missingFiles: missingTop
        )
    }

    // swiftlint:enable function_body_length

    @inline(__always)
    static func missingTrackNumbers(for album: AlbumMeta, limit: Int) -> [Int]? {
        // Ultra-fast branchless bitmask path for single-disc albums with track numbers 1...64.
        if album.extraDiscs == nil {
            let count = album.disc1Mask.nonzeroBitCount
            guard count >= 2 else { return nil }
            let fullMask: UInt64 = album.disc1Max == 64 ? ~0 : ((UInt64(1) << album.disc1Max) - 1)
            var missingMask = fullMask & ~album.disc1Mask
            if missingMask == 0 { return nil }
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
            var m = album.disc1Mask
            while m != 0 {
                let bit = m.trailingZeroBitCount
                set1.insert(bit + 1)
                m &= m &- 1
            }
            byDisc[1] = set1
        }
        let totalTracks = byDisc.values.reduce(0) { $0 + $1.count }
        guard totalTracks >= 2 else { return nil }
        var missing: [Int] = []
        for (_, numbers) in byDisc.sorted(by: { $0.key < $1.key }) {
            guard let top = numbers.max() else { continue }
            for n in 1 ... top where !numbers.contains(n) {
                missing.append(n)
                if missing.count >= limit { return missing }
            }
        }
        return missing.isEmpty ? nil : missing
    }

}
