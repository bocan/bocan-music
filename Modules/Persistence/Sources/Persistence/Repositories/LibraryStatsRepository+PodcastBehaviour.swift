import Foundation
import GRDB
import SQLite3

// MARK: - LibraryPodcastBehaviourReport

/// The podcast behaviour analytics (#373, ADR-077 slice 2): how shows actually
/// get listened to. Completion and abandonment, episode length creep, and
/// the publish-to-play gap. All figures cover subscribed shows only; the
/// first-listen timestamps are proxied (the schema stores last-played), and
/// the UI footnotes it.
public struct LibraryPodcastBehaviourReport: Equatable, Sendable {
    /// One show's finish-versus-abandon record.
    public struct ShowCompletion: Equatable, Sendable, Identifiable {
        public let id: Int64
        public let title: String
        /// Episodes played to completion.
        public let playedCount: Int
        /// Episodes started and stalled.
        public let inProgressCount: Int
        /// Mean stall position in seconds over abandoned episodes, when any.
        public let meanAbandonSeconds: Double?

        /// Played over started, 0...1.
        public var completionRate: Double {
            let started = self.playedCount + self.inProgressCount
            return started > 0 ? Double(self.playedCount) / Double(started) : 0
        }
    }

    /// One show's mean episode duration, first qualifying year against the
    /// latest, because nearly every successful podcast bloats.
    public struct ShowCreep: Equatable, Sendable, Identifiable {
        public let id: Int64
        public let title: String
        public let firstYear: Int
        public let firstYearMeanSeconds: Double
        public let latestYear: Int
        public let latestYearMeanSeconds: Double

        /// Fractional growth from first to latest (0.5 means +50%).
        public var creep: Double {
            guard self.firstYearMeanSeconds > 0 else { return 0 }
            return self.latestYearMeanSeconds / self.firstYearMeanSeconds - 1
        }
    }

    /// One show's median publish-to-first-listen gap.
    public struct ShowTimeToListen: Equatable, Sendable, Identifiable {
        public let id: Int64
        public let title: String
        public let medianSeconds: Double
        public let sampleCount: Int
    }

    /// Worst finishers first, capped at ``LibraryHygieneReport/maxExamples``.
    public let completions: [ShowCompletion]
    /// Fastest bloat first, capped at ``LibraryHygieneReport/maxExamples``.
    public let creeps: [ShowCreep]
    /// Fastest listeners first (news at the top, comfort at the bottom),
    /// capped at ``LibraryHygieneReport/maxExamples``.
    public let timeToListen: [ShowTimeToListen]
}

// MARK: - Podcast behaviour queries

/// The Podcasts tab's behaviour detectors (#373, ADR-077 slice 2), split from the
/// accounting slice so each file stays focused.
public extension LibraryStatsRepository {
    /// Started episodes a show needs before its completion rate means much:
    /// a two-episode show must not top the table.
    static let podcastCompletionMinimumStarted = 5
    /// Episodes a calendar year needs before its mean joins a creep row.
    static let podcastCreepMinimumEpisodesPerYear = 3
    /// First listens a show needs before its median gap is reported.
    static let podcastTimeToListenMinimumSamples = 5

    /// Runs every behaviour query in one read transaction with a single scan
    /// of `podcasts`, `podcast_episodes`, and `podcast_episode_state`.
    func fetchPodcastBehaviour() async throws -> LibraryPodcastBehaviourReport {
        try await self.database.read { db in
            try Self.computePodcastBehaviour(db)
        }
    }
}

private extension LibraryStatsRepository {
    struct EpisodeKey: Hashable {
        let podcastID: Int64
        let guid: String
    }

    struct ShowCompletionAgg {
        var played = 0
        var stalled = 0
        var abandonSum = SQLiteSum()
        var abandonCount = 0
    }

    struct YearAgg {
        var sum = SQLiteSum()
        var count = 0
    }

    static func computePodcastBehaviour(_ db: GRDB.Database) throws -> LibraryPodcastBehaviourReport {
        var titlesByID: [Int64: String] = [:]
        try Self.forEachRow(db, sql: "SELECT id, title FROM podcasts") { stmt in
            titlesByID[sqlite3_column_int64(stmt, 0)] = Self.columnString(stmt, 1)
        }
        guard !titlesByID.isEmpty else {
            return LibraryPodcastBehaviourReport(completions: [], creeps: [], timeToListen: [])
        }

        var pubByEpisode: [EpisodeKey: Double] = [:]
        var creepByShowYear: [Int64: [Int: YearAgg]] = [:]
        try Self.scanBehaviourEpisodes(db, titlesByID: titlesByID, pubByEpisode: &pubByEpisode, creepByShowYear: &creepByShowYear)

        var completionsByShow: [Int64: ShowCompletionAgg] = [:]
        var gapsByShow: [Int64: [Double]] = [:]
        try Self.scanBehaviourState(
            db,
            titlesByID: titlesByID,
            pubByEpisode: pubByEpisode,
            completionsByShow: &completionsByShow,
            gapsByShow: &gapsByShow
        )

        return LibraryPodcastBehaviourReport(
            completions: Self.buildCompletions(completionsByShow, titlesByID: titlesByID),
            creeps: Self.buildCreeps(creepByShowYear, titlesByID: titlesByID),
            timeToListen: Self.buildTimeToListen(gapsByShow, titlesByID: titlesByID)
        )
    }

    private static func scanBehaviourEpisodes(
        _ db: GRDB.Database,
        titlesByID: [Int64: String],
        pubByEpisode: inout [EpisodeKey: Double],
        creepByShowYear: inout [Int64: [Int: YearAgg]]
    ) throws {
        var bucketer = LocalTimeBucketer()
        try Self.forEachRow(db, sql: "SELECT podcast_id, guid, duration, published_at FROM podcast_episodes") { stmt in
            let pid = sqlite3_column_int64(stmt, 0)
            guard titlesByID[pid] != nil, sqlite3_column_type(stmt, 3) != SQLITE_NULL else { return }
            let pub = sqlite3_column_double(stmt, 3)
            pubByEpisode[EpisodeKey(podcastID: pid, guid: Self.columnString(stmt, 1))] = pub
            guard sqlite3_column_type(stmt, 2) != SQLITE_NULL else { return }
            let dur = sqlite3_column_double(stmt, 2)
            guard dur > 0,
                  let epoch = Self.yearBucketingEpoch(pub),
                  let year = bucketer.year(of: epoch) else { return }
            var years = creepByShowYear[pid] ?? [:]
            var agg = years[year] ?? YearAgg()
            agg.sum.add(dur)
            agg.count &+= 1
            years[year] = agg
            creepByShowYear[pid] = years
        }
    }

    /// Converts a REAL epoch to the whole-second value SQLite's `unixepoch`
    /// uses, returning nil for non-finite or out-of-range values where
    /// `strftime` returns NULL.
    private static func yearBucketingEpoch(_ seconds: Double) -> Int64? {
        guard seconds.isFinite else { return nil }
        let floored = floor(seconds)
        guard floored >= Double(Int64.min), floored < -Double(Int64.min) else { return nil }
        return Int64(floored)
    }

    private static func scanBehaviourState(
        _ db: GRDB.Database,
        titlesByID: [Int64: String],
        pubByEpisode: [EpisodeKey: Double],
        completionsByShow: inout [Int64: ShowCompletionAgg],
        gapsByShow: inout [Int64: [Double]]
    ) throws {
        try forEachRow(
            db,
            sql: """
            SELECT podcast_id, guid, play_state, play_position, completed_at, last_played_at
            FROM podcast_episode_state
            """
        ) { stmt in
            let pid = sqlite3_column_int64(stmt, 0)
            guard titlesByID[pid] != nil else { return }
            Self.ingestBehaviourStateRow(
                stmt,
                pid: pid,
                pubByEpisode: pubByEpisode,
                completionsByShow: &completionsByShow,
                gapsByShow: &gapsByShow
            )
        }
    }

    private static func ingestBehaviourStateRow(
        _ stmt: OpaquePointer,
        pid: Int64,
        pubByEpisode: [EpisodeKey: Double],
        completionsByShow: inout [Int64: ShowCompletionAgg],
        gapsByShow: inout [Int64: [Double]]
    ) {
        let playState = Self.columnString(stmt, 2)
        let isPlayed = playState == "played"
        let isInProgress = playState == "inProgress"

        var comp = completionsByShow[pid] ?? ShowCompletionAgg()
        if isPlayed {
            comp.played &+= 1
        } else if isInProgress {
            comp.stalled &+= 1
            if sqlite3_column_type(stmt, 3) != SQLITE_NULL {
                let pos = sqlite3_column_double(stmt, 3)
                if pos > 0 {
                    comp.abandonSum.add(pos)
                    comp.abandonCount &+= 1
                }
            }
        }
        completionsByShow[pid] = comp

        guard isPlayed || isInProgress else { return }
        let completedAt = Self.columnOptionalDouble(stmt, 4)
        let lastPlayedAt = Self.columnOptionalDouble(stmt, 5)
        if let firstTouch = completedAt ?? lastPlayedAt,
           let secondTouch = lastPlayedAt ?? completedAt,
           let pub = pubByEpisode[EpisodeKey(podcastID: pid, guid: Self.columnString(stmt, 1))] {
            gapsByShow[pid, default: []].append(max(0, min(firstTouch, secondTouch) - pub))
        }
    }

    private static func buildCompletions(
        _ completionsByShow: [Int64: ShowCompletionAgg],
        titlesByID: [Int64: String]
    ) -> [LibraryPodcastBehaviourReport.ShowCompletion] {
        let minStarted = Self.podcastCompletionMinimumStarted
        var completions = completionsByShow.compactMap { pid, agg -> LibraryPodcastBehaviourReport.ShowCompletion? in
            guard agg.played + agg.stalled >= minStarted else { return nil }
            return .init(
                id: pid,
                title: titlesByID[pid] ?? "",
                playedCount: agg.played,
                inProgressCount: agg.stalled,
                meanAbandonSeconds: agg.abandonCount > 0 ? agg.abandonSum.value / Double(agg.abandonCount) : nil
            )
        }
        completions.sort {
            $0.completionRate != $1.completionRate ? $0.completionRate < $1.completionRate : Self.binaryPrecedes($0.title, $1.title)
        }
        return Array(completions.prefix(LibraryHygieneReport.maxExamples))
    }

    private static func buildCreeps(
        _ creepByShowYear: [Int64: [Int: YearAgg]],
        titlesByID: [Int64: String]
    ) -> [LibraryPodcastBehaviourReport.ShowCreep] {
        let minEpPerYear = Self.podcastCreepMinimumEpisodesPerYear
        var creeps: [LibraryPodcastBehaviourReport.ShowCreep] = []
        for (pid, yearsMap) in creepByShowYear {
            let qualifying = yearsMap.filter { $0.value.count >= minEpPerYear }.sorted { $0.key < $1.key }
            guard let first = qualifying.first, let latest = qualifying.last, first.key < latest.key else { continue }
            creeps.append(.init(
                id: pid,
                title: titlesByID[pid] ?? "",
                firstYear: first.key,
                firstYearMeanSeconds: first.value.sum.value / Double(first.value.count),
                latestYear: latest.key,
                latestYearMeanSeconds: latest.value.sum.value / Double(latest.value.count)
            ))
        }
        creeps.sort { $0.creep > $1.creep }
        return Array(creeps.prefix(LibraryHygieneReport.maxExamples))
    }

    private static func buildTimeToListen(
        _ gapsByShow: [Int64: [Double]],
        titlesByID: [Int64: String]
    ) -> [LibraryPodcastBehaviourReport.ShowTimeToListen] {
        let minSamples = Self.podcastTimeToListenMinimumSamples
        let items = gapsByShow.compactMap { pid, gaps -> LibraryPodcastBehaviourReport.ShowTimeToListen? in
            guard gaps.count >= minSamples else { return nil }
            return .init(id: pid, title: titlesByID[pid] ?? "", medianSeconds: Self.median(gaps), sampleCount: gaps.count)
        }
        return Array(items.sorted { $0.medianSeconds < $1.medianSeconds }.prefix(LibraryHygieneReport.maxExamples))
    }

    /// Middle value (mean of the middle pair for even counts).
    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
}
