import Foundation
import GRDB
import Testing
@testable import Persistence

/// Differential and edge-case tests verifying that the optimized single-pass
/// `LibraryStatsRepository` queries produce identical results to the original
/// multi-query SQL reference implementations across empty, boundary, Unicode,
/// overflow, DST, and tie-heavy databases.
@Suite("LibraryStatsRepository differential equivalence")
struct LibraryStatsDifferentialTests {
    func makeDB() async throws -> Persistence.Database {
        try await Persistence.Database(location: .inMemory)
    }

    func assertClose(_ lhs: Double, _ rhs: Double, tolerance: Double = 1e-9, _ context: String = "") {
        let scale = max(1.0, abs(lhs), abs(rhs))
        #expect(abs(lhs - rhs) <= tolerance * scale, "\(context): \(lhs) vs \(rhs)")
    }

    func assertAllReportsMatch(_ db: Persistence.Database, label: String) async throws {
        let repo = LibraryStatsRepository(database: db)
        let maxYear = Calendar.current.component(.year, from: Date()) + 1
        try await self.assertSummaryAndShape(repo: repo, db: db, maxYear: maxYear, label: label)
        try await self.assertQualityHygieneListening(repo: repo, db: db, maxYear: maxYear, label: label)
        try await self.assertPodcastReports(repo: repo, db: db, label: label)
    }

    private func assertSummaryAndShape(
        repo: LibraryStatsRepository,
        db: Persistence.Database,
        maxYear: Int,
        label: String
    ) async throws {
        let optSummary = try await repo.fetchSummary()
        let refSummary = try await db.read { try Self.refSummary($0) }
        #expect(optSummary.songCount == refSummary.songCount, "\(label) summary.songCount")
        #expect(optSummary.albumCount == refSummary.albumCount, "\(label) summary.albumCount")
        #expect(optSummary.artistCount == refSummary.artistCount, "\(label) summary.artistCount")
        #expect(optSummary.albumArtistCount == refSummary.albumArtistCount, "\(label) summary.albumArtistCount")
        self.assertClose(optSummary.totalDuration, refSummary.totalDuration, "\(label) summary.totalDuration")

        let optShape = try await repo.fetchCollectionShape()
        let refShape = try await db.read { try Self.refCollectionShape($0, maxYear: maxYear) }
        #expect(optShape.years == refShape.years, "\(label) shape.years")
        #expect(optShape.undatedTrackCount == refShape.undatedTrackCount, "\(label) shape.undated")
        #expect(optShape.decades.count == refShape.decades.count, "\(label) shape.decades.count")
        for (lhs, rhs) in zip(optShape.decades, refShape.decades) {
            #expect(lhs.decade == rhs.decade && lhs.trackCount == rhs.trackCount, "\(label) shape.decade \(lhs.decade)")
            self.assertClose(lhs.ownedSeconds, rhs.ownedSeconds, "\(label) shape.decade owned \(lhs.decade)")
            self.assertClose(lhs.playedSeconds, rhs.playedSeconds, "\(label) shape.decade played \(lhs.decade)")
        }
        #expect(optShape.artistCount == refShape.artistCount, "\(label) shape.artistCount")
        #expect(optShape.singleTrackArtistCount == refShape.singleTrackArtistCount, "\(label) shape.singleTrack")
        #expect(optShape.deepArtistCount == refShape.deepArtistCount, "\(label) shape.deepArtistCount")
        #expect(optShape.deepestArtists == refShape.deepestArtists, "\(label) shape.deepestArtists")
        #expect(optShape.longestTrack == refShape.longestTrack, "\(label) shape.longestTrack")
        #expect(optShape.shortestTrack == refShape.shortestTrack, "\(label) shape.shortestTrack")
        #expect(optShape.longestAlbum?.id == refShape.longestAlbum?.id, "\(label) shape.longestAlbum.id")
        #expect(optShape.longestAlbum?.trackCount == refShape.longestAlbum?.trackCount, "\(label) shape.longestAlbum.cnt")
        if let lhs = optShape.longestAlbum, let rhs = refShape.longestAlbum {
            self.assertClose(lhs.totalSeconds, rhs.totalSeconds, "\(label) shape.longestAlbum.total")
            #expect(lhs.albumTitle == rhs.albumTitle && lhs.albumArtistName == rhs.albumArtistName)
        }
        #expect(optShape.albumLengthByDecade.count == refShape.albumLengthByDecade.count, "\(label) shape.albLen.count")
        for (lhs, rhs) in zip(optShape.albumLengthByDecade, refShape.albumLengthByDecade) {
            #expect(lhs.decade == rhs.decade && lhs.albumCount == rhs.albumCount)
            self.assertClose(lhs.averageSeconds, rhs.averageSeconds, "\(label) shape.albLen \(lhs.decade)")
        }
    }

    private func assertQualityHygieneListening(
        repo: LibraryStatsRepository,
        db: Persistence.Database,
        maxYear: Int,
        label: String
    ) async throws {
        let optQuality = try await repo.fetchAudioQuality()
        let refQuality = try await db.read { try Self.refAudioQuality($0) }
        #expect(optQuality == refQuality, "\(label) audioQuality exact equality")

        let optHygiene = try await repo.fetchHygiene()
        let refHygiene = try await db.read { try Self.refHygiene($0, maxYear: maxYear) }
        #expect(optHygiene == refHygiene, "\(label) hygiene exact equality")

        let cutoff = Int64(Date().timeIntervalSince1970) - LibraryStatsRepository.dormantCutoffSeconds
        let optListening = try await repo.fetchListeningBehaviour()
        let refListening = try await db.read { try Self.refListeningBehaviour($0, cutoff: cutoff) }
        #expect(optListening.trackCount == refListening.trackCount, "\(label) listening.trackCount")
        #expect(optListening.playedTrackCount == refListening.playedTrackCount, "\(label) listening.playedTrackCount")
        switch (optListening.giniCoefficient, refListening.giniCoefficient) {
        case let (lhs?, rhs?):
            self.assertClose(lhs, rhs, tolerance: 1e-11, "\(label) listening.gini")

        case (nil, nil):
            break

        default:
            Issue.record("\(label) listening.gini nil mismatch")
        }
        #expect(optListening.skipCandidateCount == refListening.skipCandidateCount, "\(label) listening.skipCount")
        #expect(optListening.skipCandidates == refListening.skipCandidates, "\(label) listening.skips")
        #expect(optListening.dormantFavouriteCount == refListening.dormantFavouriteCount, "\(label) listening.dormantCount")
        #expect(optListening.dormantFavourites == refListening.dormantFavourites, "\(label) listening.dormant")
        #expect(optListening.abandonedAlbumCount == refListening.abandonedAlbumCount, "\(label) listening.abandonedCount")
        #expect(optListening.abandonedAlbums == refListening.abandonedAlbums, "\(label) listening.abandoned")

        let optTime = try await repo.fetchListeningTime()
        let refTime = try await db.read { try Self.refListeningTime($0) }
        #expect(optTime == refTime, "\(label) listeningTime exact equality")
    }

    private func assertPodcastReports(
        repo: LibraryStatsRepository,
        db: Persistence.Database,
        label: String
    ) async throws {
        let now = Date().timeIntervalSince1970
        let optPod = try await repo.fetchPodcastReport()
        let refPod = try await db.read { try Self.refPodcastReport($0, now: now) }
        #expect(optPod.subscribedShowCount == refPod.subscribedShowCount)
        self.assertClose(optPod.backlogSeconds, refPod.backlogSeconds, "\(label) podcast.backlog")
        self.assertClose(optPod.weeklyListeningSeconds, refPod.weeklyListeningSeconds, "\(label) podcast.weeklyRate")
        #expect(optPod.deadFeedCount == refPod.deadFeedCount)
        #expect(optPod.deadFeeds.count == refPod.deadFeeds.count)
        for (lhs, rhs) in zip(optPod.deadFeeds, refPod.deadFeeds) {
            #expect(lhs.id == rhs.id, "\(label) podcast.deadFeed id")
            #expect(lhs.title == rhs.title, "\(label) podcast.deadFeed title")
            #expect(lhs.lastPublishedAt == rhs.lastPublishedAt, "\(label) podcast.deadFeed timestamp")
        }
        #expect(optPod.downloadedEpisodeCount == refPod.downloadedEpisodeCount)
        #expect(optPod.downloadedBytes == refPod.downloadedBytes)
        #expect(optPod.unplayedDownloadShowCount == refPod.unplayedDownloadShowCount)
        #expect(optPod.unplayedDownloadEpisodeCount == refPod.unplayedDownloadEpisodeCount)
        #expect(optPod.unplayedDownloadBytes == refPod.unplayedDownloadBytes)
        #expect(optPod.unplayedDownloads == refPod.unplayedDownloads)
        #expect(optPod.reapableEpisodeCount == refPod.reapableEpisodeCount)
        #expect(optPod.reapableBytes == refPod.reapableBytes)

        let optReap = try await repo.fetchReapableEpisodes()
        let refReap = try await db.read { try Self.refReapable($0, now: now) }
        #expect(optReap == refReap, "\(label) reapable exact equality")

        let optPodBeh = try await repo.fetchPodcastBehaviour()
        let refPodBeh = try await db.read { try Self.refPodcastBehaviour($0) }
        #expect(optPodBeh.completions.count == refPodBeh.completions.count)
        for (lhs, rhs) in zip(optPodBeh.completions, refPodBeh.completions) {
            #expect(lhs.id == rhs.id && lhs.title == rhs.title && lhs.playedCount == rhs.playedCount && lhs.inProgressCount == rhs
                .inProgressCount)
            switch (lhs.meanAbandonSeconds, rhs.meanAbandonSeconds) {
            case let (left?, right?):
                self.assertClose(left, right, "\(label) podBeh.abandon \(lhs.id)")

            case (nil, nil):
                break

            default:
                Issue.record("\(label) podBeh.abandon nil mismatch")
            }
        }
        #expect(optPodBeh.creeps.count == refPodBeh.creeps.count)
        for (lhs, rhs) in zip(optPodBeh.creeps, refPodBeh.creeps) {
            #expect(lhs.id == rhs.id && lhs.title == rhs.title)
            #expect(lhs.firstYear == rhs.firstYear && lhs.latestYear == rhs.latestYear)
            self.assertClose(lhs.firstYearMeanSeconds, rhs.firstYearMeanSeconds)
            self.assertClose(lhs.latestYearMeanSeconds, rhs.latestYearMeanSeconds)
        }
        #expect(optPodBeh.timeToListen == refPodBeh.timeToListen, "\(label) podBeh.timeToListen")
    }

    @Test("Empty database matches reference across all 9 report methods")
    func emptyDatabase() async throws {
        let db = try await makeDB()
        try await self.assertAllReportsMatch(db, label: "empty")
    }

    @Test("Single track with NULL metadata matches reference")
    func singleNullTrack() async throws {
        let db = try await makeDB()
        try await db.write { conn in
            try conn.execute(sql: """
                INSERT INTO tracks (file_url, file_size, file_mtime, file_format, duration, added_at, updated_at)
                VALUES ('file:///one.bin', 0, 0, '', 0, 0, 0)
            """)
        }
        try await self.assertAllReportsMatch(db, label: "single-null")
    }

    @Test("NULL and non-numeric disabled values are excluded like SQL disabled = 0")
    func hygieneDisabledNulls() async throws {
        let db = try await makeDB()
        try await db.write { conn in
            for (idx, disabled) in [("null", "NULL"), ("text", "'not-a-flag'")] {
                try conn.execute(sql: """
                INSERT INTO tracks (file_url, file_size, file_mtime, file_format, duration,
                                    title, year, disabled, added_at, updated_at)
                VALUES ('file:///disabled-\(idx).flac', 1, 0, 'flac', 10,
                        'Disabled \(idx)', 1900, \(disabled), 0, 0)
                """)
            }
        }
        let report = try await LibraryStatsRepository(database: db).fetchHygiene()
        #expect(report.albumCount == 0)
        #expect(report.missingFileCount == 0)
    }

    @Test("NULL play_count does not create skip or dormant candidates")
    func nullPlayCountCandidates() async throws {
        let db = try await makeDB()
        try await db.write { conn in
            try conn.execute(sql: """
            INSERT INTO tracks (file_url, file_size, file_mtime, file_format, duration,
                                title, play_count, skip_count, last_played_at, added_at, updated_at)
            VALUES ('file:///null-plays.flac', 1, 0, 'flac', 10,
                    'Null plays', NULL, 5, 100, 0, 0)
            """)
        }
        let report = try await LibraryStatsRepository(database: db).fetchListeningBehaviour()
        #expect(report.skipCandidateCount == 0)
        #expect(report.dormantFavouriteCount == 0)
    }

    @Test("Boundary years, Unicode collation, overflow bitmasks, empty format quirk, and ties")
    func richEdgeCases() async throws {
        let db = try await makeDB()
        let maxYear = Calendar.current.component(.year, from: Date()) + 1
        let now = Int64(Date().timeIntervalSince1970)
        try await db.write { conn in
            try Self.seedRichEdgeCases(conn, maxYear: maxYear, now: now)
        }
        try await self.assertAllReportsMatch(db, label: "rich-edge-cases")
    }

    @Test("Pre-1970 listening time uses true localtime_r matching Calendar.current")
    func pre1970LocalTime() async throws {
        let db = try await makeDB()
        let cal = Calendar.current
        let ts = try #require(cal.date(from: DateComponents(year: 1965, month: 6, day: 15, hour: 10)))
        let epoch = Int64(ts.timeIntervalSince1970)
        try await db.write { conn in
            try conn.execute(
                sql: "INSERT INTO imported_listens (source, played_at, artist, title) VALUES ('lastfm', ?, 'Classic', 'Oldie')",
                arguments: [epoch]
            )
        }
        let report = try await LibraryStatsRepository(database: db).fetchListeningTime()
        let expectedWeekday = cal.component(.weekday, from: ts) - 1
        let expectedHour = cal.component(.hour, from: ts)
        #expect(report.totalPlays == 1)
        #expect(report.heatmap == [.init(weekday: expectedWeekday, hour: expectedHour, count: 1)])
        #expect(report.discoveryByMonth == [.init(year: 1965, month: 6, newArtists: 1)])
    }
}
