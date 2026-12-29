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
    private func makeDB() async throws -> Persistence.Database {
        try await Persistence.Database(location: .inMemory)
    }

    private func assertClose(_ lhs: Double, _ rhs: Double, tolerance: Double = 1e-9, _ context: String = "") {
        let scale = max(1.0, abs(lhs), abs(rhs))
        #expect(abs(lhs - rhs) <= tolerance * scale, "\(context): \(lhs) vs \(rhs)")
    }

    private func assertAllReportsMatch(_ db: Persistence.Database, label: String) async throws {
        let repo = LibraryStatsRepository(database: db)

        // 1. Summary
        let optSummary = try await repo.fetchSummary()
        let refSummary = try await db.read { try Self.refSummary($0) }
        #expect(optSummary.songCount == refSummary.songCount, "\(label) summary.songCount")
        #expect(optSummary.albumCount == refSummary.albumCount, "\(label) summary.albumCount")
        #expect(optSummary.artistCount == refSummary.artistCount, "\(label) summary.artistCount")
        #expect(optSummary.albumArtistCount == refSummary.albumArtistCount, "\(label) summary.albumArtistCount")
        self.assertClose(optSummary.totalDuration, refSummary.totalDuration, "\(label) summary.totalDuration")

        // 2. Collection shape
        let maxYear = Calendar.current.component(.year, from: Date()) + 1
        let optShape = try await repo.fetchCollectionShape()
        let refShape = try await db.read { try Self.refCollectionShape($0, maxYear: maxYear) }
        #expect(optShape.years == refShape.years, "\(label) shape.years")
        #expect(optShape.undatedTrackCount == refShape.undatedTrackCount, "\(label) shape.undated")
        #expect(optShape.decades.count == refShape.decades.count, "\(label) shape.decades.count")
        for (a, b) in zip(optShape.decades, refShape.decades) {
            #expect(a.decade == b.decade && a.trackCount == b.trackCount, "\(label) shape.decade \(a.decade)")
            self.assertClose(a.ownedSeconds, b.ownedSeconds, "\(label) shape.decade owned \(a.decade)")
            self.assertClose(a.playedSeconds, b.playedSeconds, "\(label) shape.decade played \(a.decade)")
        }
        #expect(optShape.artistCount == refShape.artistCount, "\(label) shape.artistCount")
        #expect(optShape.singleTrackArtistCount == refShape.singleTrackArtistCount, "\(label) shape.singleTrack")
        #expect(optShape.deepArtistCount == refShape.deepArtistCount, "\(label) shape.deepArtistCount")
        #expect(optShape.deepestArtists == refShape.deepestArtists, "\(label) shape.deepestArtists")
        #expect(optShape.longestTrack == refShape.longestTrack, "\(label) shape.longestTrack")
        #expect(optShape.shortestTrack == refShape.shortestTrack, "\(label) shape.shortestTrack")
        #expect(optShape.longestAlbum?.id == refShape.longestAlbum?.id, "\(label) shape.longestAlbum.id")
        #expect(optShape.longestAlbum?.trackCount == refShape.longestAlbum?.trackCount, "\(label) shape.longestAlbum.cnt")
        if let a = optShape.longestAlbum, let b = refShape.longestAlbum {
            self.assertClose(a.totalSeconds, b.totalSeconds, "\(label) shape.longestAlbum.total")
            #expect(a.albumTitle == b.albumTitle && a.albumArtistName == b.albumArtistName)
        }
        #expect(optShape.albumLengthByDecade.count == refShape.albumLengthByDecade.count, "\(label) shape.albLen.count")
        for (a, b) in zip(optShape.albumLengthByDecade, refShape.albumLengthByDecade) {
            #expect(a.decade == b.decade && a.albumCount == b.albumCount)
            self.assertClose(a.averageSeconds, b.averageSeconds, "\(label) shape.albLen \(a.decade)")
        }

        // 3. Audio quality
        let optQuality = try await repo.fetchAudioQuality()
        let refQuality = try await db.read { try Self.refAudioQuality($0) }
        #expect(optQuality == refQuality, "\(label) audioQuality exact equality")

        // 4. Hygiene
        let optHygiene = try await repo.fetchHygiene()
        let refHygiene = try await db.read { try Self.refHygiene($0, maxYear: maxYear) }
        #expect(optHygiene == refHygiene, "\(label) hygiene exact equality")

        // 5. Listening behaviour
        let cutoff = Int64(Date().timeIntervalSince1970) - LibraryStatsRepository.dormantCutoffSeconds
        let optListening = try await repo.fetchListeningBehaviour()
        let refListening = try await db.read { try Self.refListeningBehaviour($0, cutoff: cutoff) }
        #expect(optListening.trackCount == refListening.trackCount, "\(label) listening.trackCount")
        #expect(optListening.playedTrackCount == refListening.playedTrackCount, "\(label) listening.playedTrackCount")
        switch (optListening.giniCoefficient, refListening.giniCoefficient) {
        case let (a?, b?): self.assertClose(a, b, tolerance: 1e-11, "\(label) listening.gini")
        case (nil, nil): break
        default: Issue.record("\(label) listening.gini nil mismatch")
        }
        #expect(optListening.skipCandidateCount == refListening.skipCandidateCount, "\(label) listening.skipCount")
        #expect(optListening.skipCandidates == refListening.skipCandidates, "\(label) listening.skips")
        #expect(optListening.dormantFavouriteCount == refListening.dormantFavouriteCount, "\(label) listening.dormantCount")
        #expect(optListening.dormantFavourites == refListening.dormantFavourites, "\(label) listening.dormant")
        #expect(optListening.abandonedAlbumCount == refListening.abandonedAlbumCount, "\(label) listening.abandonedCount")
        #expect(optListening.abandonedAlbums == refListening.abandonedAlbums, "\(label) listening.abandoned")

        // 6. Listening time
        let optTime = try await repo.fetchListeningTime()
        let refTime = try await db.read { try Self.refListeningTime($0) }
        #expect(optTime == refTime, "\(label) listeningTime exact equality")

        // 7. Podcasts
        let optPod = try await repo.fetchPodcastReport()
        let now = Date().timeIntervalSince1970
        let refPod = try await db.read { try Self.refPodcastReport($0, now: now) }
        #expect(optPod.subscribedShowCount == refPod.subscribedShowCount)
        self.assertClose(optPod.backlogSeconds, refPod.backlogSeconds, "\(label) podcast.backlog")
        self.assertClose(optPod.weeklyListeningSeconds, refPod.weeklyListeningSeconds, "\(label) podcast.weeklyRate")
        #expect(optPod.deadFeedCount == refPod.deadFeedCount)
        #expect(Set(optPod.deadFeeds.map(\.id)) == Set(refPod.deadFeeds.map(\.id)))
        #expect(optPod.deadFeeds.map(\.lastPublishedAt) == refPod.deadFeeds.map(\.lastPublishedAt))
        #expect(optPod.downloadedEpisodeCount == refPod.downloadedEpisodeCount)
        #expect(optPod.downloadedBytes == refPod.downloadedBytes)
        #expect(optPod.unplayedDownloadShowCount == refPod.unplayedDownloadShowCount)
        #expect(optPod.unplayedDownloadEpisodeCount == refPod.unplayedDownloadEpisodeCount)
        #expect(optPod.unplayedDownloadBytes == refPod.unplayedDownloadBytes)
        #expect(optPod.unplayedDownloads == refPod.unplayedDownloads)
        #expect(optPod.reapableEpisodeCount == refPod.reapableEpisodeCount)
        #expect(optPod.reapableBytes == refPod.reapableBytes)

        // 8. Reapable episodes
        let optReap = try await repo.fetchReapableEpisodes()
        let refReap = try await db.read { try Self.refReapable($0, now: now) }
        #expect(optReap == refReap, "\(label) reapable exact equality")

        // 9. Podcast behaviour
        let optPodBeh = try await repo.fetchPodcastBehaviour()
        let refPodBeh = try await db.read { try Self.refPodcastBehaviour($0) }
        #expect(optPodBeh.completions.count == refPodBeh.completions.count)
        for (a, b) in zip(optPodBeh.completions, refPodBeh.completions) {
            #expect(a.id == b.id && a.title == b.title && a.playedCount == b.playedCount && a.inProgressCount == b.inProgressCount)
            switch (a.meanAbandonSeconds, b.meanAbandonSeconds) {
            case let (x?, y?): self.assertClose(x, y, "\(label) podBeh.abandon \(a.id)")
            case (nil, nil): break
            default: Issue.record("\(label) podBeh.abandon nil mismatch")
            }
        }
        #expect(optPodBeh.creeps.count == refPodBeh.creeps.count)
        for (a, b) in zip(optPodBeh.creeps, refPodBeh.creeps) {
            #expect(a.id == b.id && a.firstYear == b.firstYear && a.latestYear == b.latestYear)
            self.assertClose(a.firstYearMeanSeconds, b.firstYearMeanSeconds)
            self.assertClose(a.latestYearMeanSeconds, b.latestYearMeanSeconds)
        }
        #expect(optPodBeh.timeToListen == refPodBeh.timeToListen, "\(label) podBeh.timeToListen")
    }

    // MARK: - Tests

    @Test("Empty database matches reference across all 9 report methods")
    func emptyDatabase() async throws {
        let db = try await makeDB()
        try await self.assertAllReportsMatch(db, label: "empty")
    }

    @Test("Single track with NULL metadata matches reference")
    func singleNullTrack() async throws {
        let db = try await makeDB()
        try await db.write { db in
            try db.execute(sql: """
                INSERT INTO tracks (file_url, file_size, file_mtime, file_format, duration, added_at, updated_at)
                VALUES ('file:///one.bin', 0, 0, '', 0, 0, 0)
            """)
        }
        try await self.assertAllReportsMatch(db, label: "single-null")
    }

    @Test("Boundary years, Unicode collation, overflow bitmasks, empty format quirk, and ties")
    func richEdgeCases() async throws {
        let db = try await makeDB()
        let maxYear = Calendar.current.component(.year, from: Date()) + 1
        let now = Int64(Date().timeIntervalSince1970)
        try await db.write { db in
            // Artists with Unicode + ASCII case/space variants
            let artistNames = [
                "Café Alpha",
                "  wade bowen  ",
                "WADE BOWEN",
                "Björk",
                "Zürich",
                "東京",
                "Single Artist",
            ]
            var artistIDs: [Int64] = []
            for name in artistNames {
                try db.execute(sql: "INSERT INTO artists (name) VALUES (?)", arguments: [name])
                artistIDs.append(db.lastInsertedRowID)
            }

            // Cover art edge cases
            try db.execute(sql: "INSERT INTO cover_art (hash, path, width, height) VALUES ('small', '/s', 499, 300)")
            try db.execute(sql: "INSERT INTO cover_art (hash, path, width, height) VALUES ('ok', '/o', 500, 300)")
            try db.execute(sql: "INSERT INTO cover_art (hash, path, width, height) VALUES ('unk', '/u', NULL, 300)")

            // Albums: split groups (Unicode + whitespace), low-res art, missing MBID, empty title
            try db.execute(sql: "INSERT INTO albums (title, album_artist_id, year, cover_art_hash) VALUES ('  Split LP  ', ?, 1995, 'small')", arguments: [artistIDs[0]])
            let albSplitMain = db.lastInsertedRowID
            try db.execute(sql: "INSERT INTO albums (title, album_artist_id, year, cover_art_hash) VALUES ('split lp', ?, 1995, 'ok')", arguments: [artistIDs[1]])
            let albSplitShard = db.lastInsertedRowID
            try db.execute(sql: "INSERT INTO albums (title, album_artist_id, year, cover_art_hash) VALUES ('ManyFormats', ?, 2000, 'unk')", arguments: [artistIDs[0]])
            let albManyFmt = db.lastInsertedRowID
            try db.execute(sql: "INSERT INTO albums (title, album_artist_id, year, musicbrainz_release_id) VALUES ('MultiDisc', ?, 1900, 'mb1')", arguments: [artistIDs[3]])
            let albMulti = db.lastInsertedRowID
            try db.execute(sql: "INSERT INTO albums (title, album_artist_id, year) VALUES ('AbandonedLP', ?, 2020)", arguments: [artistIDs[4]])
            let albAbandoned = db.lastInsertedRowID
            try db.execute(sql: "INSERT INTO albums (title, album_artist_id, year) VALUES ('EmptyFormatMix', ?, 2010)", arguments: [artistIDs[5]])
            let albEmptyMix = db.lastInsertedRowID

            // Tracks on split main (3 tracks) and shard (1 track)
            for t in 1 ... 3 {
                try db.execute(sql: """
                    INSERT INTO tracks (file_url, file_size, file_mtime, file_format, duration, title,
                                        artist_id, album_id, track_number, disc_number, year, play_count,
                                        skip_count, last_played_at, replaygain_track_peak, added_at, updated_at,
                                        provenance_suspected, provenance_confidence, provenance_shelf_hz, provenance_analysed_at,
                                        is_lossless, bitrate, sample_rate, bit_depth)
                    VALUES (?, 1000, 0, 'FLAC', 180.5, ?, ?, ?, ?, 1, ?, 15, 0, ?, 1.05, 0, 0, 1, 0.9, 17000, 100, 1, NULL, 44100, 16)
                """, arguments: ["file:///split/\(t)", "Track \(t)", artistIDs[0], albSplitMain, t, 1995, now - 100_000_000])
            }
            try db.execute(sql: """
                INSERT INTO tracks (file_url, file_size, file_mtime, file_format, duration, title,
                                    artist_id, album_id, track_number, disc_number, year, added_at, updated_at,
                                    is_lossless, bitrate, provenance_suspected, provenance_confidence)
                VALUES ('file:///shard/1', 500, 0, 'mp3', 120, 'LossySuspect', ?, ?, 1, 1, 1996, 0, 0, 0, 640, 1, NULL)
            """, arguments: [artistIDs[1], albSplitShard])

            // Empty-format mixed album quirk
            try db.execute(sql: "INSERT INTO tracks (file_url, file_size, file_mtime, file_format, duration, title, artist_id, album_id, added_at, updated_at, is_lossless) VALUES ('file:///em/1', 100, 0, 'flac', 60, 'EM1', ?, ?, 0, 0, 1)", arguments: [artistIDs[5], albEmptyMix])
            try db.execute(sql: "INSERT INTO tracks (file_url, file_size, file_mtime, file_format, duration, title, artist_id, album_id, added_at, updated_at, is_lossless) VALUES ('file:///em/2', 100, 0, '', 60, 'EM2', ?, ?, 0, 0, NULL)", arguments: [artistIDs[5], albEmptyMix])

            // 70 distinct formats on one album (overflows 64-bit format bitmask)
            for i in 0 ..< 70 {
                let fmt = String(format: "f%02d", i)
                try db.execute(sql: """
                    INSERT INTO tracks (file_url, file_size, file_mtime, file_format, duration, title,
                                        artist_id, album_id, track_number, disc_number, bitrate, is_lossless,
                                        added_at, updated_at)
                    VALUES (?, 100, 0, ?, 100, ?, ?, ?, ?, 1, ?, 0, 0, 0)
                """, arguments: ["file:///mf/\(i)", fmt, "MF \(i)", artistIDs[0], albManyFmt, i + 1, 64 + i * 10])
            }

            // Multi-disc with duplicate track numbers, track > 64, and boundary years
            let boundaryYears: [Int?] = [-5, 0, 1899, 1900, maxYear, maxYear + 1, 99999, nil]
            for (idx, yr) in boundaryYears.enumerated() {
                let disc = idx < 4 ? 1 : 2
                let tNum = idx == 3 ? 68 : (idx + 1)
                try db.execute(sql: """
                    INSERT INTO tracks (file_url, file_size, file_mtime, file_format, duration, title,
                                        artist_id, album_id, track_number, disc_number, year, play_count,
                                        skip_count, replaygain_track_peak, added_at, updated_at)
                    VALUES (?, 100, 0, 'CAFÉ', 200, ?, ?, ?, ?, ?, ?, ?, ?, 1.0, 0, 0)
                """, arguments: ["file:///bd/\(idx)", "Café \(idx)", artistIDs[3], albMulti, tNum, disc, yr, idx == 0 ? 1500 : 2, idx == 1 ? 5 : 0])
            }
            // Duplicate track number on disc 1
            try db.execute(sql: """
                INSERT INTO tracks (file_url, file_size, file_mtime, file_format, duration, title,
                                    artist_id, album_id, track_number, disc_number, year, added_at, updated_at, disabled)
                VALUES ('file:///bd/dup', 100, 0, 'flac', 200, 'Dup', ?, ?, 1, 1, 1900, 0, 0, 0)
            """, arguments: [artistIDs[3], albMulti])

            // Single-track artist
            try db.execute(sql: """
                INSERT INTO tracks (file_url, file_size, file_mtime, file_format, duration, title,
                                    artist_id, album_id, year, added_at, updated_at)
                VALUES ('file:///single/1', 100, 0, 'ogg', 42, 'Solo', ?, NULL, 2005, 0, 0)
            """, arguments: [artistIDs[6]])

            // Abandoned album (6 tracks, played through 2)
            for t in 1 ... 6 {
                try db.execute(sql: """
                    INSERT INTO tracks (file_url, file_size, file_mtime, file_format, duration, title,
                                        artist_id, album_id, track_number, disc_number, play_count,
                                        skip_count, skip_after_seconds, added_at, updated_at)
                    VALUES (?, 100, 0, 'mp3', 180, ?, ?, ?, ?, 1, ?, ?, ?, 0, 0)
                """, arguments: ["file:///ab/\(t)", "Ab \(t)", artistIDs[4], albAbandoned, t, t <= 2 ? 1 : 0, t == 4 ? 4 : 0, t == 4 ? 12.5 : nil])
            }

            // >55 disabled missing files + >55 tied year=0 suspicious tracks + >55 overs + >55 suspects
            for i in 0 ..< 55 {
                try db.execute(sql: """
                    INSERT INTO tracks (file_url, file_size, file_mtime, file_format, duration, title,
                                        artist_id, album_id, year, disabled, added_at, updated_at)
                    VALUES (?, 10, 0, 'mp3', 10, ?, NULL, NULL, 0, 1, 0, 0)
                """, arguments: ["file:///miss/\(i)", "Missing \(i % 10)"])

                try db.execute(sql: """
                    INSERT INTO tracks (file_url, file_size, file_mtime, file_format, duration, title,
                                        artist_id, album_id, year, replaygain_track_peak, provenance_suspected,
                                        provenance_confidence, is_lossless, added_at, updated_at)
                    VALUES (?, 10, 0, 'flac', 10, ?, NULL, NULL, 0, ?, 1, ?, 1, 0, 0)
                """, arguments: ["file:///tie/\(i)", "Tie \(55 - i)", 1.0 + Double(i % 7) * 0.1, i < 20 ? 0.8 : nil])
            }

            // Listening time: DST transitions, pre-1970, post-2034, exact 50/50 seasonal split
            let cal = Calendar.current
            func ep(_ y: Int, _ m: Int, _ d: Int, _ h: Int) -> Int64 {
                Int64(cal.date(from: DateComponents(year: y, month: m, day: d, hour: h))!.timeIntervalSince1970)
            }
            let timestamps: [Int64] = [
                ep(1975, 6, 15, 10),
                ep(2024, 3, 10, 1), ep(2024, 3, 10, 3), // US spring-forward day
                ep(2024, 3, 31, 1), ep(2024, 3, 31, 3), // EU spring-forward day
                ep(2024, 10, 27, 1), ep(2024, 10, 27, 3), // EU fall-back day
                ep(2024, 11, 3, 1), ep(2024, 11, 3, 3), // US fall-back day
                ep(2036, 1, 5, 22),
            ]
            for (i, ts) in timestamps.enumerated() {
                try db.execute(sql: "INSERT INTO play_history (track_id, played_at, duration_played, source) VALUES (1, ?, 100, 'local')", arguments: [ts])
                try db.execute(sql: "INSERT INTO imported_listens (source, played_at, artist, title) VALUES ('lastfm', ?, 'wade bowen', ?)", arguments: [ts + Int64(i), "T\(i)"])
            }
            // Exact 50/50 seasonal split (6 in June, 6 in December across 2 years each)
            for y in [2021, 2022] {
                for d in 1 ... 3 {
                    try db.execute(sql: "INSERT INTO imported_listens (source, played_at, artist, title) VALUES ('lastfm', ?, 'Equinox', ?)", arguments: [ep(y, 6, d, 12), "J\(y)-\(d)"])
                    try db.execute(sql: "INSERT INTO imported_listens (source, played_at, artist, title) VALUES ('lastfm', ?, 'Equinox', ?)", arguments: [ep(y, 12, d, 12), "D\(y)-\(d)"])
                }
            }

            // Podcasts with orphan download, pre-1970 episode, pre-publish listen, dead feeds, reapable
            let dnow = Date().timeIntervalSince1970
            try db.execute(sql: "INSERT INTO podcasts (feed_url, title, added_at) VALUES ('https://ex/1.xml', 'Show A', 0)")
            let p1 = db.lastInsertedRowID
            try db.execute(sql: "INSERT INTO podcasts (feed_url, title, added_at) VALUES ('https://ex/2.xml', 'Show B', 0)")
            let p2 = db.lastInsertedRowID

            // Creep episodes (1968 and 2024, 3 eps each)
            for i in 0 ..< 3 {
                let pub68 = Double(ep(1968, 5, i + 1, 12))
                let pub24 = Double(ep(2024, 5, i + 1, 12))
                try db.execute(sql: "INSERT INTO podcast_episodes (podcast_id, guid, title, audio_url, duration, published_at, added_at) VALUES (?, ?, 'e', 'u', 1800, ?, 0)", arguments: [p1, "old-\(i)", pub68])
                try db.execute(sql: "INSERT INTO podcast_episode_state (podcast_id, guid, play_position, play_state, last_played_at, completed_at, download_state, download_path, download_bytes) VALUES (?, ?, 1800, 'played', ?, ?, 'downloaded', '/tmp/x', 1000)", arguments: [p1, "old-\(i)", pub68 - 100, dnow - 120 * 86400])
                try db.execute(sql: "INSERT INTO podcast_episodes (podcast_id, guid, title, audio_url, duration, published_at, added_at) VALUES (?, ?, 'e', 'u', 3600, ?, 0)", arguments: [p1, "new-\(i)", pub24])
                try db.execute(sql: "INSERT INTO podcast_episode_state (podcast_id, guid, play_position, play_state, last_played_at, download_state, download_bytes) VALUES (?, ?, 900, 'inProgress', ?, 'downloaded', 2000)", arguments: [p1, "new-\(i)", dnow - 7 * 86400])
            }
            // Orphan downloaded state (no episode row)
            try db.execute(sql: "INSERT INTO podcast_episode_state (podcast_id, guid, play_position, play_state, completed_at, download_state, download_path, download_bytes) VALUES (?, 'orphan', 0, 'played', ?, 'downloaded', '/tmp/o', 5000)", arguments: [p2, dnow - 100 * 86400])
            // Episode with no state row
            try db.execute(sql: "INSERT INTO podcast_episodes (podcast_id, guid, title, audio_url, duration, published_at, added_at) VALUES (?, 'nostate', 'ns', 'u', 777, ?, 0)", arguments: [p2, dnow - 200 * 86400])
        }

        try await self.assertAllReportsMatch(db, label: "rich-edge-cases")
    }

    @Test("Pre-1970 listening time uses true localtime_r matching Calendar.current")
    func pre1970LocalTime() async throws {
        let db = try await makeDB()
        let cal = Calendar.current
        let ts = try #require(cal.date(from: DateComponents(year: 1965, month: 6, day: 15, hour: 10)))
        let epoch = Int64(ts.timeIntervalSince1970)
        try await db.write { db in
            try db.execute(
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

    // MARK: - Verbatim baseline SQL reference implementations

    private static func refSummary(_ db: GRDB.Database) throws -> LibrarySummaryStats {
        let songs = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tracks WHERE disabled = 0") ?? 0
        let albums = try Int.fetchOne(db, sql: "SELECT COUNT(DISTINCT album_id) FROM tracks WHERE disabled = 0 AND album_id IS NOT NULL") ?? 0
        let artists = try Int.fetchOne(db, sql: "SELECT COUNT(DISTINCT artist_id) FROM tracks WHERE disabled = 0 AND artist_id IS NOT NULL") ?? 0
        let albumArtists = try Int.fetchOne(db, sql: """
            SELECT COUNT(DISTINCT albums.album_artist_id)
            FROM albums JOIN tracks ON tracks.album_id = albums.id AND tracks.disabled = 0
            WHERE albums.album_artist_id IS NOT NULL
        """) ?? 0
        let duration = try Double.fetchOne(db, sql: "SELECT COALESCE(SUM(duration), 0) FROM tracks WHERE disabled = 0") ?? 0
        return LibrarySummaryStats(songCount: songs, albumCount: albums, artistCount: artists, albumArtistCount: albumArtists, totalDuration: duration)
    }

    private static func refCollectionShape(_ db: GRDB.Database, maxYear: Int) throws -> LibraryCollectionShapeReport {
        let minY = 1900
        let years = try Row.fetchAll(db, sql: "SELECT year, COUNT(*) AS cnt FROM tracks WHERE disabled = 0 AND year >= ? AND year <= ? GROUP BY year ORDER BY year", arguments: [minY, maxYear])
            .compactMap { row -> LibraryCollectionShapeReport.YearCount? in
                guard let y: Int = row["year"] else { return nil }
                return .init(year: y, count: row["cnt"] ?? 0)
            }
        let undated = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tracks WHERE disabled = 0 AND (year IS NULL OR year < ? OR year > ?)", arguments: [minY, maxYear]) ?? 0
        let decades = try Row.fetchAll(db, sql: """
            SELECT (year / 10) * 10 AS decade, COUNT(*) AS cnt,
                   COALESCE(SUM(duration), 0) AS owned, COALESCE(SUM(play_duration_total), 0) AS played
            FROM tracks WHERE disabled = 0 AND year >= ? AND year <= ?
            GROUP BY decade ORDER BY decade
        """, arguments: [minY, maxYear]).compactMap { row -> LibraryCollectionShapeReport.DecadeShare? in
            guard let d: Int = row["decade"] else { return nil }
            return .init(decade: d, trackCount: row["cnt"] ?? 0, ownedSeconds: row["owned"] ?? 0, playedSeconds: row["played"] ?? 0)
        }
        let artistCount = try Int.fetchOne(db, sql: "SELECT COUNT(DISTINCT artist_id) FROM tracks WHERE disabled = 0 AND artist_id IS NOT NULL") ?? 0
        let singleCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM (SELECT artist_id FROM tracks WHERE disabled = 0 AND artist_id IS NOT NULL GROUP BY artist_id HAVING COUNT(*) = 1)") ?? 0
        let deepCount = try Int.fetchOne(db, sql: """
            SELECT COUNT(*) FROM (
                SELECT albums.album_artist_id FROM albums
                WHERE albums.album_artist_id IS NOT NULL
                  AND EXISTS (SELECT 1 FROM tracks WHERE tracks.album_id = albums.id AND tracks.disabled = 0)
                GROUP BY albums.album_artist_id HAVING COUNT(*) >= ?
            )
        """, arguments: [LibraryStatsRepository.deepArtistAlbumThreshold]) ?? 0
        let deepest = try Row.fetchAll(db, sql: """
            SELECT artists.id AS id, artists.name AS name, COUNT(*) AS album_count
            FROM albums JOIN artists ON artists.id = albums.album_artist_id
            WHERE EXISTS (SELECT 1 FROM tracks WHERE tracks.album_id = albums.id AND tracks.disabled = 0)
            GROUP BY albums.album_artist_id ORDER BY album_count DESC, artists.name ASC LIMIT 5
        """).compactMap { row -> LibraryCollectionShapeReport.DeepArtist? in
            guard let id: Int64 = row["id"] else { return nil }
            return .init(id: id, name: row["name"] ?? "", albumCount: row["album_count"] ?? 0)
        }
        func extreme(_ order: String) throws -> LibraryCollectionShapeReport.ExtremeTrack? {
            guard let row = try Row.fetchOne(db, sql: """
                SELECT tracks.id AS id, tracks.title AS title, tracks.album_id AS album_id,
                       albums.title AS album_title, tracks.duration AS duration
                FROM tracks LEFT JOIN albums ON albums.id = tracks.album_id
                WHERE tracks.disabled = 0 AND tracks.duration > 0
                ORDER BY tracks.duration \(order) LIMIT 1
            """), let id: Int64 = row["id"] else { return nil }
            let title: String = row["title"] ?? ""
            let albumID: Int64? = row["album_id"]
            let albumTitle: String? = row["album_title"]
            let dur: Double = row["duration"] ?? 0
            return .init(id: id, trackTitle: title, albumID: albumID, albumTitle: albumTitle, duration: dur)
        }
        let longestAlbum: LibraryCollectionShapeReport.ExtremeAlbum? = try Row.fetchOne(db, sql: """
            SELECT albums.id AS id, albums.title AS title, artists.name AS artist_name,
                   SUM(tracks.duration) AS total, COUNT(*) AS cnt
            FROM tracks JOIN albums ON albums.id = tracks.album_id
            LEFT JOIN artists ON artists.id = albums.album_artist_id
            WHERE tracks.disabled = 0 GROUP BY tracks.album_id ORDER BY total DESC LIMIT 1
        """).flatMap { row in
            guard let id: Int64 = row["id"] else { return nil }
            let title: String = row["title"] ?? ""
            let artistName: String? = row["artist_name"]
            let total: Double = row["total"] ?? 0
            let cnt: Int = row["cnt"] ?? 0
            return .init(id: id, albumTitle: title, albumArtistName: artistName, totalSeconds: total, trackCount: cnt)
        }
        let albLen = try Row.fetchAll(db, sql: """
            SELECT (albums.year / 10) * 10 AS decade, AVG(album_totals.total) AS avg_seconds, COUNT(*) AS album_count
            FROM (SELECT album_id, SUM(duration) AS total FROM tracks WHERE disabled = 0 AND album_id IS NOT NULL GROUP BY album_id HAVING COUNT(*) >= ?) AS album_totals
            JOIN albums ON albums.id = album_totals.album_id
            WHERE albums.year >= ? AND albums.year <= ?
            GROUP BY decade ORDER BY decade
        """, arguments: [LibraryStatsRepository.minimumAlbumTracksForLength, minY, maxYear]).compactMap { row -> LibraryCollectionShapeReport.DecadeAlbumLength? in
            guard let d: Int = row["decade"] else { return nil }
            return .init(decade: d, averageSeconds: row["avg_seconds"] ?? 0, albumCount: row["album_count"] ?? 0)
        }
        return LibraryCollectionShapeReport(
            years: years, undatedTrackCount: undated, decades: decades,
            artistCount: artistCount, singleTrackArtistCount: singleCount,
            deepArtistCount: deepCount, deepestArtists: deepest,
            longestTrack: try extreme("DESC"), shortestTrack: try extreme("ASC"),
            longestAlbum: longestAlbum, albumLengthByDecade: albLen
        )
    }

    private static func refAudioQuality(_ db: GRDB.Database) throws -> LibraryAudioQualityReport {
        let split = try Row.fetchOne(db, sql: """
            SELECT COALESCE(SUM(is_lossless = 1), 0) AS lc, COALESCE(SUM(is_lossless = 0), 0) AS yc,
                   COALESCE(SUM(is_lossless IS NULL), 0) AS uc,
                   COALESCE(SUM(CASE WHEN is_lossless = 1 THEN file_size ELSE 0 END), 0) AS lb,
                   COALESCE(SUM(CASE WHEN is_lossless = 0 THEN file_size ELSE 0 END), 0) AS yb,
                   COALESCE(SUM(CASE WHEN is_lossless IS NULL THEN file_size ELSE 0 END), 0) AS ub
            FROM tracks WHERE disabled = 0
        """)
        let formats = try Row.fetchAll(db, sql: """
            SELECT LOWER(file_format) AS fmt, COUNT(*) AS cnt, COALESCE(SUM(file_size), 0) AS bytes
            FROM tracks WHERE disabled = 0 GROUP BY LOWER(file_format) ORDER BY cnt DESC, fmt ASC
        """).compactMap { row -> LibraryAudioQualityReport.FormatSlice? in
            guard let fmt: String = row["fmt"], !fmt.isEmpty else { return nil }
            return .init(format: fmt, count: row["cnt"] ?? 0, bytes: row["bytes"] ?? 0)
        }
        func slices(_ col: String, where cond: String) throws -> [LibraryAudioQualityReport.ValueSlice] {
            try Row.fetchAll(db, sql: """
                SELECT \(col) AS v, COUNT(*) AS cnt FROM tracks
                WHERE disabled = 0 AND \(col) IS NOT NULL AND \(cond)
                GROUP BY \(col) ORDER BY cnt DESC, v DESC LIMIT \(LibraryHygieneReport.maxExamples)
            """).compactMap { row in
                guard let v: Int = row["v"] else { return nil }
                return .init(value: v, count: row["cnt"] ?? 0)
            }
        }
        let mixedRows = try Row.fetchAll(db, sql: """
            SELECT albums.id AS id, albums.title AS title, artists.name AS artist_name,
                   COUNT(DISTINCT LOWER(tracks.file_format)) AS fmt_count,
                   GROUP_CONCAT(DISTINCT LOWER(tracks.file_format)) AS fmts
            FROM albums JOIN tracks ON tracks.album_id = albums.id AND tracks.disabled = 0
            LEFT JOIN artists ON artists.id = albums.album_artist_id
            GROUP BY albums.id HAVING fmt_count > 1 ORDER BY fmt_count DESC, albums.title ASC
        """)
        let mixedExamples = mixedRows.prefix(LibraryHygieneReport.maxExamples).compactMap { row -> LibraryAudioQualityReport.MixedFormatAlbum? in
            guard let id: Int64 = row["id"] else { return nil }
            let fmts: String = row["fmts"] ?? ""
            return .init(id: id, albumTitle: row["title"] ?? "", albumArtistName: row["artist_name"], formats: fmts.split(separator: ",").map(String.init).sorted())
        }
        let overTotal = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tracks WHERE disabled = 0 AND replaygain_track_peak > 1.0") ?? 0
        let overs = try Row.fetchAll(db, sql: """
            SELECT tracks.id AS id, tracks.title AS title, tracks.album_id AS album_id,
                   albums.title AS album_title, tracks.replaygain_track_peak AS peak
            FROM tracks LEFT JOIN albums ON albums.id = tracks.album_id
            WHERE tracks.disabled = 0 AND tracks.replaygain_track_peak > 1.0
            ORDER BY tracks.replaygain_track_peak DESC LIMIT \(LibraryHygieneReport.maxExamples)
        """).compactMap { row -> LibraryAudioQualityReport.TruePeakOverTrack? in
            guard let id: Int64 = row["id"], let p: Double = row["peak"] else { return nil }
            return .init(id: id, trackTitle: row["title"] ?? "", albumID: row["album_id"], albumTitle: row["album_title"], truePeakLinear: p)
        }
        let unanalysed = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tracks WHERE disabled = 0 AND replaygain_track_peak IS NULL") ?? 0
        let prov = try Row.fetchOne(db, sql: """
            SELECT COALESCE(SUM(provenance_analysed_at IS NOT NULL), 0) AS analysed,
                   COALESCE(SUM(provenance_analysed_at IS NULL), 0) AS unanalysed,
                   COALESCE(SUM(provenance_suspected = 1), 0) AS suspected
            FROM tracks WHERE disabled = 0 AND is_lossless = 1
        """)
        let suspects = try Row.fetchAll(db, sql: """
            SELECT tracks.id AS id, tracks.title AS title, tracks.album_id AS album_id,
                   albums.title AS album_title, tracks.provenance_confidence AS confidence,
                   tracks.provenance_shelf_hz AS shelf_hz
            FROM tracks LEFT JOIN albums ON albums.id = tracks.album_id
            WHERE tracks.disabled = 0 AND tracks.provenance_suspected = 1
            ORDER BY tracks.provenance_confidence DESC, tracks.title ASC LIMIT \(LibraryHygieneReport.maxExamples)
        """).compactMap { row -> LibraryAudioQualityReport.SuspectedTranscodeTrack? in
            guard let id: Int64 = row["id"] else { return nil }
            let title: String = row["title"] ?? ""
            let albumID: Int64? = row["album_id"]
            let albumTitle: String? = row["album_title"]
            let conf: Double = row["confidence"] ?? 0
            let shelf: Int? = row["shelf_hz"]
            return .init(id: id, trackTitle: title, albumID: albumID, albumTitle: albumTitle, confidence: conf, shelfFrequencyHz: shelf)
        }
        return LibraryAudioQualityReport(
            losslessCount: split?["lc"] ?? 0, lossyCount: split?["yc"] ?? 0, unknownCount: split?["uc"] ?? 0,
            losslessBytes: split?["lb"] ?? 0, lossyBytes: split?["yb"] ?? 0, unknownBytes: split?["ub"] ?? 0,
            formats: formats,
            sampleRates: try slices("sample_rate", where: "1 = 1"),
            bitDepths: try slices("bit_depth", where: "1 = 1"),
            lossyBitrates: try slices("bitrate", where: "is_lossless = 0"),
            mixedFormatAlbumCount: mixedRows.count, mixedFormatAlbums: Array(mixedExamples),
            truePeakOverCount: overTotal, truePeakOvers: overs, unanalysedTrackCount: unanalysed,
            provenanceAnalysedCount: prov?["analysed"] ?? 0, provenanceUnanalysedCount: prov?["unanalysed"] ?? 0,
            suspectedTranscodeCount: prov?["suspected"] ?? 0, suspectedTranscodes: suspects
        )
    }

    private static func refHygiene(_ db: GRDB.Database, maxYear: Int) throws -> LibraryHygieneReport {
        let comp = try Row.fetchOne(db, sql: """
            SELECT COUNT(*) AS total,
                   COALESCE(SUM(cover_art_hash IS NULL AND cover_art_path IS NULL), 0) AS no_art,
                   COALESCE(SUM(year IS NULL), 0) AS no_year,
                   COALESCE(SUM(musicbrainz_release_group_id IS NULL AND musicbrainz_release_id IS NULL), 0) AS no_mbid,
                   COALESCE(SUM(cover_art.width IS NOT NULL AND cover_art.height IS NOT NULL AND MAX(cover_art.width, cover_art.height) < ?), 0) AS low_res
            FROM albums LEFT JOIN cover_art ON cover_art.hash = albums.cover_art_hash
            WHERE EXISTS (SELECT 1 FROM tracks WHERE tracks.album_id = albums.id AND tracks.disabled = 0)
        """, arguments: [LibraryHygieneReport.lowResolutionArtEdge])
        let gapRows = try Row.fetchAll(db, sql: """
            SELECT tracks.album_id AS album_id, COALESCE(tracks.disc_number, 1) AS disc,
                   tracks.track_number AS n, albums.title AS album_title, artists.name AS artist_name
            FROM tracks JOIN albums ON albums.id = tracks.album_id
            LEFT JOIN artists ON artists.id = albums.album_artist_id
            WHERE tracks.disabled = 0 AND tracks.track_number IS NOT NULL
        """)
        var accs: [Int64: (title: String, artist: String?, byDisc: [Int: Set<Int>])] = [:]
        for row in gapRows {
            guard let aid: Int64 = row["album_id"], let n: Int = row["n"], n > 0 else { continue }
            var acc = accs[aid] ?? ("", nil, [:])
            acc.title = row["album_title"] ?? ""
            acc.artist = row["artist_name"]
            acc.byDisc[row["disc"] ?? 1, default: []].insert(n)
            accs[aid] = acc
        }
        var gapOffenders: [LibraryHygieneReport.TrackGapAlbum] = []
        for (aid, acc) in accs {
            guard acc.byDisc.values.reduce(0, { $0 + $1.count }) >= 2 else { continue }
            var missing: [Int] = []
            for (_, nums) in acc.byDisc.sorted(by: { $0.key < $1.key }) {
                guard let top = nums.max() else { continue }
                missing.append(contentsOf: (1 ... top).filter { !nums.contains($0) })
            }
            guard !missing.isEmpty else { continue }
            gapOffenders.append(.init(id: aid, albumTitle: acc.title, albumArtistName: acc.artist, missingTrackNumbers: Array(missing.prefix(LibraryHygieneReport.maxExamples))))
        }
        gapOffenders.sort { ($0.missingTrackNumbers.count, $0.albumTitle) > ($1.missingTrackNumbers.count, $1.albumTitle) }

        let yrRows = try Row.fetchAll(db, sql: """
            SELECT tracks.id AS id, tracks.title AS title, tracks.year AS year,
                   tracks.album_id AS album_id, albums.title AS album_title, albums.year AS album_year
            FROM tracks LEFT JOIN albums ON albums.id = tracks.album_id
            WHERE tracks.disabled = 0 AND tracks.year IS NOT NULL
              AND (tracks.year < 1900 OR tracks.year > ? OR (albums.year IS NOT NULL AND tracks.year <> albums.year))
            ORDER BY tracks.year ASC, tracks.title ASC
        """, arguments: [maxYear])
        let yrExamples = yrRows.prefix(LibraryHygieneReport.maxExamples).compactMap { row -> LibraryHygieneReport.SuspiciousYearTrack? in
            guard let id: Int64 = row["id"], let y: Int = row["year"] else { return nil }
            let ay: Int? = row["album_year"]
            return .init(id: id, trackTitle: row["title"] ?? "", albumID: row["album_id"], albumTitle: row["album_title"], year: y, albumYear: ay == y ? nil : ay)
        }

        let spRows = try Row.fetchAll(db, sql: """
            SELECT albums.id AS id, albums.title AS title, albums.album_artist_id AS artist_id, COUNT(tracks.id) AS track_count
            FROM albums JOIN tracks ON tracks.album_id = albums.id AND tracks.disabled = 0 GROUP BY albums.id
        """)
        var groups: [String: (display: String, variants: [(id: Int64, artist: Int64?, count: Int)])] = [:]
        for row in spRows {
            guard let title: String = row["title"], !title.isEmpty, let id: Int64 = row["id"] else { continue }
            let key = title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            groups[key, default: (title, [])].variants.append((id, row["artist_id"], row["track_count"] ?? 0))
        }
        var spOffenders: [LibraryHygieneReport.SplitAlbumGroup] = []
        for (_, g) in groups {
            guard g.variants.count >= 2, Set(g.variants.map { $0.artist ?? -1 }).count >= 2 else { continue }
            let shards = g.variants.count { $0.count <= 2 }
            guard shards >= 1, let primary = g.variants.max(by: { $0.count < $1.count }) else { continue }
            spOffenders.append(.init(title: g.display, variantCount: g.variants.count, shardCount: shards, primaryAlbumID: primary.id))
        }
        spOffenders.sort { ($0.variantCount, $0.title) > ($1.variantCount, $1.title) }

        let missTotal = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tracks WHERE disabled = 1") ?? 0
        let missExamples = try Row.fetchAll(db, sql: "SELECT id, title, album_id, file_url FROM tracks WHERE disabled = 1 ORDER BY title ASC LIMIT ?", arguments: [LibraryHygieneReport.maxExamples])
            .compactMap { row -> LibraryHygieneReport.MissingFileTrack? in
                guard let id: Int64 = row["id"] else { return nil }
                return .init(id: id, trackTitle: row["title"] ?? "", albumID: row["album_id"], fileURL: row["file_url"] ?? "")
            }
        return LibraryHygieneReport(
            albumCount: comp?["total"] ?? 0, albumsMissingArtwork: comp?["no_art"] ?? 0,
            albumsMissingYear: comp?["no_year"] ?? 0, albumsMissingMusicBrainzID: comp?["no_mbid"] ?? 0,
            albumsLowResolutionArt: comp?["low_res"] ?? 0,
            trackGapAlbumCount: gapOffenders.count, trackGapAlbums: Array(gapOffenders.prefix(LibraryHygieneReport.maxExamples)),
            suspiciousYearCount: yrRows.count, suspiciousYearTracks: Array(yrExamples),
            splitAlbumCount: spOffenders.count, splitAlbums: Array(spOffenders.prefix(LibraryHygieneReport.maxExamples)),
            missingFileCount: missTotal, missingFiles: missExamples
        )
    }

    private static func refListeningBehaviour(_ db: GRDB.Database, cutoff: Int64) throws -> LibraryListeningReport {
        let importsJoin = """
            LEFT JOIN (SELECT track_id, COUNT(*) AS import_count, MAX(played_at) AS import_last
                       FROM imported_listens WHERE track_id IS NOT NULL GROUP BY track_id) AS imports
            ON imports.track_id = tracks.id
        """
        let lifetimes = try Int.fetchAll(db, sql: "SELECT tracks.play_count + COALESCE(imports.import_count, 0) FROM tracks \(importsJoin) WHERE tracks.disabled = 0")
        let skipRows = try Row.fetchAll(db, sql: """
            SELECT tracks.id AS id, tracks.title AS title, tracks.album_id AS album_id, albums.title AS album_title,
                   tracks.play_count AS plays, tracks.skip_count AS skips, tracks.skip_after_seconds AS bail
            FROM tracks LEFT JOIN albums ON albums.id = tracks.album_id
            WHERE tracks.disabled = 0 AND tracks.skip_count >= ? AND tracks.skip_count > tracks.play_count
            ORDER BY CAST(tracks.skip_count AS REAL) / (tracks.skip_count + tracks.play_count) DESC, tracks.skip_count DESC
        """, arguments: [LibraryStatsRepository.skipCandidateMinimumSkips])
        let skipExamples = skipRows.prefix(LibraryHygieneReport.maxExamples).compactMap { row -> LibraryListeningReport.SkipCandidate? in
            guard let id: Int64 = row["id"] else { return nil }
            let title: String = row["title"] ?? ""
            let albumID: Int64? = row["album_id"]
            let albumTitle: String? = row["album_title"]
            let plays: Int = row["plays"] ?? 0
            let skips: Int = row["skips"] ?? 0
            let bail: Double? = row["bail"]
            return .init(id: id, trackTitle: title, albumID: albumID, albumTitle: albumTitle, playCount: plays, skipCount: skips, averageBailSeconds: bail)
        }
        let dormRows = try Row.fetchAll(db, sql: """
            SELECT tracks.id AS id, tracks.title AS title, tracks.album_id AS album_id, albums.title AS album_title,
                   tracks.play_count + COALESCE(imports.import_count, 0) AS lifetime,
                   MAX(COALESCE(tracks.last_played_at, 0), COALESCE(imports.import_last, 0)) AS last_any
            FROM tracks \(importsJoin) LEFT JOIN albums ON albums.id = tracks.album_id
            WHERE tracks.disabled = 0
              AND tracks.play_count + COALESCE(imports.import_count, 0) >= ?
              AND MAX(COALESCE(tracks.last_played_at, 0), COALESCE(imports.import_last, 0)) > 0
              AND MAX(COALESCE(tracks.last_played_at, 0), COALESCE(imports.import_last, 0)) < ?
            ORDER BY lifetime DESC, last_any ASC
        """, arguments: [LibraryStatsRepository.dormantMinimumLifetimePlays, cutoff])
        let dormExamples = dormRows.prefix(LibraryHygieneReport.maxExamples).compactMap { row -> LibraryListeningReport.DormantFavourite? in
            guard let id: Int64 = row["id"] else { return nil }
            let title: String = row["title"] ?? ""
            let albumID: Int64? = row["album_id"]
            let albumTitle: String? = row["album_title"]
            let lifetime: Int = row["lifetime"] ?? 0
            let lastAny: Int64 = row["last_any"] ?? 0
            return .init(id: id, trackTitle: title, albumID: albumID, albumTitle: albumTitle, lifetimePlays: lifetime, lastPlayedAt: lastAny)
        }
        let abRows = try Row.fetchAll(db, sql: """
            SELECT albums.id AS id, albums.title AS title, artists.name AS artist_name,
                   MAX(CASE WHEN tracks.play_count > 0 OR imports.track_id IS NOT NULL THEN tracks.track_number END) AS played_through,
                   COUNT(*) AS track_count
            FROM tracks
            LEFT JOIN (SELECT DISTINCT track_id FROM imported_listens WHERE track_id IS NOT NULL) AS imports ON imports.track_id = tracks.id
            JOIN albums ON albums.id = tracks.album_id
            LEFT JOIN artists ON artists.id = albums.album_artist_id
            WHERE tracks.disabled = 0 AND tracks.track_number IS NOT NULL
            GROUP BY tracks.album_id
            HAVING COUNT(*) >= ? AND MAX(COALESCE(tracks.disc_number, 1)) <= 1 AND played_through BETWEEN 1 AND ? AND MAX(tracks.track_number) > ?
            ORDER BY track_count DESC, albums.title ASC
        """, arguments: [LibraryStatsRepository.abandonedAlbumMinimumTracks, LibraryStatsRepository.abandonedLeadingTracks, LibraryStatsRepository.abandonedLeadingTracks])
        let abExamples = abRows.prefix(LibraryHygieneReport.maxExamples).compactMap { row -> LibraryListeningReport.AbandonedAlbum? in
            guard let id: Int64 = row["id"] else { return nil }
            let title: String = row["title"] ?? ""
            let artistName: String? = row["artist_name"]
            let playedThrough: Int = row["played_through"] ?? 0
            let trackCount: Int = row["track_count"] ?? 0
            return .init(id: id, albumTitle: title, albumArtistName: artistName, playedThroughTrack: playedThrough, trackCount: trackCount)
        }
        return LibraryListeningReport(
            trackCount: lifetimes.count, playedTrackCount: lifetimes.count { $0 > 0 },
            giniCoefficient: LibraryStatsRepository.gini(lifetimes),
            skipCandidateCount: skipRows.count, skipCandidates: Array(skipExamples),
            dormantFavouriteCount: dormRows.count, dormantFavourites: Array(dormExamples),
            abandonedAlbumCount: abRows.count, abandonedAlbums: Array(abExamples)
        )
    }

    private static func refListeningTime(_ db: GRDB.Database) throws -> LibraryListeningTimeReport {
        let allPlays = "SELECT played_at FROM play_history UNION ALL SELECT played_at FROM imported_listens"
        let artistPlays = """
            SELECT lower(trim(artists.name)) AS artist, artists.name AS display, play_history.played_at AS played_at
            FROM play_history JOIN tracks ON tracks.id = play_history.track_id JOIN artists ON artists.id = tracks.artist_id
            UNION ALL SELECT lower(trim(artist)), artist, played_at FROM imported_listens
        """
        let cells = try Row.fetchAll(db, sql: """
            SELECT CAST(strftime('%w', played_at, 'unixepoch', 'localtime') AS INTEGER) AS weekday,
                   CAST(strftime('%H', played_at, 'unixepoch', 'localtime') AS INTEGER) AS hour, COUNT(*) AS cnt
            FROM (\(allPlays)) GROUP BY weekday, hour ORDER BY weekday, hour
        """).compactMap { row -> LibraryListeningTimeReport.HourWeekdayCount? in
            guard let w: Int = row["weekday"], let h: Int = row["hour"] else { return nil }
            return .init(weekday: w, hour: h, count: row["cnt"] ?? 0)
        }
        let discovery = try Row.fetchAll(db, sql: """
            WITH first_seen AS (SELECT artist, MIN(played_at) AS first_at FROM (\(artistPlays)) GROUP BY artist)
            SELECT CAST(strftime('%Y', first_at, 'unixepoch', 'localtime') AS INTEGER) AS year,
                   CAST(strftime('%m', first_at, 'unixepoch', 'localtime') AS INTEGER) AS month, COUNT(*) AS cnt
            FROM first_seen GROUP BY year, month ORDER BY year, month
        """).compactMap { row -> LibraryListeningTimeReport.MonthlyDiscovery? in
            guard let y: Int = row["year"], let m: Int = row["month"] else { return nil }
            return .init(year: y, month: m, newArtists: row["cnt"] ?? 0)
        }
        let seasonal = try Row.fetchAll(db, sql: """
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
        """, arguments: [LibraryStatsRepository.seasonalMinimumPlays, LibraryStatsRepository.seasonalMinimumYears, LibraryStatsRepository.seasonalMinimumShare])
            .compactMap { row -> LibraryListeningTimeReport.SeasonalArtist? in
                guard let m: Int = row["month"] else { return nil }
                return .init(name: row["display"] ?? "", peakMonth: m, peakMonthPlays: row["cnt"] ?? 0, totalPlays: row["total"] ?? 0)
            }
        return LibraryListeningTimeReport(totalPlays: cells.reduce(0) { $0 + $1.count }, heatmap: cells, discoveryByMonth: discovery, seasonalArtists: seasonal)
    }

    private static func refPodcastReport(_ db: GRDB.Database, now: Double) throws -> LibraryPodcastReport {
        let deadCutoff = now - Double(LibraryStatsRepository.podcastDeadFeedDays) * 86400
        let reapCutoff = now - Double(LibraryStatsRepository.podcastReapableAgeDays) * 86400
        let rateCutoff = now - Double(LibraryStatsRepository.podcastRateWindowWeeks) * 7 * 86400
        let shows = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM podcasts") ?? 0
        let backlog = try Double.fetchOne(db, sql: """
            SELECT COALESCE(SUM(CASE WHEN state.play_state = 'played' THEN 0
                WHEN state.play_state = 'inProgress' THEN MAX(0, COALESCE(episodes.duration, 0) - COALESCE(state.play_position, 0))
                ELSE COALESCE(episodes.duration, 0) END), 0)
            FROM podcast_episodes AS episodes JOIN podcasts ON podcasts.id = episodes.podcast_id
            LEFT JOIN podcast_episode_state AS state ON state.podcast_id = episodes.podcast_id AND state.guid = episodes.guid
        """) ?? 0
        let recent = try Double.fetchOne(db, sql: """
            SELECT COALESCE(SUM(CASE WHEN state.play_state = 'played' THEN COALESCE(episodes.duration, 0) ELSE COALESCE(state.play_position, 0) END), 0)
            FROM podcast_episode_state AS state JOIN podcasts ON podcasts.id = state.podcast_id
            JOIN podcast_episodes AS episodes ON episodes.podcast_id = state.podcast_id AND episodes.guid = state.guid
            WHERE state.play_state IN ('played', 'inProgress') AND COALESCE(state.completed_at, state.last_played_at) >= ?
        """, arguments: [rateCutoff]) ?? 0
        let deadRows = try Row.fetchAll(db, sql: """
            SELECT podcasts.id AS id, podcasts.title AS title, MAX(episodes.published_at) AS latest
            FROM podcasts JOIN podcast_episodes AS episodes ON episodes.podcast_id = podcasts.id
            GROUP BY podcasts.id HAVING latest IS NOT NULL AND latest < ? ORDER BY latest ASC
        """, arguments: [deadCutoff])
        let deadEx = deadRows.prefix(LibraryHygieneReport.maxExamples).compactMap { row -> LibraryPodcastReport.DeadFeed? in
            guard let id: Int64 = row["id"] else { return nil }
            return .init(id: id, title: row["title"] ?? "", lastPublishedAt: row["latest"] ?? 0)
        }
        let dl = try Row.fetchOne(db, sql: """
            SELECT COUNT(*) AS cnt, COALESCE(SUM(state.download_bytes), 0) AS bytes
            FROM podcast_episode_state AS state JOIN podcasts ON podcasts.id = state.podcast_id
            JOIN podcast_episodes AS episodes ON episodes.podcast_id = state.podcast_id AND episodes.guid = state.guid
            WHERE state.download_state = 'downloaded'
        """)
        let unp = try Row.fetchAll(db, sql: """
            SELECT podcasts.id AS id, podcasts.title AS title, COUNT(*) AS cnt, COALESCE(SUM(state.download_bytes), 0) AS bytes
            FROM podcast_episode_state AS state JOIN podcasts ON podcasts.id = state.podcast_id
            JOIN podcast_episodes AS episodes ON episodes.podcast_id = state.podcast_id AND episodes.guid = state.guid
            WHERE state.download_state = 'downloaded' AND state.play_state = 'unplayed'
            GROUP BY podcasts.id ORDER BY bytes DESC, podcasts.title ASC
        """).compactMap { row -> LibraryPodcastReport.UnplayedDownloads? in
            guard let id: Int64 = row["id"] else { return nil }
            return .init(id: id, title: row["title"] ?? "", episodeCount: row["cnt"] ?? 0, bytes: row["bytes"] ?? 0)
        }
        let reap = try Row.fetchOne(db, sql: """
            SELECT COUNT(*) AS cnt, COALESCE(SUM(state.download_bytes), 0) AS bytes
            FROM podcast_episode_state AS state JOIN podcasts ON podcasts.id = state.podcast_id
            WHERE state.play_state = 'played' AND state.download_state = 'downloaded' AND state.download_path IS NOT NULL
              AND COALESCE(state.completed_at, state.last_played_at, 0) < ? AND COALESCE(state.completed_at, state.last_played_at, 0) > 0
        """, arguments: [reapCutoff])
        return LibraryPodcastReport(
            subscribedShowCount: shows, backlogSeconds: backlog,
            weeklyListeningSeconds: recent / Double(LibraryStatsRepository.podcastRateWindowWeeks),
            deadFeedCount: deadRows.count, deadFeeds: Array(deadEx),
            downloadedEpisodeCount: dl?["cnt"] ?? 0, downloadedBytes: dl?["bytes"] ?? 0,
            unplayedDownloadShowCount: unp.count, unplayedDownloadEpisodeCount: unp.reduce(0) { $0 + $1.episodeCount },
            unplayedDownloadBytes: unp.reduce(0) { $0 + $1.bytes }, unplayedDownloads: Array(unp.prefix(LibraryHygieneReport.maxExamples)),
            reapableEpisodeCount: reap?["cnt"] ?? 0, reapableBytes: reap?["bytes"] ?? 0
        )
    }

    private static func refReapable(_ db: GRDB.Database, now: Double) throws -> [LibraryStatsRepository.ReapableEpisode] {
        let cutoff = now - Double(LibraryStatsRepository.podcastReapableAgeDays) * 86400
        return try Row.fetchAll(db, sql: """
            SELECT state.podcast_id AS pid, state.guid AS guid
            FROM podcast_episode_state AS state JOIN podcasts ON podcasts.id = state.podcast_id
            WHERE state.play_state = 'played' AND state.download_state = 'downloaded' AND state.download_path IS NOT NULL
              AND COALESCE(state.completed_at, state.last_played_at, 0) < ? AND COALESCE(state.completed_at, state.last_played_at, 0) > 0
        """, arguments: [cutoff]).compactMap { row in
            guard let pid: Int64 = row["pid"], let g: String = row["guid"] else { return nil }
            return .init(podcastID: pid, guid: g)
        }
    }

    private static func refPodcastBehaviour(_ db: GRDB.Database) throws -> LibraryPodcastBehaviourReport {
        let comps = try Row.fetchAll(db, sql: """
            SELECT podcasts.id AS id, podcasts.title AS title,
                   SUM(CASE WHEN state.play_state = 'played' THEN 1 ELSE 0 END) AS played,
                   SUM(CASE WHEN state.play_state = 'inProgress' THEN 1 ELSE 0 END) AS stalled,
                   AVG(CASE WHEN state.play_state = 'inProgress' AND state.play_position > 0 THEN state.play_position END) AS abandon
            FROM podcast_episode_state AS state JOIN podcasts ON podcasts.id = state.podcast_id
            GROUP BY podcasts.id HAVING played + stalled >= ?
            ORDER BY CAST(played AS REAL) / (played + stalled) ASC, podcasts.title ASC LIMIT \(LibraryHygieneReport.maxExamples)
        """, arguments: [LibraryStatsRepository.podcastCompletionMinimumStarted]).compactMap { row -> LibraryPodcastBehaviourReport.ShowCompletion? in
            guard let id: Int64 = row["id"] else { return nil }
            let title: String = row["title"] ?? ""
            let played: Int = row["played"] ?? 0
            let stalled: Int = row["stalled"] ?? 0
            let abandon: Double? = row["abandon"]
            return .init(id: id, title: title, playedCount: played, inProgressCount: stalled, meanAbandonSeconds: abandon)
        }
        let creepRows = try Row.fetchAll(db, sql: """
            SELECT podcasts.id AS id, podcasts.title AS title,
                   CAST(strftime('%Y', episodes.published_at, 'unixepoch', 'localtime') AS INTEGER) AS year,
                   AVG(episodes.duration) AS mean_duration, COUNT(*) AS episode_count
            FROM podcast_episodes AS episodes JOIN podcasts ON podcasts.id = episodes.podcast_id
            WHERE episodes.published_at IS NOT NULL AND episodes.duration IS NOT NULL AND episodes.duration > 0
            GROUP BY podcasts.id, year HAVING episode_count >= ? ORDER BY podcasts.id, year
        """, arguments: [LibraryStatsRepository.podcastCreepMinimumEpisodesPerYear])
        var byShow: [Int64: [(title: String, year: Int, mean: Double)]] = [:]
        for row in creepRows {
            guard let id: Int64 = row["id"], let y: Int = row["year"] else { continue }
            byShow[id, default: []].append((row["title"] ?? "", y, row["mean_duration"] ?? 0))
        }
        let creeps = byShow.compactMap { id, yrs -> LibraryPodcastBehaviourReport.ShowCreep? in
            guard let f = yrs.first, let l = yrs.last, f.year < l.year else { return nil }
            return .init(id: id, title: f.title, firstYear: f.year, firstYearMeanSeconds: f.mean, latestYear: l.year, latestYearMeanSeconds: l.mean)
        }.sorted { $0.creep > $1.creep }
        let ttlRows = try Row.fetchAll(db, sql: """
            SELECT podcasts.id AS id, podcasts.title AS title,
                   MIN(COALESCE(state.completed_at, state.last_played_at), COALESCE(state.last_played_at, state.completed_at)) - episodes.published_at AS gap
            FROM podcast_episode_state AS state JOIN podcasts ON podcasts.id = state.podcast_id
            JOIN podcast_episodes AS episodes ON episodes.podcast_id = state.podcast_id AND episodes.guid = state.guid
            WHERE state.play_state IN ('played', 'inProgress') AND episodes.published_at IS NOT NULL
              AND COALESCE(state.completed_at, state.last_played_at) IS NOT NULL
        """)
        var gaps: [Int64: (title: String, values: [Double])] = [:]
        for row in ttlRows {
            guard let id: Int64 = row["id"] else { continue }
            gaps[id, default: (row["title"] ?? "", [])].values.append(max(0, (row["gap"] as Double?) ?? 0))
        }
        let ttl = gaps.compactMap { id, show -> LibraryPodcastBehaviourReport.ShowTimeToListen? in
            guard show.values.count >= LibraryStatsRepository.podcastTimeToListenMinimumSamples else { return nil }
            let s = show.values.sorted()
            let m = s.count / 2
            let med = s.count.isMultiple(of: 2) ? (s[m - 1] + s[m]) / 2 : s[m]
            return .init(id: id, title: show.title, medianSeconds: med, sampleCount: show.values.count)
        }.sorted { $0.medianSeconds < $1.medianSeconds }
        return LibraryPodcastBehaviourReport(
            completions: comps,
            creeps: Array(creeps.prefix(LibraryHygieneReport.maxExamples)),
            timeToListen: Array(ttl.prefix(LibraryHygieneReport.maxExamples))
        )
    }
}
