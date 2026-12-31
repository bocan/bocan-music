import Foundation
import GRDB
import SQLite3

// MARK: - LibraryStatsRepository Audio Quality resolvers

extension LibraryStatsRepository {
    static func sortedValueSlices(_ counts: [Int: Int]) -> [LibraryAudioQualityReport.ValueSlice] {
        var slices = counts.map { LibraryAudioQualityReport.ValueSlice(value: $0.key, count: $0.value) }
        slices.sort {
            $0.count != $1.count ? $0.count > $1.count : $0.value > $1.value
        }
        return Array(slices.prefix(LibraryHygieneReport.maxExamples))
    }

    static func resolveMixedFormatAlbums(
        _ db: GRDB.Database,
        dense: [AlbumFormatTracker],
        overflow: [Int64: AlbumFormatTracker],
        interner: ASCIILowerInterner
    ) throws -> (total: Int, examples: [LibraryAudioQualityReport.MixedFormatAlbum]) {
        var candidateCount = 0
        for idx in 0 ..< dense.count where dense[idx].distinctCount > 1 {
            candidateCount &+= 1
        }
        for (_, tracker) in overflow where tracker.distinctCount > 1 {
            candidateCount &+= 1
        }
        guard candidateCount > 0 else { return (0, []) }

        var matched = try Self.fetchMixedAlbumRows(db, candidateCount: candidateCount, dense: dense, overflow: overflow)
        matched.sort {
            $0.fmtCount != $1.fmtCount ? $0.fmtCount > $1.fmtCount : Self.binaryPrecedes($0.title, $1.title)
        }
        let examples = matched.prefix(LibraryHygieneReport.maxExamples).map { meta in
            LibraryAudioQualityReport.MixedFormatAlbum(
                id: meta.id,
                albumTitle: meta.title,
                albumArtistName: meta.artistName,
                formats: Self.sortedFormatParts(tracker: meta.tracker, interner: interner)
            )
        }
        return (matched.count, examples)
    }

    private struct MixedMeta {
        let id: Int64
        let title: String
        let artistName: String?
        let fmtCount: Int
        let tracker: AlbumFormatTracker
    }

    private static func fetchMixedAlbumRows(
        _ db: GRDB.Database,
        candidateCount: Int,
        dense: [AlbumFormatTracker],
        overflow: [Int64: AlbumFormatTracker]
    ) throws -> [MixedMeta] {
        var matched: [MixedMeta] = []
        matched.reserveCapacity(candidateCount)
        try Self.forEachRow(
            db,
            sql: """
            SELECT albums.id, albums.title, artists.name
            FROM albums
            LEFT JOIN artists ON artists.id = albums.album_artist_id
            """
        ) { stmt in
            let id = sqlite3_column_int64(stmt, 0)
            let tracker: AlbumFormatTracker? = if id >= 0, id < Int64(dense.count) {
                dense[Int(id)].distinctCount > 1 ? dense[Int(id)] : nil
            } else if let ov = overflow[id], ov.distinctCount > 1 {
                ov
            } else {
                nil
            }
            if let tracker {
                matched.append(MixedMeta(
                    id: id,
                    title: Self.columnString(stmt, 1),
                    artistName: Self.columnOptionalString(stmt, 2),
                    fmtCount: tracker.distinctCount,
                    tracker: tracker
                ))
            }
        }
        return matched
    }

    private static func sortedFormatParts(
        tracker: AlbumFormatTracker,
        interner: ASCIILowerInterner
    ) -> [String] {
        var parts: [String] = []
        for fmtID in tracker.formatIDs() {
            let name = interner.strings[fmtID]
            guard !name.isEmpty else { continue }
            if name.contains(",") {
                parts.append(contentsOf: name.split(separator: ",").map(String.init))
            } else {
                parts.append(name)
            }
        }
        return parts.sorted()
    }

    static func resolveTruePeakOvers(
        _ db: GRDB.Database,
        candidates: [PeakCandidate]
    ) throws -> [LibraryAudioQualityReport.TruePeakOverTrack] {
        guard !candidates.isEmpty else { return [] }
        let sorted = Array(candidates.sorted { $0.peak > $1.peak }.prefix(LibraryHygieneReport.maxExamples))
        let ids = sorted.map(\.id)
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        var byID: [Int64: LibraryAudioQualityReport.TruePeakOverTrack] = [:]
        byID.reserveCapacity(ids.count)
        try Self.forEachRow(
            db,
            sql: """
            SELECT tracks.id, tracks.title, tracks.album_id, albums.title, tracks.replaygain_track_peak
            FROM tracks
            LEFT JOIN albums ON albums.id = tracks.album_id
            WHERE tracks.id IN (\(placeholders))
            """,
            bind: { stmt in
                for (i, id) in ids.enumerated() {
                    try Self.bindInt64(stmt, Int32(i + 1), id)
                }
            },
            onRow: { stmt in
                let id = sqlite3_column_int64(stmt, 0)
                guard sqlite3_column_type(stmt, 4) != SQLITE_NULL else { return }
                byID[id] = LibraryAudioQualityReport.TruePeakOverTrack(
                    id: id,
                    trackTitle: Self.columnString(stmt, 1),
                    albumID: Self.columnOptionalInt64(stmt, 2),
                    albumTitle: Self.columnOptionalString(stmt, 3),
                    truePeakLinear: sqlite3_column_double(stmt, 4)
                )
            }
        )
        return sorted.compactMap { byID[$0.id] }
    }

    static func resolveSuspectedTranscodes(
        _ db: GRDB.Database,
        candidates: [SuspectCandidate]
    ) throws -> [LibraryAudioQualityReport.SuspectedTranscodeTrack] {
        guard !candidates.isEmpty else { return [] }
        let limit = LibraryHygieneReport.maxExamples
        guard let finalists = Self.suspectFinalists(candidates, limit: limit) else {
            return try Self.fetchSuspectedTranscodes(db, limit: limit)
        }
        var rows: [(row: LibraryAudioQualityReport.SuspectedTranscodeTrack, confIsNil: Bool)] = []
        rows.reserveCapacity(finalists.count)
        try Self.forEachIDChunk(
            db,
            ids: finalists.map(\.id),
            sqlBuilder: { placeholders in
                """
                SELECT tracks.id, tracks.title, tracks.album_id, albums.title,
                       tracks.provenance_confidence, tracks.provenance_shelf_hz
                FROM tracks
                LEFT JOIN albums ON albums.id = tracks.album_id
                WHERE tracks.id IN (\(placeholders))
                """
            },
            onRow: { stmt in
                let conf = Self.columnOptionalDouble(stmt, 4)
                rows.append((
                    row: LibraryAudioQualityReport.SuspectedTranscodeTrack(
                        id: sqlite3_column_int64(stmt, 0),
                        trackTitle: Self.columnString(stmt, 1),
                        albumID: Self.columnOptionalInt64(stmt, 2),
                        albumTitle: Self.columnOptionalString(stmt, 3),
                        confidence: conf ?? 0,
                        shelfFrequencyHz: Self.columnOptionalInt(stmt, 5)
                    ),
                    confIsNil: conf == nil
                ))
            }
        )
        rows.sort {
            switch ($0.confIsNil, $1.confIsNil) {
            case (false, false):
                if $0.row.confidence != $1.row.confidence {
                    return $0.row.confidence > $1.row.confidence
                }

            case (false, true):
                return true

            case (true, false):
                return false

            case (true, true):
                break
            }
            return Self.binaryPrecedes($0.row.trackTitle, $1.row.trackTitle)
        }
        return rows.prefix(limit).map(\.row)
    }

    private static func suspectFinalists(_ candidates: [SuspectCandidate], limit: Int) -> [SuspectCandidate]? {
        guard candidates.count > limit else { return candidates }
        let sorted = candidates.sorted {
            switch ($0.confidence, $1.confidence) {
            case let (lhs?, rhs?):
                lhs > rhs

            case (_?, nil):
                true

            case (nil, _?):
                false

            case (nil, nil):
                $0.id < $1.id
            }
        }
        guard let cutoff = sorted[limit - 1].confidence else { return nil }
        return sorted.filter { ($0.confidence ?? -Double.infinity) >= cutoff }
    }

    /// Bounded query for the case where many suspects have NULL confidence and
    /// title order decides which rows make the list.
    private static func fetchSuspectedTranscodes(
        _ db: GRDB.Database,
        limit: Int
    ) throws -> [LibraryAudioQualityReport.SuspectedTranscodeTrack] {
        var result: [LibraryAudioQualityReport.SuspectedTranscodeTrack] = []
        try Self.forEachRow(
            db,
            sql: """
            SELECT tracks.id, tracks.title, tracks.album_id, albums.title,
                   tracks.provenance_confidence, tracks.provenance_shelf_hz
            FROM tracks
            LEFT JOIN albums ON albums.id = tracks.album_id
            WHERE tracks.disabled = 0 AND tracks.provenance_suspected = 1
            ORDER BY tracks.provenance_confidence DESC, tracks.title ASC
            LIMIT \(limit)
            """
        ) { stmt in
            result.append(LibraryAudioQualityReport.SuspectedTranscodeTrack(
                id: sqlite3_column_int64(stmt, 0),
                trackTitle: Self.columnString(stmt, 1),
                albumID: Self.columnOptionalInt64(stmt, 2),
                albumTitle: Self.columnOptionalString(stmt, 3),
                confidence: sqlite3_column_type(stmt, 4) != SQLITE_NULL ? sqlite3_column_double(stmt, 4) : 0,
                shelfFrequencyHz: Self.columnOptionalInt(stmt, 5)
            ))
        }
        return result
    }
}
