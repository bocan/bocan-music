import Foundation
import GRDB
import SQLite3

// MARK: - LibraryPodcastReport

/// The podcast accounting for the Library Summary window (#373, ADR-077 slice 1):
/// what the backlog costs, which feeds died, what got downloaded but never
/// heard, and what listened-and-forgotten audio still holds disk. All
/// figures cover subscribed shows only. Structured data; prose (and the
/// footnoted estimates) belong to the UI layer.
public struct LibraryPodcastReport: Equatable, Sendable {
    /// A subscribed show whose feed has gone quiet.
    public struct DeadFeed: Equatable, Sendable, Identifiable {
        public let id: Int64
        public let title: String
        /// Unix timestamp of the newest episode: the last sign of life.
        public let lastPublishedAt: Double
    }

    /// A show with downloaded episodes nobody has started.
    public struct UnplayedDownloads: Equatable, Sendable, Identifiable {
        public let id: Int64
        public let title: String
        public let episodeCount: Int
        public let bytes: Int64
    }

    /// Subscribed shows, for the empty-state gate.
    public let subscribedShowCount: Int

    /// Seconds of unheard audio: unplayed episodes at full duration plus
    /// in-progress remainders.
    public let backlogSeconds: Double
    /// Estimated listening throughput in seconds per week, averaged over
    /// ``LibraryStatsRepository/podcastRateWindowWeeks``. An estimate: each
    /// episode's consumed time is attributed to its last touch.
    public let weeklyListeningSeconds: Double

    public let deadFeedCount: Int
    /// Longest-dead first, capped at ``LibraryHygieneReport/maxExamples``.
    public let deadFeeds: [DeadFeed]

    /// Every downloaded episode, whatever its play state: the figure the
    /// Downloaded view lists (#653). The unplayed figures below are a subset.
    public let downloadedEpisodeCount: Int
    public let downloadedBytes: Int64

    public let unplayedDownloadShowCount: Int
    public let unplayedDownloadEpisodeCount: Int
    public let unplayedDownloadBytes: Int64
    /// Largest hoard first, capped at ``LibraryHygieneReport/maxExamples``.
    public let unplayedDownloads: [UnplayedDownloads]

    /// Played more than 90 days ago and still on disk.
    public let reapableEpisodeCount: Int
    public let reapableBytes: Int64
}

// MARK: - Podcast accounting queries

/// The Podcasts tab detectors (#373, ADR-077 slice 1), split from the other
/// report slices so each file stays focused.
public extension LibraryStatsRepository {
    /// Days without a new episode before a subscribed feed counts as dead.
    static let podcastDeadFeedDays = 180
    /// Days after completion before a downloaded episode counts as reapable.
    static let podcastReapableAgeDays = 90
    /// Averaging window for the listening-rate estimate.
    static let podcastRateWindowWeeks = 26

    /// One reapable download's identity, for the pane's Reap Now action.
    struct ReapableEpisode: Equatable, Sendable {
        public let podcastID: Int64
        public let guid: String
    }

    /// The identity pairs behind ``LibraryPodcastReport/reapableEpisodeCount``
    /// (ADR-077 slice 3), so Reap Now can hand each row to the same download
    /// machinery the per-episode Remove Download action uses.
    func fetchReapableEpisodes() async throws -> [ReapableEpisode] {
        let cutoff = Date().timeIntervalSince1970 - Double(Self.podcastReapableAgeDays) * 86400
        return try await self.database.read { db in
            var result: [ReapableEpisode] = []
            try Self.forEachRow(
                db,
                sql: """
                SELECT state.podcast_id, state.guid
                FROM podcast_episode_state AS state
                JOIN podcasts ON podcasts.id = state.podcast_id
                WHERE state.play_state = 'played'
                  AND state.download_state = 'downloaded'
                  AND state.download_path IS NOT NULL
                  AND COALESCE(state.completed_at, state.last_played_at, 0) < ?
                  AND COALESCE(state.completed_at, state.last_played_at, 0) > 0
                """,
                bind: { stmt in try Self.bindDouble(stmt, 1, cutoff) },
                onRow: { stmt in
                    result.append(ReapableEpisode(
                        podcastID: sqlite3_column_int64(stmt, 0),
                        guid: Self.columnString(stmt, 1)
                    ))
                }
            )
            return result
        }
    }

    /// Runs every podcast-accounting query in one read transaction with a
    /// single scan of `podcasts`, `podcast_episodes`, and
    /// `podcast_episode_state`.
    func fetchPodcastReport() async throws -> LibraryPodcastReport {
        let now = Date().timeIntervalSince1970
        let deadCutoff = now - Double(Self.podcastDeadFeedDays) * 86400
        let reapCutoff = now - Double(Self.podcastReapableAgeDays) * 86400
        let rateCutoff = now - Double(Self.podcastRateWindowWeeks) * 7 * 86400
        return try await self.database.read { db in
            try Self.computePodcastReport(
                db,
                deadCutoff: deadCutoff,
                reapCutoff: reapCutoff,
                rateCutoff: rateCutoff
            )
        }
    }
}

private extension LibraryStatsRepository {
    struct EpisodeKey: Hashable {
        let podcastID: Int64
        let guid: String
    }

    private struct PodcastStateTotals {
        var recentListeningSeconds = SQLiteSum()
        var downloadedCount = 0
        var downloadedBytes: Int64 = 0
        var unplayedByShow: [Int64: (count: Int, bytes: Int64)] = [:]
        var reapableCount = 0
        var reapableBytes: Int64 = 0
        var backlogSeconds = SQLiteSum()
    }

    private struct PodcastCutoffs {
        let dead: Double
        let reap: Double
        let rate: Double
    }

    static func computePodcastReport(
        _ db: GRDB.Database,
        deadCutoff: Double,
        reapCutoff: Double,
        rateCutoff: Double
    ) throws -> LibraryPodcastReport {
        var titlesByID: [Int64: String] = [:]
        try Self.forEachRow(db, sql: "SELECT id, title FROM podcasts") { stmt in
            titlesByID[sqlite3_column_int64(stmt, 0)] = Self.columnString(stmt, 1)
        }
        guard !titlesByID.isEmpty else {
            return LibraryPodcastReport(
                subscribedShowCount: 0,
                backlogSeconds: 0,
                weeklyListeningSeconds: 0,
                deadFeedCount: 0,
                deadFeeds: [],
                downloadedEpisodeCount: 0,
                downloadedBytes: 0,
                unplayedDownloadShowCount: 0,
                unplayedDownloadEpisodeCount: 0,
                unplayedDownloadBytes: 0,
                unplayedDownloads: [],
                reapableEpisodeCount: 0,
                reapableBytes: 0
            )
        }
        let cutoffs = PodcastCutoffs(dead: deadCutoff, reap: reapCutoff, rate: rateCutoff)
        return try Self.buildPodcastReport(db, titlesByID: titlesByID, cutoffs: cutoffs)
    }

    private static func buildPodcastReport(
        _ db: GRDB.Database,
        titlesByID: [Int64: String],
        cutoffs: PodcastCutoffs
    ) throws -> LibraryPodcastReport {
        var latestPubByShow: [Int64: Double] = [:]
        var episodeDuration: [EpisodeKey: Double] = [:]
        episodeDuration.reserveCapacity(2048)
        try Self.scanPodcastEpisodes(db, titlesByID: titlesByID, latestPubByShow: &latestPubByShow, episodeDuration: &episodeDuration)
        var totals = PodcastStateTotals()
        try Self.scanPodcastEpisodeState(db, titlesByID: titlesByID, episodeDuration: &episodeDuration, cutoffs: cutoffs, totals: &totals)
        for remainingDur in episodeDuration.values {
            totals.backlogSeconds.add(remainingDur)
        }
        let deadFeeds = Self.topDeadFeeds(latestPubByShow: latestPubByShow, titlesByID: titlesByID, cutoff: cutoffs.dead)
        let unplayed = Self.sortedUnplayedDownloads(unplayedByShow: totals.unplayedByShow, titlesByID: titlesByID)
        return LibraryPodcastReport(
            subscribedShowCount: titlesByID.count,
            backlogSeconds: totals.backlogSeconds.value,
            weeklyListeningSeconds: totals.recentListeningSeconds.value / Double(Self.podcastRateWindowWeeks),
            deadFeedCount: deadFeeds.total,
            deadFeeds: deadFeeds.top,
            downloadedEpisodeCount: totals.downloadedCount,
            downloadedBytes: totals.downloadedBytes,
            unplayedDownloadShowCount: unplayed.count,
            unplayedDownloadEpisodeCount: unplayed.reduce(0) { $0 + $1.episodeCount },
            unplayedDownloadBytes: unplayed.reduce(0) { $0 + $1.bytes },
            unplayedDownloads: Array(unplayed.prefix(LibraryHygieneReport.maxExamples)),
            reapableEpisodeCount: totals.reapableCount,
            reapableBytes: totals.reapableBytes
        )
    }

    private static func scanPodcastEpisodes(
        _ db: GRDB.Database,
        titlesByID: [Int64: String],
        latestPubByShow: inout [Int64: Double],
        episodeDuration: inout [EpisodeKey: Double]
    ) throws {
        try forEachRow(db, sql: "SELECT podcast_id, guid, duration, published_at FROM podcast_episodes") { stmt in
            let pid = sqlite3_column_int64(stmt, 0)
            guard titlesByID[pid] != nil else { return }
            let guid = Self.columnString(stmt, 1)
            let dur = sqlite3_column_type(stmt, 2) != SQLITE_NULL ? sqlite3_column_double(stmt, 2) : 0.0
            episodeDuration[EpisodeKey(podcastID: pid, guid: guid)] = dur
            if sqlite3_column_type(stmt, 3) != SQLITE_NULL {
                let pub = sqlite3_column_double(stmt, 3)
                if let cur = latestPubByShow[pid] {
                    if pub > cur {
                        latestPubByShow[pid] = pub
                    }
                } else {
                    latestPubByShow[pid] = pub
                }
            }
        }
    }

    private static func scanPodcastEpisodeState(
        _ db: GRDB.Database,
        titlesByID: [Int64: String],
        episodeDuration: inout [EpisodeKey: Double],
        cutoffs: PodcastCutoffs,
        totals: inout PodcastStateTotals
    ) throws {
        try forEachRow(
            db,
            sql: """
            SELECT podcast_id, guid, play_state, play_position, completed_at,
                   last_played_at, download_state, download_path, download_bytes
            FROM podcast_episode_state
            """
        ) { stmt in
            let pid = sqlite3_column_int64(stmt, 0)
            guard titlesByID[pid] != nil else { return }
            Self.ingestEpisodeStateRow(stmt, pid: pid, episodeDuration: &episodeDuration, cutoffs: cutoffs, totals: &totals)
        }
    }

    private static func ingestEpisodeStateRow(
        _ stmt: OpaquePointer,
        pid: Int64,
        episodeDuration: inout [EpisodeKey: Double],
        cutoffs: PodcastCutoffs,
        totals: inout PodcastStateTotals
    ) {
        let guid = Self.columnString(stmt, 1)
        let playState = Self.columnString(stmt, 2)
        let playPos = sqlite3_column_type(stmt, 3) != SQLITE_NULL ? sqlite3_column_double(stmt, 3) : 0.0
        let completedAt = Self.columnOptionalDouble(stmt, 4)
        let lastPlayedAt = Self.columnOptionalDouble(stmt, 5)
        let isPlayed = playState == "played"
        let isInProgress = playState == "inProgress"
        let isDownloaded = Self.columnString(stmt, 6) == "downloaded"
        let hasDownloadPath = sqlite3_column_type(stmt, 7) != SQLITE_NULL
        let dlBytes = sqlite3_column_type(stmt, 8) != SQLITE_NULL ? sqlite3_column_int64(stmt, 8) : 0

        if isPlayed, isDownloaded, hasDownloadPath {
            let touch = completedAt ?? lastPlayedAt ?? 0
            if touch > 0, touch < cutoffs.reap {
                totals.reapableCount &+= 1
                totals.reapableBytes &+= dlBytes
            }
        }
        guard let dur = episodeDuration.removeValue(forKey: EpisodeKey(podcastID: pid, guid: guid)) else { return }
        totals.backlogSeconds.add(isInProgress ? max(0, dur - playPos) : (isPlayed ? 0 : dur))
        if isPlayed || isInProgress, let touch = completedAt ?? lastPlayedAt, touch >= cutoffs.rate {
            totals.recentListeningSeconds.add(isPlayed ? dur : playPos)
        }
        if isDownloaded {
            totals.downloadedCount &+= 1
            totals.downloadedBytes &+= dlBytes
            if playState == "unplayed" {
                var cur = totals.unplayedByShow[pid] ?? (0, 0)
                cur.count &+= 1
                cur.bytes &+= dlBytes
                totals.unplayedByShow[pid] = cur
            }
        }
    }

    private static func topDeadFeeds(
        latestPubByShow: [Int64: Double],
        titlesByID: [Int64: String],
        cutoff: Double
    ) -> (total: Int, top: [LibraryPodcastReport.DeadFeed]) {
        var deadFeeds = latestPubByShow.compactMap { pid, latest -> LibraryPodcastReport.DeadFeed? in
            latest < cutoff ? .init(id: pid, title: titlesByID[pid] ?? "", lastPublishedAt: latest) : nil
        }
        deadFeeds.sort {
            $0.lastPublishedAt != $1.lastPublishedAt ? $0.lastPublishedAt < $1.lastPublishedAt : $0.id < $1.id
        }
        return (deadFeeds.count, Array(deadFeeds.prefix(LibraryHygieneReport.maxExamples)))
    }

    private static func sortedUnplayedDownloads(
        unplayedByShow: [Int64: (count: Int, bytes: Int64)],
        titlesByID: [Int64: String]
    ) -> [LibraryPodcastReport.UnplayedDownloads] {
        unplayedByShow.map { pid, agg in
            .init(id: pid, title: titlesByID[pid] ?? "", episodeCount: agg.count, bytes: agg.bytes)
        }
        .sorted {
            $0.bytes != $1.bytes ? $0.bytes > $1.bytes : Self.binaryPrecedes($0.title, $1.title)
        }
    }
}
