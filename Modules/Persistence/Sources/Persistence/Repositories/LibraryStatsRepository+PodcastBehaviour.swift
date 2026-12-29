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
        var abandonSum = 0.0
        var abandonCount = 0
    }

    struct YearAgg {
        var sum = 0.0
        var count = 0
    }

    // swiftlint:disable function_body_length
    static func computePodcastBehaviour(_ db: GRDB.Database) throws -> LibraryPodcastBehaviourReport {
        var titlesByID: [Int64: String] = [:]
        try Self.forEachRow(db, sql: "SELECT id, title FROM podcasts") { stmt in
            titlesByID[sqlite3_column_int64(stmt, 0)] = Self.columnString(stmt, 1)
        }
        guard !titlesByID.isEmpty else {
            return LibraryPodcastBehaviourReport(completions: [], creeps: [], timeToListen: [])
        }

        // 1. Single scan of podcast_episodes: published_at map + yearly duration means.
        var bucketer = LocalTimeBucketer()
        var pubByEpisode: [EpisodeKey: Double] = [:]
        var creepByShowYear: [Int64: [Int: YearAgg]] = [:]

        try Self.forEachRow(
            db,
            sql: "SELECT podcast_id, guid, duration, published_at FROM podcast_episodes"
        ) { stmt in
            let pid = sqlite3_column_int64(stmt, 0)
            guard titlesByID[pid] != nil else { return }
            guard sqlite3_column_type(stmt, 3) != SQLITE_NULL else { return }
            let pub = sqlite3_column_double(stmt, 3)
            let guid = Self.columnString(stmt, 1)
            pubByEpisode[EpisodeKey(podcastID: pid, guid: guid)] = pub

            if sqlite3_column_type(stmt, 2) != SQLITE_NULL {
                let dur = sqlite3_column_double(stmt, 2)
                if dur > 0 {
                    let year = bucketer.year(of: Int64(pub))
                    var years = creepByShowYear[pid] ?? [:]
                    var agg = years[year] ?? YearAgg()
                    agg.sum += dur
                    agg.count &+= 1
                    years[year] = agg
                    creepByShowYear[pid] = years
                }
            }
        }

        // 2. Single scan of podcast_episode_state: completions + time-to-listen gaps.
        var completionsByShow: [Int64: ShowCompletionAgg] = [:]
        var gapsByShow: [Int64: [Double]] = [:]

        try Self.forEachRow(
            db,
            sql: """
            SELECT podcast_id, guid, play_state, play_position, completed_at, last_played_at
            FROM podcast_episode_state
            """
        ) { stmt in
            let pid = sqlite3_column_int64(stmt, 0)
            guard titlesByID[pid] != nil else { return }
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
                        comp.abandonSum += pos
                        comp.abandonCount &+= 1
                    }
                }
            }
            completionsByShow[pid] = comp

            if isPlayed || isInProgress {
                let completedAt = Self.columnOptionalDouble(stmt, 4)
                let lastPlayedAt = Self.columnOptionalDouble(stmt, 5)
                if let a = completedAt ?? lastPlayedAt, let b = lastPlayedAt ?? completedAt {
                    let guid = Self.columnString(stmt, 1)
                    if let pub = pubByEpisode[EpisodeKey(podcastID: pid, guid: guid)] {
                        gapsByShow[pid, default: []].append(max(0, min(a, b) - pub))
                    }
                }
            }
        }

        // 3. Finalize completions.
        let minStarted = Self.podcastCompletionMinimumStarted
        var completions: [LibraryPodcastBehaviourReport.ShowCompletion] = []
        for (pid, agg) in completionsByShow where agg.played + agg.stalled >= minStarted {
            completions.append(.init(
                id: pid,
                title: titlesByID[pid] ?? "",
                playedCount: agg.played,
                inProgressCount: agg.stalled,
                meanAbandonSeconds: agg.abandonCount > 0 ? agg.abandonSum / Double(agg.abandonCount) : nil
            ))
        }
        completions.sort {
            let r0 = $0.completionRate
            let r1 = $1.completionRate
            if r0 != r1 { return r0 < r1 }
            return Self.binaryPrecedes($0.title, $1.title)
        }
        if completions.count > LibraryHygieneReport.maxExamples {
            completions.removeSubrange(LibraryHygieneReport.maxExamples...)
        }

        // 4. Finalize creeps.
        let minEpPerYear = Self.podcastCreepMinimumEpisodesPerYear
        var creeps: [LibraryPodcastBehaviourReport.ShowCreep] = []
        for (pid, yearsMap) in creepByShowYear {
            let qualifying = yearsMap
                .filter { $0.value.count >= minEpPerYear }
                .sorted { $0.key < $1.key }
            guard let first = qualifying.first, let latest = qualifying.last, first.key < latest.key else {
                continue
            }
            creeps.append(.init(
                id: pid,
                title: titlesByID[pid] ?? "",
                firstYear: first.key,
                firstYearMeanSeconds: first.value.sum / Double(first.value.count),
                latestYear: latest.key,
                latestYearMeanSeconds: latest.value.sum / Double(latest.value.count)
            ))
        }
        creeps.sort { $0.creep > $1.creep }
        if creeps.count > LibraryHygieneReport.maxExamples {
            creeps.removeSubrange(LibraryHygieneReport.maxExamples...)
        }

        // 5. Finalize time-to-listen.
        let minSamples = Self.podcastTimeToListenMinimumSamples
        var timeToListen: [LibraryPodcastBehaviourReport.ShowTimeToListen] = []
        for (pid, gaps) in gapsByShow where gaps.count >= minSamples {
            timeToListen.append(.init(
                id: pid,
                title: titlesByID[pid] ?? "",
                medianSeconds: Self.median(gaps),
                sampleCount: gaps.count
            ))
        }
        timeToListen.sort { $0.medianSeconds < $1.medianSeconds }
        if timeToListen.count > LibraryHygieneReport.maxExamples {
            timeToListen.removeSubrange(LibraryHygieneReport.maxExamples...)
        }

        return LibraryPodcastBehaviourReport(
            completions: completions,
            creeps: creeps,
            timeToListen: timeToListen
        )
    }

    // swiftlint:enable function_body_length

    /// Middle value (mean of the middle pair for even counts).
    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
}
