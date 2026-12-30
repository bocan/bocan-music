import Foundation
import GRDB
import Testing
@testable import Persistence

extension LibraryStatsDifferentialTests {
    static func refListeningBehaviour(_ db: GRDB.Database, cutoff: Int64) throws -> LibraryListeningReport {
        let importsJoin = """
            LEFT JOIN (SELECT track_id, COUNT(*) AS import_count, MAX(played_at) AS import_last
                       FROM imported_listens WHERE track_id IS NOT NULL GROUP BY track_id) AS imports
            ON imports.track_id = tracks.id
        """
        let lifetimes = try Int.fetchAll(
            db,
            sql: "SELECT tracks.play_count + COALESCE(imports.import_count, 0) FROM tracks \(importsJoin) WHERE tracks.disabled = 0"
        )
        let skips = try Self.refSkipCandidates(db)
        let dormant = try Self.refDormantFavourites(db, importsJoin: importsJoin, cutoff: cutoff)
        let abandoned = try Self.refAbandonedAlbums(db)
        return LibraryListeningReport(
            trackCount: lifetimes.count,
            playedTrackCount: lifetimes.count { $0 > 0 },
            giniCoefficient: LibraryStatsRepository.gini(lifetimes),
            skipCandidateCount: skips.total,
            skipCandidates: skips.examples,
            dormantFavouriteCount: dormant.total,
            dormantFavourites: dormant.examples,
            abandonedAlbumCount: abandoned.total,
            abandonedAlbums: abandoned.examples
        )
    }

    private static func refSkipCandidates(_ db: GRDB.Database) throws -> (total: Int, examples: [LibraryListeningReport.SkipCandidate]) {
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT tracks.id AS id, tracks.title AS title, tracks.album_id AS album_id, albums.title AS album_title,
                   tracks.play_count AS plays, tracks.skip_count AS skips, tracks.skip_after_seconds AS bail
            FROM tracks LEFT JOIN albums ON albums.id = tracks.album_id
            WHERE tracks.disabled = 0 AND tracks.skip_count >= ? AND tracks.skip_count > tracks.play_count
            ORDER BY CAST(tracks.skip_count AS REAL) / (tracks.skip_count + tracks.play_count) DESC, tracks.skip_count DESC
            """,
            arguments: [LibraryStatsRepository.skipCandidateMinimumSkips]
        )
        let examples = rows.prefix(LibraryHygieneReport.maxExamples).compactMap { row -> LibraryListeningReport.SkipCandidate? in
            guard let id: Int64 = row["id"] else { return nil }
            let trackTitle: String = row["title"] ?? ""
            let albumID: Int64? = row["album_id"]
            let albumTitle: String? = row["album_title"]
            let playCount: Int = row["plays"] ?? 0
            let skipCount: Int = row["skips"] ?? 0
            let averageBailSeconds: Double? = row["bail"]
            return .init(
                id: id,
                trackTitle: trackTitle,
                albumID: albumID,
                albumTitle: albumTitle,
                playCount: playCount,
                skipCount: skipCount,
                averageBailSeconds: averageBailSeconds
            )
        }
        return (rows.count, Array(examples))
    }

    private static func refDormantFavourites(
        _ db: GRDB.Database,
        importsJoin: String,
        cutoff: Int64
    ) throws -> (total: Int, examples: [LibraryListeningReport.DormantFavourite]) {
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT tracks.id AS id, tracks.title AS title, tracks.album_id AS album_id, albums.title AS album_title,
                   tracks.play_count + COALESCE(imports.import_count, 0) AS lifetime,
                   MAX(COALESCE(tracks.last_played_at, 0), COALESCE(imports.import_last, 0)) AS last_any
            FROM tracks \(importsJoin) LEFT JOIN albums ON albums.id = tracks.album_id
            WHERE tracks.disabled = 0
              AND tracks.play_count + COALESCE(imports.import_count, 0) >= ?
              AND MAX(COALESCE(tracks.last_played_at, 0), COALESCE(imports.import_last, 0)) > 0
              AND MAX(COALESCE(tracks.last_played_at, 0), COALESCE(imports.import_last, 0)) < ?
            ORDER BY lifetime DESC, last_any ASC
            """,
            arguments: [LibraryStatsRepository.dormantMinimumLifetimePlays, cutoff]
        )
        let examples = rows.prefix(LibraryHygieneReport.maxExamples).compactMap { row -> LibraryListeningReport.DormantFavourite? in
            guard let id: Int64 = row["id"] else { return nil }
            let trackTitle: String = row["title"] ?? ""
            let albumID: Int64? = row["album_id"]
            let albumTitle: String? = row["album_title"]
            let lifetimePlays: Int = row["lifetime"] ?? 0
            let lastPlayedAt: Int64 = row["last_any"] ?? 0
            return .init(
                id: id,
                trackTitle: trackTitle,
                albumID: albumID,
                albumTitle: albumTitle,
                lifetimePlays: lifetimePlays,
                lastPlayedAt: lastPlayedAt
            )
        }
        return (rows.count, Array(examples))
    }

    private static func refAbandonedAlbums(_ db: GRDB.Database) throws -> (total: Int, examples: [LibraryListeningReport.AbandonedAlbum]) {
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT albums.id AS id, albums.title AS title, artists.name AS artist_name,
                   MAX(CASE WHEN tracks.play_count > 0 OR imports.track_id IS NOT NULL THEN tracks.track_number END) AS played_through,
                   COUNT(*) AS track_count
            FROM tracks
            LEFT JOIN (SELECT DISTINCT track_id FROM imported_listens WHERE track_id IS NOT NULL) AS imports
                ON imports.track_id = tracks.id
            JOIN albums ON albums.id = tracks.album_id
            LEFT JOIN artists ON artists.id = albums.album_artist_id
            WHERE tracks.disabled = 0 AND tracks.track_number IS NOT NULL
            GROUP BY tracks.album_id
            HAVING COUNT(*) >= ? AND MAX(COALESCE(tracks.disc_number, 1)) <= 1
                AND played_through BETWEEN 1 AND ? AND MAX(tracks.track_number) > ?
            ORDER BY track_count DESC, albums.title ASC
            """,
            arguments: [
                LibraryStatsRepository.abandonedAlbumMinimumTracks,
                LibraryStatsRepository.abandonedLeadingTracks,
                LibraryStatsRepository.abandonedLeadingTracks,
            ]
        )
        let examples = rows.prefix(LibraryHygieneReport.maxExamples).compactMap { row -> LibraryListeningReport.AbandonedAlbum? in
            guard let id: Int64 = row["id"] else { return nil }
            let albumTitle: String = row["title"] ?? ""
            let albumArtistName: String? = row["artist_name"]
            let playedThroughTrack: Int = row["played_through"] ?? 0
            let trackCount: Int = row["track_count"] ?? 0
            return .init(
                id: id,
                albumTitle: albumTitle,
                albumArtistName: albumArtistName,
                playedThroughTrack: playedThroughTrack,
                trackCount: trackCount
            )
        }
        return (rows.count, Array(examples))
    }

    static func refListeningTime(_ db: GRDB.Database) throws -> LibraryListeningTimeReport {
        let allPlays = "SELECT played_at FROM play_history UNION ALL SELECT played_at FROM imported_listens"
        let artistPlays = """
            SELECT lower(trim(artists.name)) AS artist, artists.name AS display, play_history.played_at AS played_at
            FROM play_history JOIN tracks ON tracks.id = play_history.track_id JOIN artists ON artists.id = tracks.artist_id
            UNION ALL SELECT lower(trim(artist)), artist, played_at FROM imported_listens
        """
        let cellRows = try Row.fetchAll(
            db,
            sql: """
            SELECT CAST(strftime('%w', played_at, 'unixepoch', 'localtime') AS INTEGER) AS weekday,
                   CAST(strftime('%H', played_at, 'unixepoch', 'localtime') AS INTEGER) AS hour, COUNT(*) AS cnt
            FROM (\(allPlays)) GROUP BY weekday, hour ORDER BY weekday, hour
            """
        )
        let cells = cellRows.compactMap { row -> LibraryListeningTimeReport.HourWeekdayCount? in
            guard let weekday: Int = row["weekday"], let hour: Int = row["hour"] else { return nil }
            return .init(weekday: weekday, hour: hour, count: row["cnt"] ?? 0)
        }
        let discoveryRows = try Row.fetchAll(
            db,
            sql: """
            WITH first_seen AS (SELECT artist, MIN(played_at) AS first_at FROM (\(artistPlays)) GROUP BY artist)
            SELECT CAST(strftime('%Y', first_at, 'unixepoch', 'localtime') AS INTEGER) AS year,
                   CAST(strftime('%m', first_at, 'unixepoch', 'localtime') AS INTEGER) AS month, COUNT(*) AS cnt
            FROM first_seen GROUP BY year, month ORDER BY year, month
            """
        )
        let discovery = discoveryRows.compactMap { row -> LibraryListeningTimeReport.MonthlyDiscovery? in
            guard let year: Int = row["year"], let month: Int = row["month"] else { return nil }
            return .init(year: year, month: month, newArtists: row["cnt"] ?? 0)
        }
        let seasonal = try Self.refSeasonalArtists(db, artistPlays: artistPlays)
        return LibraryListeningTimeReport(
            totalPlays: cells.reduce(0) { $0 + $1.count },
            heatmap: cells,
            discoveryByMonth: discovery,
            seasonalArtists: seasonal
        )
    }

    private static func refSeasonalArtists(_ db: GRDB.Database, artistPlays: String) throws -> [LibraryListeningTimeReport.SeasonalArtist] {
        let rows = try Row.fetchAll(
            db,
            sql: """
            WITH plays AS (\(artistPlays)),
            monthly AS (
                SELECT artist, MAX(display) AS display,
                       CAST(strftime('%m', played_at, 'unixepoch', 'localtime') AS INTEGER) AS month,
                       COUNT(*) AS cnt, COUNT(DISTINCT strftime('%Y', played_at, 'unixepoch', 'localtime')) AS years
                FROM plays GROUP BY artist, month
            ),
            totals AS (SELECT artist, SUM(cnt) AS total FROM monthly GROUP BY artist)
            SELECT monthly.display AS display, monthly.month AS month, monthly.cnt AS cnt, totals.total AS total
            FROM monthly JOIN totals ON totals.artist = monthly.artist
            WHERE totals.total >= ? AND monthly.years >= ? AND CAST(monthly.cnt AS REAL) / totals.total >= ?
            ORDER BY CAST(monthly.cnt AS REAL) / totals.total DESC, totals.total DESC LIMIT \(LibraryHygieneReport.maxExamples)
            """,
            arguments: [
                LibraryStatsRepository.seasonalMinimumPlays,
                LibraryStatsRepository.seasonalMinimumYears,
                LibraryStatsRepository.seasonalMinimumShare,
            ]
        )
        return rows.compactMap { row -> LibraryListeningTimeReport.SeasonalArtist? in
            guard let month: Int = row["month"] else { return nil }
            return .init(name: row["display"] ?? "", peakMonth: month, peakMonthPlays: row["cnt"] ?? 0, totalPlays: row["total"] ?? 0)
        }
    }

    static func refPodcastReport(_ db: GRDB.Database, now: Double) throws -> LibraryPodcastReport {
        let deadCutoff = now - Double(LibraryStatsRepository.podcastDeadFeedDays) * 86400
        let reapCutoff = now - Double(LibraryStatsRepository.podcastReapableAgeDays) * 86400
        let rateCutoff = now - Double(LibraryStatsRepository.podcastRateWindowWeeks) * 7 * 86400
        let shows = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM podcasts") ?? 0
        let backlog = try Self.refPodcastBacklog(db)
        let recent = try Self.refPodcastRecent(db, rateCutoff: rateCutoff)
        let dead = try Self.refDeadFeeds(db, deadCutoff: deadCutoff)
        let dlRow = try Row.fetchOne(
            db,
            sql: """
            SELECT COUNT(*) AS cnt, COALESCE(SUM(state.download_bytes), 0) AS bytes
            FROM podcast_episode_state AS state JOIN podcasts ON podcasts.id = state.podcast_id
            JOIN podcast_episodes AS episodes ON episodes.podcast_id = state.podcast_id AND episodes.guid = state.guid
            WHERE state.download_state = 'downloaded'
            """
        )
        let unp = try Self.refUnplayedDownloads(db)
        let reap = try Self.refReapableTotals(db, reapCutoff: reapCutoff)
        return LibraryPodcastReport(
            subscribedShowCount: shows,
            backlogSeconds: backlog,
            weeklyListeningSeconds: recent / Double(LibraryStatsRepository.podcastRateWindowWeeks),
            deadFeedCount: dead.total,
            deadFeeds: dead.examples,
            downloadedEpisodeCount: dlRow?["cnt"] ?? 0,
            downloadedBytes: dlRow?["bytes"] ?? 0,
            unplayedDownloadShowCount: unp.count,
            unplayedDownloadEpisodeCount: unp.reduce(0) { $0 + $1.episodeCount },
            unplayedDownloadBytes: unp.reduce(0) { $0 + $1.bytes },
            unplayedDownloads: Array(unp.prefix(LibraryHygieneReport.maxExamples)),
            reapableEpisodeCount: reap.count,
            reapableBytes: reap.bytes
        )
    }

    private static func refPodcastBacklog(_ db: GRDB.Database) throws -> Double {
        try Double.fetchOne(
            db,
            sql: """
            SELECT COALESCE(SUM(CASE WHEN state.play_state = 'played' THEN 0
                WHEN state.play_state = 'inProgress' THEN MAX(0, COALESCE(episodes.duration, 0) - COALESCE(state.play_position, 0))
                ELSE COALESCE(episodes.duration, 0) END), 0)
            FROM podcast_episodes AS episodes JOIN podcasts ON podcasts.id = episodes.podcast_id
            LEFT JOIN podcast_episode_state AS state ON state.podcast_id = episodes.podcast_id AND state.guid = episodes.guid
            """
        ) ?? 0
    }

    private static func refPodcastRecent(_ db: GRDB.Database, rateCutoff: Double) throws -> Double {
        try Double.fetchOne(
            db,
            sql: """
            SELECT COALESCE(SUM(CASE WHEN state.play_state = 'played' THEN COALESCE(episodes.duration, 0)
                ELSE COALESCE(state.play_position, 0) END), 0)
            FROM podcast_episode_state AS state JOIN podcasts ON podcasts.id = state.podcast_id
            JOIN podcast_episodes AS episodes ON episodes.podcast_id = state.podcast_id AND episodes.guid = state.guid
            WHERE state.play_state IN ('played', 'inProgress') AND COALESCE(state.completed_at, state.last_played_at) >= ?
            """,
            arguments: [rateCutoff]
        ) ?? 0
    }

    private static func refDeadFeeds(
        _ db: GRDB.Database,
        deadCutoff: Double
    ) throws -> (total: Int, examples: [LibraryPodcastReport.DeadFeed]) {
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT podcasts.id AS id, podcasts.title AS title, MAX(episodes.published_at) AS latest
            FROM podcasts JOIN podcast_episodes AS episodes ON episodes.podcast_id = podcasts.id
            GROUP BY podcasts.id HAVING latest IS NOT NULL AND latest < ? ORDER BY latest ASC
            """,
            arguments: [deadCutoff]
        )
        let examples = rows.prefix(LibraryHygieneReport.maxExamples).compactMap { row -> LibraryPodcastReport.DeadFeed? in
            guard let id: Int64 = row["id"] else { return nil }
            return .init(id: id, title: row["title"] ?? "", lastPublishedAt: row["latest"] ?? 0)
        }
        return (rows.count, Array(examples))
    }

    private static func refUnplayedDownloads(_ db: GRDB.Database) throws -> [LibraryPodcastReport.UnplayedDownloads] {
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT podcasts.id AS id, podcasts.title AS title, COUNT(*) AS cnt, COALESCE(SUM(state.download_bytes), 0) AS bytes
            FROM podcast_episode_state AS state JOIN podcasts ON podcasts.id = state.podcast_id
            JOIN podcast_episodes AS episodes ON episodes.podcast_id = state.podcast_id AND episodes.guid = state.guid
            WHERE state.download_state = 'downloaded' AND state.play_state = 'unplayed'
            GROUP BY podcasts.id ORDER BY bytes DESC, podcasts.title ASC
            """
        )
        return rows.compactMap { row in
            guard let id: Int64 = row["id"] else { return nil }
            return .init(id: id, title: row["title"] ?? "", episodeCount: row["cnt"] ?? 0, bytes: row["bytes"] ?? 0)
        }
    }

    private static func refReapableTotals(_ db: GRDB.Database, reapCutoff: Double) throws -> (count: Int, bytes: Int64) {
        let row = try Row.fetchOne(
            db,
            sql: """
            SELECT COUNT(*) AS cnt, COALESCE(SUM(state.download_bytes), 0) AS bytes
            FROM podcast_episode_state AS state JOIN podcasts ON podcasts.id = state.podcast_id
            WHERE state.play_state = 'played' AND state.download_state = 'downloaded' AND state.download_path IS NOT NULL
              AND COALESCE(state.completed_at, state.last_played_at, 0) < ?
              AND COALESCE(state.completed_at, state.last_played_at, 0) > 0
            """,
            arguments: [reapCutoff]
        )
        return (row?["cnt"] ?? 0, row?["bytes"] ?? 0)
    }

    static func refReapable(_ db: GRDB.Database, now: Double) throws -> [LibraryStatsRepository.ReapableEpisode] {
        let cutoff = now - Double(LibraryStatsRepository.podcastReapableAgeDays) * 86400
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT state.podcast_id AS pid, state.guid AS guid
            FROM podcast_episode_state AS state JOIN podcasts ON podcasts.id = state.podcast_id
            WHERE state.play_state = 'played' AND state.download_state = 'downloaded' AND state.download_path IS NOT NULL
              AND COALESCE(state.completed_at, state.last_played_at, 0) < ?
              AND COALESCE(state.completed_at, state.last_played_at, 0) > 0
            """,
            arguments: [cutoff]
        )
        return rows.compactMap { row in
            guard let pid: Int64 = row["pid"], let guid: String = row["guid"] else { return nil }
            return .init(podcastID: pid, guid: guid)
        }
    }

    static func refPodcastBehaviour(_ db: GRDB.Database) throws -> LibraryPodcastBehaviourReport {
        let compRows = try Row.fetchAll(
            db,
            sql: """
            SELECT podcasts.id AS id, podcasts.title AS title,
                   SUM(CASE WHEN state.play_state = 'played' THEN 1 ELSE 0 END) AS played,
                   SUM(CASE WHEN state.play_state = 'inProgress' THEN 1 ELSE 0 END) AS stalled,
                   AVG(CASE WHEN state.play_state = 'inProgress' AND state.play_position > 0 THEN state.play_position END) AS abandon
            FROM podcast_episode_state AS state JOIN podcasts ON podcasts.id = state.podcast_id
            GROUP BY podcasts.id HAVING played + stalled >= ?
            ORDER BY CAST(played AS REAL) / (played + stalled) ASC, podcasts.title ASC LIMIT \(LibraryHygieneReport.maxExamples)
            """,
            arguments: [LibraryStatsRepository.podcastCompletionMinimumStarted]
        )
        let comps = compRows.compactMap { row -> LibraryPodcastBehaviourReport.ShowCompletion? in
            guard let id: Int64 = row["id"] else { return nil }
            let title: String = row["title"] ?? ""
            let playedCount: Int = row["played"] ?? 0
            let inProgressCount: Int = row["stalled"] ?? 0
            let meanAbandonSeconds: Double? = row["abandon"]
            return .init(
                id: id,
                title: title,
                playedCount: playedCount,
                inProgressCount: inProgressCount,
                meanAbandonSeconds: meanAbandonSeconds
            )
        }
        let creeps = try Self.refPodcastCreeps(db)
        let ttl = try Self.refTimeToListen(db)
        return LibraryPodcastBehaviourReport(
            completions: comps,
            creeps: Array(creeps.prefix(LibraryHygieneReport.maxExamples)),
            timeToListen: Array(ttl.prefix(LibraryHygieneReport.maxExamples))
        )
    }

    private static func refTimeToListen(_ db: GRDB.Database) throws -> [LibraryPodcastBehaviourReport.ShowTimeToListen] {
        let ttlRows = try Row.fetchAll(
            db,
            sql: """
            SELECT podcasts.id AS id, podcasts.title AS title,
                   MIN(COALESCE(state.completed_at, state.last_played_at),
                       COALESCE(state.last_played_at, state.completed_at)) - episodes.published_at AS gap
            FROM podcast_episode_state AS state JOIN podcasts ON podcasts.id = state.podcast_id
            JOIN podcast_episodes AS episodes ON episodes.podcast_id = state.podcast_id AND episodes.guid = state.guid
            WHERE state.play_state IN ('played', 'inProgress') AND episodes.published_at IS NOT NULL
              AND COALESCE(state.completed_at, state.last_played_at) IS NOT NULL
            """
        )
        var gaps: [Int64: (title: String, values: [Double])] = [:]
        for row in ttlRows {
            guard let id: Int64 = row["id"] else { continue }
            gaps[id, default: (row["title"] ?? "", [])].values.append(max(0, (row["gap"] as Double?) ?? 0))
        }
        return gaps
            .compactMap { id, show -> LibraryPodcastBehaviourReport.ShowTimeToListen? in
                guard show.values.count >= LibraryStatsRepository.podcastTimeToListenMinimumSamples else { return nil }
                let sorted = show.values.sorted()
                let mid = sorted.count / 2
                let med = sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
                return .init(id: id, title: show.title, medianSeconds: med, sampleCount: show.values.count)
            }
            .sorted { $0.medianSeconds < $1.medianSeconds }
    }

    private static func refPodcastCreeps(_ db: GRDB.Database) throws -> [LibraryPodcastBehaviourReport.ShowCreep] {
        struct YearPoint {
            let title: String
            let year: Int
            let mean: Double
        }
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT podcasts.id AS id, podcasts.title AS title,
                   CAST(strftime('%Y', episodes.published_at, 'unixepoch', 'localtime') AS INTEGER) AS year,
                   AVG(episodes.duration) AS mean_duration, COUNT(*) AS episode_count
            FROM podcast_episodes AS episodes JOIN podcasts ON podcasts.id = episodes.podcast_id
            WHERE episodes.published_at IS NOT NULL AND episodes.duration IS NOT NULL AND episodes.duration > 0
            GROUP BY podcasts.id, year HAVING episode_count >= ? ORDER BY podcasts.id, year
            """,
            arguments: [LibraryStatsRepository.podcastCreepMinimumEpisodesPerYear]
        )
        var byShow: [Int64: [YearPoint]] = [:]
        for row in rows {
            guard let id: Int64 = row["id"], let year: Int = row["year"] else { continue }
            byShow[id, default: []].append(YearPoint(title: row["title"] ?? "", year: year, mean: row["mean_duration"] ?? 0))
        }
        return byShow
            .compactMap { id, yrs -> LibraryPodcastBehaviourReport.ShowCreep? in
                guard let first = yrs.first, let last = yrs.last, first.year < last.year else { return nil }
                return .init(
                    id: id,
                    title: first.title,
                    firstYear: first.year,
                    firstYearMeanSeconds: first.mean,
                    latestYear: last.year,
                    latestYearMeanSeconds: last.mean
                )
            }
            .sorted { $0.creep > $1.creep }
    }
}
