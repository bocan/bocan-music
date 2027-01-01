import Foundation
import GRDB
@testable import Persistence

extension LibraryStatsDifferentialTests {
    static func refSummary(_ db: GRDB.Database) throws -> LibrarySummaryStats {
        let songs = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tracks WHERE disabled = 0") ?? 0
        let albums = try Int
            .fetchOne(db, sql: "SELECT COUNT(DISTINCT album_id) FROM tracks WHERE disabled = 0 AND album_id IS NOT NULL") ?? 0
        let artists = try Int.fetchOne(
            db,
            sql: "SELECT COUNT(DISTINCT artist_id) FROM tracks WHERE disabled = 0 AND artist_id IS NOT NULL"
        ) ?? 0
        let albumArtists = try Int.fetchOne(
            db,
            sql: """
            SELECT COUNT(DISTINCT albums.album_artist_id)
            FROM albums JOIN tracks ON tracks.album_id = albums.id AND tracks.disabled = 0
            WHERE albums.album_artist_id IS NOT NULL
            """
        ) ?? 0
        let duration = try Double.fetchOne(db, sql: "SELECT COALESCE(SUM(duration), 0) FROM tracks WHERE disabled = 0") ?? 0
        return LibrarySummaryStats(
            songCount: songs,
            albumCount: albums,
            artistCount: artists,
            albumArtistCount: albumArtists,
            totalDuration: duration
        )
    }

    static func refCollectionShape(_ db: GRDB.Database, maxYear: Int) throws -> LibraryCollectionShapeReport {
        let minY = 1900
        let yearRows = try Row.fetchAll(
            db,
            sql: "SELECT year, COUNT(*) AS cnt FROM tracks WHERE disabled = 0 AND year >= ? AND year <= ? GROUP BY year ORDER BY year",
            arguments: [minY, maxYear]
        )
        let years = yearRows.compactMap { row -> LibraryCollectionShapeReport.YearCount? in
            guard let year: Int = row["year"] else { return nil }
            return .init(year: year, count: row["cnt"] ?? 0)
        }
        let undated = try Int.fetchOne(
            db,
            sql: "SELECT COUNT(*) FROM tracks WHERE disabled = 0 AND (year IS NULL OR year < ? OR year > ?)",
            arguments: [minY, maxYear]
        ) ?? 0
        let artistCount = try Int.fetchOne(
            db,
            sql: "SELECT COUNT(DISTINCT artist_id) FROM tracks WHERE disabled = 0 AND artist_id IS NOT NULL"
        ) ?? 0
        let singleCount = try Int.fetchOne(
            db,
            sql: """
            SELECT COUNT(*) FROM (
                SELECT artist_id FROM tracks WHERE disabled = 0 AND artist_id IS NOT NULL GROUP BY artist_id HAVING COUNT(*) = 1
            )
            """
        ) ?? 0
        let deepCount = try Self.refDeepArtistCount(db)
        return try LibraryCollectionShapeReport(
            years: years,
            undatedTrackCount: undated,
            decades: Self.refDecades(db, minY: minY, maxYear: maxYear),
            artistCount: artistCount,
            singleTrackArtistCount: singleCount,
            deepArtistCount: deepCount,
            deepestArtists: Self.refDeepestArtists(db),
            longestTrack: Self.refExtremeTrack(db, order: "DESC"),
            shortestTrack: Self.refExtremeTrack(db, order: "ASC"),
            longestAlbum: Self.refLongestAlbum(db),
            albumLengthByDecade: Self.refDecadeAlbumLengths(db, minY: minY, maxYear: maxYear)
        )
    }

    private static func refDeepArtistCount(_ db: GRDB.Database) throws -> Int {
        try Int.fetchOne(
            db,
            sql: """
            SELECT COUNT(*) FROM (
                SELECT albums.album_artist_id FROM albums
                WHERE albums.album_artist_id IS NOT NULL
                  AND EXISTS (SELECT 1 FROM tracks WHERE tracks.album_id = albums.id AND tracks.disabled = 0)
                GROUP BY albums.album_artist_id HAVING COUNT(*) >= ?
            )
            """,
            arguments: [LibraryStatsRepository.deepArtistAlbumThreshold]
        ) ?? 0
    }

    private static func refDecades(_ db: GRDB.Database, minY: Int, maxYear: Int) throws -> [LibraryCollectionShapeReport.DecadeShare] {
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT (year / 10) * 10 AS decade, COUNT(*) AS cnt,
                   COALESCE(SUM(duration), 0) AS owned, COALESCE(SUM(play_duration_total), 0) AS played
            FROM tracks WHERE disabled = 0 AND year >= ? AND year <= ?
            GROUP BY decade ORDER BY decade
            """,
            arguments: [minY, maxYear]
        )
        return rows.compactMap { row in
            guard let decade: Int = row["decade"] else { return nil }
            return .init(decade: decade, trackCount: row["cnt"] ?? 0, ownedSeconds: row["owned"] ?? 0, playedSeconds: row["played"] ?? 0)
        }
    }

    private static func refDeepestArtists(_ db: GRDB.Database) throws -> [LibraryCollectionShapeReport.DeepArtist] {
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT artists.id AS id, artists.name AS name, COUNT(*) AS album_count
            FROM albums JOIN artists ON artists.id = albums.album_artist_id
            WHERE EXISTS (SELECT 1 FROM tracks WHERE tracks.album_id = albums.id AND tracks.disabled = 0)
            GROUP BY albums.album_artist_id ORDER BY album_count DESC, artists.name ASC LIMIT 5
            """
        )
        return rows.compactMap { row in
            guard let id: Int64 = row["id"] else { return nil }
            return .init(id: id, name: row["name"] ?? "", albumCount: row["album_count"] ?? 0)
        }
    }

    private static func refExtremeTrack(_ db: GRDB.Database, order: String) throws -> LibraryCollectionShapeReport.ExtremeTrack? {
        guard let row = try Row.fetchOne(
            db,
            sql: """
            SELECT tracks.id AS id, tracks.title AS title, tracks.album_id AS album_id,
                   albums.title AS album_title, tracks.duration AS duration
            FROM tracks LEFT JOIN albums ON albums.id = tracks.album_id
            WHERE tracks.disabled = 0 AND tracks.duration > 0
            ORDER BY tracks.duration \(order) LIMIT 1
            """
        ), let id: Int64 = row["id"] else { return nil }
        let title: String = row["title"] ?? ""
        let albumID: Int64? = row["album_id"]
        let albumTitle: String? = row["album_title"]
        let duration: Double = row["duration"] ?? 0
        return .init(id: id, trackTitle: title, albumID: albumID, albumTitle: albumTitle, duration: duration)
    }

    private static func refLongestAlbum(_ db: GRDB.Database) throws -> LibraryCollectionShapeReport.ExtremeAlbum? {
        let row = try Row.fetchOne(
            db,
            sql: """
            SELECT albums.id AS id, albums.title AS title, artists.name AS artist_name,
                   SUM(tracks.duration) AS total, COUNT(*) AS cnt
            FROM tracks JOIN albums ON albums.id = tracks.album_id
            LEFT JOIN artists ON artists.id = albums.album_artist_id
            WHERE tracks.disabled = 0 GROUP BY tracks.album_id ORDER BY total DESC LIMIT 1
            """
        )
        return row.flatMap { row in
            guard let id: Int64 = row["id"] else { return nil }
            let title: String = row["title"] ?? ""
            let artistName: String? = row["artist_name"]
            let total: Double = row["total"] ?? 0
            let cnt: Int = row["cnt"] ?? 0
            return .init(id: id, albumTitle: title, albumArtistName: artistName, totalSeconds: total, trackCount: cnt)
        }
    }

    private static func refDecadeAlbumLengths(
        _ db: GRDB.Database,
        minY: Int,
        maxYear: Int
    ) throws -> [LibraryCollectionShapeReport.DecadeAlbumLength] {
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT (albums.year / 10) * 10 AS decade, AVG(album_totals.total) AS avg_seconds, COUNT(*) AS album_count
            FROM (
                SELECT album_id, SUM(duration) AS total FROM tracks
                WHERE disabled = 0 AND album_id IS NOT NULL GROUP BY album_id HAVING COUNT(*) >= ?
            ) AS album_totals
            JOIN albums ON albums.id = album_totals.album_id
            WHERE albums.year >= ? AND albums.year <= ?
            GROUP BY decade ORDER BY decade
            """,
            arguments: [LibraryStatsRepository.minimumAlbumTracksForLength, minY, maxYear]
        )
        return rows.compactMap { row in
            guard let decade: Int = row["decade"] else { return nil }
            return .init(decade: decade, averageSeconds: row["avg_seconds"] ?? 0, albumCount: row["album_count"] ?? 0)
        }
    }

    static func refAudioQuality(_ db: GRDB.Database) throws -> LibraryAudioQualityReport {
        let split = try Row.fetchOne(
            db,
            sql: """
            SELECT COALESCE(SUM(is_lossless = 1), 0) AS lc, COALESCE(SUM(is_lossless = 0), 0) AS yc,
                   COALESCE(SUM(is_lossless IS NULL), 0) AS uc,
                   COALESCE(SUM(CASE WHEN is_lossless = 1 THEN file_size ELSE 0 END), 0) AS lb,
                   COALESCE(SUM(CASE WHEN is_lossless = 0 THEN file_size ELSE 0 END), 0) AS yb,
                   COALESCE(SUM(CASE WHEN is_lossless IS NULL THEN file_size ELSE 0 END), 0) AS ub
            FROM tracks WHERE disabled = 0
            """
        )
        let formatRows = try Row.fetchAll(
            db,
            sql: """
            SELECT LOWER(file_format) AS fmt, COUNT(*) AS cnt, COALESCE(SUM(file_size), 0) AS bytes
            FROM tracks WHERE disabled = 0 GROUP BY LOWER(file_format) ORDER BY cnt DESC, fmt ASC
            """
        )
        let formats = formatRows.compactMap { row -> LibraryAudioQualityReport.FormatSlice? in
            guard let fmt: String = row["fmt"], !fmt.isEmpty else { return nil }
            return .init(format: fmt, count: row["cnt"] ?? 0, bytes: row["bytes"] ?? 0)
        }
        let mixed = try Self.refMixedAlbums(db)
        let overTotal = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tracks WHERE disabled = 0 AND replaygain_track_peak > 1.0") ?? 0
        let unanalysed = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tracks WHERE disabled = 0 AND replaygain_track_peak IS NULL") ?? 0
        let prov = try Self.refProvenance(db)
        return try LibraryAudioQualityReport(
            losslessCount: split?["lc"] ?? 0,
            lossyCount: split?["yc"] ?? 0,
            unknownCount: split?["uc"] ?? 0,
            losslessBytes: split?["lb"] ?? 0,
            lossyBytes: split?["yb"] ?? 0,
            unknownBytes: split?["ub"] ?? 0,
            formats: formats,
            sampleRates: Self.refValueSlices(db, col: "sample_rate", cond: "1 = 1"),
            bitDepths: Self.refValueSlices(db, col: "bit_depth", cond: "1 = 1"),
            lossyBitrates: Self.refValueSlices(db, col: "bitrate", cond: "is_lossless = 0"),
            mixedFormatAlbumCount: mixed.total,
            mixedFormatAlbums: mixed.examples,
            truePeakOverCount: overTotal,
            truePeakOvers: Self.refTruePeakOvers(db),
            unanalysedTrackCount: unanalysed,
            provenanceAnalysedCount: prov?["analysed"] ?? 0,
            provenanceUnanalysedCount: prov?["unanalysed"] ?? 0,
            suspectedTranscodeCount: prov?["suspected"] ?? 0,
            suspectedTranscodes: Self.refSuspects(db)
        )
    }

    private static func refProvenance(_ db: GRDB.Database) throws -> Row? {
        try Row.fetchOne(
            db,
            sql: """
            SELECT COALESCE(SUM(provenance_analysed_at IS NOT NULL), 0) AS analysed,
                   COALESCE(SUM(provenance_analysed_at IS NULL), 0) AS unanalysed,
                   COALESCE(SUM(provenance_suspected = 1), 0) AS suspected
            FROM tracks WHERE disabled = 0 AND is_lossless = 1
            """
        )
    }

    private static func refValueSlices(_ db: GRDB.Database, col: String, cond: String) throws -> [LibraryAudioQualityReport.ValueSlice] {
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT \(col) AS val, COUNT(*) AS cnt FROM tracks
            WHERE disabled = 0 AND \(col) IS NOT NULL AND \(cond)
            GROUP BY \(col) ORDER BY cnt DESC, val DESC LIMIT \(LibraryHygieneReport.maxExamples)
            """
        )
        return rows.compactMap { row in
            guard let val: Int = row["val"] else { return nil }
            return .init(value: val, count: row["cnt"] ?? 0)
        }
    }

    private static func refMixedAlbums(_ db: GRDB.Database) throws -> (total: Int, examples: [LibraryAudioQualityReport.MixedFormatAlbum]) {
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT albums.id AS id, albums.title AS title, artists.name AS artist_name,
                   COUNT(DISTINCT LOWER(tracks.file_format)) AS fmt_count,
                   GROUP_CONCAT(DISTINCT LOWER(tracks.file_format)) AS fmts
            FROM albums JOIN tracks ON tracks.album_id = albums.id AND tracks.disabled = 0
            LEFT JOIN artists ON artists.id = albums.album_artist_id
            GROUP BY albums.id HAVING fmt_count > 1 ORDER BY fmt_count DESC, albums.title ASC
            """
        )
        let examples = rows.prefix(LibraryHygieneReport.maxExamples).compactMap { row -> LibraryAudioQualityReport.MixedFormatAlbum? in
            guard let id: Int64 = row["id"] else { return nil }
            let fmts: String = row["fmts"] ?? ""
            return .init(
                id: id,
                albumTitle: row["title"] ?? "",
                albumArtistName: row["artist_name"],
                formats: fmts.split(separator: ",").map(String.init).sorted()
            )
        }
        return (rows.count, Array(examples))
    }

    private static func refTruePeakOvers(_ db: GRDB.Database) throws -> [LibraryAudioQualityReport.TruePeakOverTrack] {
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT tracks.id AS id, tracks.title AS title, tracks.album_id AS album_id,
                   albums.title AS album_title, tracks.replaygain_track_peak AS peak
            FROM tracks LEFT JOIN albums ON albums.id = tracks.album_id
            WHERE tracks.disabled = 0 AND tracks.replaygain_track_peak > 1.0
            ORDER BY tracks.replaygain_track_peak DESC LIMIT \(LibraryHygieneReport.maxExamples)
            """
        )
        return rows.compactMap { row in
            guard let id: Int64 = row["id"], let peak: Double = row["peak"] else { return nil }
            return .init(
                id: id,
                trackTitle: row["title"] ?? "",
                albumID: row["album_id"],
                albumTitle: row["album_title"],
                truePeakLinear: peak
            )
        }
    }

    private static func refSuspects(_ db: GRDB.Database) throws -> [LibraryAudioQualityReport.SuspectedTranscodeTrack] {
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT tracks.id AS id, tracks.title AS title, tracks.album_id AS album_id,
                   albums.title AS album_title, tracks.provenance_confidence AS confidence,
                   tracks.provenance_shelf_hz AS shelf_hz
            FROM tracks LEFT JOIN albums ON albums.id = tracks.album_id
            WHERE tracks.disabled = 0 AND tracks.provenance_suspected = 1
            ORDER BY tracks.provenance_confidence DESC, tracks.title ASC LIMIT \(LibraryHygieneReport.maxExamples)
            """
        )
        return rows.compactMap { row in
            guard let id: Int64 = row["id"] else { return nil }
            let title: String = row["title"] ?? ""
            let albumID: Int64? = row["album_id"]
            let albumTitle: String? = row["album_title"]
            let confidence: Double = row["confidence"] ?? 0
            let shelf: Int? = row["shelf_hz"]
            return .init(
                id: id,
                trackTitle: title,
                albumID: albumID,
                albumTitle: albumTitle,
                confidence: confidence,
                shelfFrequencyHz: shelf
            )
        }
    }

    static func refHygiene(_ db: GRDB.Database, maxYear: Int) throws -> LibraryHygieneReport {
        let comp = try Row.fetchOne(
            db,
            sql: """
            SELECT COUNT(*) AS total,
                   COALESCE(SUM(cover_art_hash IS NULL AND cover_art_path IS NULL), 0) AS no_art,
                   COALESCE(SUM(year IS NULL), 0) AS no_year,
                   COALESCE(SUM(musicbrainz_release_group_id IS NULL AND musicbrainz_release_id IS NULL), 0) AS no_mbid,
                   COALESCE(SUM(cover_art.width IS NOT NULL AND cover_art.height IS NOT NULL
                                AND MAX(cover_art.width, cover_art.height) < ?), 0) AS low_res
            FROM albums LEFT JOIN cover_art ON cover_art.hash = albums.cover_art_hash
            WHERE EXISTS (SELECT 1 FROM tracks WHERE tracks.album_id = albums.id AND tracks.disabled = 0)
            """,
            arguments: [LibraryHygieneReport.lowResolutionArtEdge]
        )
        let gapOffenders = try Self.refGapOffenders(db)
        let years = try Self.refSuspiciousYears(db, maxYear: maxYear)
        let splitOffenders = try Self.refSplitAlbums(db)
        let missTotal = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tracks WHERE disabled = 1") ?? 0
        let missRows = try Row.fetchAll(
            db,
            sql: "SELECT id, title, album_id, file_url FROM tracks WHERE disabled = 1 ORDER BY title ASC LIMIT ?",
            arguments: [LibraryHygieneReport.maxExamples]
        )
        let missExamples = missRows.compactMap { row -> LibraryHygieneReport.MissingFileTrack? in
            guard let id: Int64 = row["id"] else { return nil }
            return .init(id: id, trackTitle: row["title"] ?? "", albumID: row["album_id"], fileURL: row["file_url"] ?? "")
        }
        return LibraryHygieneReport(
            albumCount: comp?["total"] ?? 0,
            albumsMissingArtwork: comp?["no_art"] ?? 0,
            albumsMissingYear: comp?["no_year"] ?? 0,
            albumsMissingMusicBrainzID: comp?["no_mbid"] ?? 0,
            albumsLowResolutionArt: comp?["low_res"] ?? 0,
            trackGapAlbumCount: gapOffenders.count,
            trackGapAlbums: Array(gapOffenders.prefix(LibraryHygieneReport.maxExamples)),
            suspiciousYearCount: years.total,
            suspiciousYearTracks: years.examples,
            splitAlbumCount: splitOffenders.count,
            splitAlbums: Array(splitOffenders.prefix(LibraryHygieneReport.maxExamples)),
            missingFileCount: missTotal,
            missingFiles: missExamples
        )
    }

    private static func refGapOffenders(_ db: GRDB.Database) throws -> [LibraryHygieneReport.TrackGapAlbum] {
        struct GapAcc {
            var title = ""
            var artist: String?
            var byDisc: [Int: Set<Int>] = [:]
        }
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT tracks.album_id AS album_id, COALESCE(tracks.disc_number, 1) AS disc,
                   tracks.track_number AS num, albums.title AS album_title, artists.name AS artist_name
            FROM tracks JOIN albums ON albums.id = tracks.album_id
            LEFT JOIN artists ON artists.id = albums.album_artist_id
            WHERE tracks.disabled = 0 AND tracks.track_number IS NOT NULL
            """
        )
        var accs: [Int64: GapAcc] = [:]
        for row in rows {
            guard let aid: Int64 = row["album_id"], let num: Int = row["num"], num > 0 else { continue }
            var acc = accs[aid] ?? GapAcc()
            acc.title = row["album_title"] ?? ""
            acc.artist = row["artist_name"]
            acc.byDisc[row["disc"] ?? 1, default: []].insert(num)
            accs[aid] = acc
        }
        var offenders: [LibraryHygieneReport.TrackGapAlbum] = []
        for (aid, acc) in accs where acc.byDisc.values.reduce(0, { $0 + $1.count }) >= 2 {
            var missing: [Int] = []
            for (_, nums) in acc.byDisc.sorted(by: { $0.key < $1.key }) {
                guard let top = nums.max() else { continue }
                missing.append(contentsOf: (1 ... top).filter { !nums.contains($0) })
            }
            if !missing.isEmpty {
                offenders.append(.init(
                    id: aid,
                    albumTitle: acc.title,
                    albumArtistName: acc.artist,
                    missingTrackNumbers: Array(missing.prefix(LibraryHygieneReport.maxExamples))
                ))
            }
        }
        return offenders.sorted { ($0.missingTrackNumbers.count, $0.albumTitle) > ($1.missingTrackNumbers.count, $1.albumTitle) }
    }

    private static func refSuspiciousYears(
        _ db: GRDB.Database,
        maxYear: Int
    ) throws -> (total: Int, examples: [LibraryHygieneReport.SuspiciousYearTrack]) {
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT tracks.id AS id, tracks.title AS title, tracks.year AS year,
                   tracks.album_id AS album_id, albums.title AS album_title, albums.year AS album_year
            FROM tracks LEFT JOIN albums ON albums.id = tracks.album_id
            WHERE tracks.disabled = 0 AND tracks.year IS NOT NULL
              AND (tracks.year < 1900 OR tracks.year > ? OR (albums.year IS NOT NULL AND tracks.year <> albums.year))
            ORDER BY tracks.year ASC, tracks.title ASC
            """,
            arguments: [maxYear]
        )
        let examples = rows.prefix(LibraryHygieneReport.maxExamples).compactMap { row -> LibraryHygieneReport.SuspiciousYearTrack? in
            guard let id: Int64 = row["id"], let year: Int = row["year"] else { return nil }
            let albumYear: Int? = row["album_year"]
            return .init(
                id: id,
                trackTitle: row["title"] ?? "",
                albumID: row["album_id"],
                albumTitle: row["album_title"],
                year: year,
                albumYear: albumYear == year ? nil : albumYear
            )
        }
        return (rows.count, Array(examples))
    }

    private static func refSplitAlbums(_ db: GRDB.Database) throws -> [LibraryHygieneReport.SplitAlbumGroup] {
        struct Variant {
            let id: Int64
            let artist: Int64?
            let count: Int
        }
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT albums.id AS id, albums.title AS title, albums.album_artist_id AS artist_id, COUNT(tracks.id) AS track_count
            FROM albums JOIN tracks ON tracks.album_id = albums.id AND tracks.disabled = 0 GROUP BY albums.id
            """
        )
        var groups: [String: (display: String, variants: [Variant])] = [:]
        for row in rows {
            guard let title: String = row["title"], !title.isEmpty, let id: Int64 = row["id"] else { continue }
            let key = title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            groups[key, default: (title, [])].variants.append(Variant(id: id, artist: row["artist_id"], count: row["track_count"] ?? 0))
        }
        var offenders: [LibraryHygieneReport.SplitAlbumGroup] = []
        for (_, group) in groups where group.variants.count >= 2 && Set(group.variants.map { $0.artist ?? -1 }).count >= 2 {
            let shards = group.variants.count { $0.count <= 2 }
            if shards >= 1, let primary = group.variants.max(by: { $0.count < $1.count }) {
                offenders.append(.init(
                    title: group.display,
                    variantCount: group.variants.count,
                    shardCount: shards,
                    primaryAlbumID: primary.id
                ))
            }
        }
        return offenders.sorted { ($0.variantCount, $0.title) > ($1.variantCount, $1.title) }
    }
}
