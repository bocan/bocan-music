import Foundation
import GRDB
import Testing
@testable import Persistence

extension LibraryStatsDifferentialTests {
    private struct SeedIDs {
        let artists: [Int64]
        let splitMain: Int64
        let splitShard: Int64
        let manyFmt: Int64
        let multiDisc: Int64
        let abandoned: Int64
        let emptyMix: Int64
    }

    static func seedRichEdgeCases(_ db: GRDB.Database, maxYear: Int, now: Int64) throws {
        let ids = try Self.seedArtistsAndAlbums(db)
        try Self.seedSplitAndMixedTracks(db, ids: ids, now: now)
        try Self.seedBoundaryTracks(db, ids: ids, maxYear: maxYear)
        try Self.seedTiedAndAbandonedTracks(db, ids: ids)
        try Self.seedListeningHistory(db)
        try Self.seedPodcastFixtures(db)
    }

    private static func seedArtistsAndAlbums(_ db: GRDB.Database) throws -> SeedIDs {
        let artistNames = ["Café Alpha", "  wade bowen  ", "WADE BOWEN", "Björk", "Zürich", "東京", "Single Artist"]
        var artistIDs: [Int64] = []
        for name in artistNames {
            try db.execute(sql: "INSERT INTO artists (name) VALUES (?)", arguments: [name])
            artistIDs.append(db.lastInsertedRowID)
        }
        try db.execute(sql: "INSERT INTO cover_art (hash, path, width, height) VALUES ('small', '/s', 499, 300)")
        try db.execute(sql: "INSERT INTO cover_art (hash, path, width, height) VALUES ('ok', '/o', 500, 300)")
        try db.execute(sql: "INSERT INTO cover_art (hash, path, width, height) VALUES ('unk', '/u', NULL, 300)")
        func insertAlbum(_ sql: String, args: StatementArguments) throws -> Int64 {
            try db.execute(sql: sql, arguments: args)
            return db.lastInsertedRowID
        }
        return try SeedIDs(
            artists: artistIDs,
            splitMain: insertAlbum(
                "INSERT INTO albums (title, album_artist_id, year, cover_art_hash) VALUES ('  Split LP  ', ?, 1995, 'small')",
                args: [artistIDs[0]]
            ),
            splitShard: insertAlbum(
                "INSERT INTO albums (title, album_artist_id, year, cover_art_hash) VALUES ('split lp', ?, 1995, 'ok')",
                args: [artistIDs[1]]
            ),
            manyFmt: insertAlbum(
                "INSERT INTO albums (title, album_artist_id, year, cover_art_hash) VALUES ('ManyFormats', ?, 2000, 'unk')",
                args: [artistIDs[0]]
            ),
            multiDisc: insertAlbum(
                "INSERT INTO albums (title, album_artist_id, year, musicbrainz_release_id) VALUES ('MultiDisc', ?, 1900, 'mb1')",
                args: [artistIDs[3]]
            ),
            abandoned: insertAlbum(
                "INSERT INTO albums (title, album_artist_id, year) VALUES ('AbandonedLP', ?, 2020)",
                args: [artistIDs[4]]
            ),
            emptyMix: insertAlbum(
                "INSERT INTO albums (title, album_artist_id, year) VALUES ('EmptyFormatMix', ?, 2010)",
                args: [artistIDs[5]]
            )
        )
    }

    private static func seedSplitAndMixedTracks(_ db: GRDB.Database, ids: SeedIDs, now: Int64) throws {
        for idx in 1 ... 3 {
            try db.execute(
                sql: """
                INSERT INTO tracks (file_url, file_size, file_mtime, file_format, duration, title,
                                    artist_id, album_id, track_number, disc_number, year, play_count,
                                    skip_count, last_played_at, replaygain_track_peak, added_at, updated_at,
                                    provenance_suspected, provenance_confidence, provenance_shelf_hz, provenance_analysed_at,
                                    is_lossless, bitrate, sample_rate, bit_depth)
                VALUES (?, 1000, 0, 'FLAC', 180.5, ?, ?, ?, ?, 1, ?, 15, 0, ?, 1.05, 0, 0, 1, 0.9, 17000, 100, 1, NULL, 44100, 16)
                """,
                arguments: ["file:///split/\(idx)", "Track \(idx)", ids.artists[0], ids.splitMain, idx, 1995, now - 100_000_000]
            )
        }
        try db.execute(
            sql: """
            INSERT INTO tracks (file_url, file_size, file_mtime, file_format, duration, title,
                                artist_id, album_id, track_number, disc_number, year, added_at, updated_at,
                                is_lossless, bitrate, provenance_suspected, provenance_confidence)
            VALUES ('file:///shard/1', 500, 0, 'mp3', 120, 'LossySuspect', ?, ?, 1, 1, 1996, 0, 0, 0, 640, 1, NULL)
            """,
            arguments: [ids.artists[1], ids.splitShard]
        )
        try self.seedEmptyFormatMix(db, artistID: ids.artists[5], albumID: ids.emptyMix)
        for idx in 0 ..< 70 {
            try db.execute(
                sql: """
                INSERT INTO tracks (file_url, file_size, file_mtime, file_format, duration, title,
                                    artist_id, album_id, track_number, disc_number, bitrate, is_lossless,
                                    added_at, updated_at)
                VALUES (?, 100, 0, ?, 100, ?, ?, ?, ?, 1, ?, 0, 0, 0)
                """,
                arguments: [
                    "file:///mf/\(idx)",
                    String(format: "f%02d", idx),
                    "MF \(idx)",
                    ids.artists[0],
                    ids.manyFmt,
                    idx + 1,
                    64 + idx * 10,
                ]
            )
        }
    }

    private static func seedEmptyFormatMix(_ db: GRDB.Database, artistID: Int64, albumID: Int64) throws {
        try db.execute(
            sql: """
            INSERT INTO tracks (file_url, file_size, file_mtime, file_format, duration, title,
                                artist_id, album_id, added_at, updated_at, is_lossless)
            VALUES ('file:///em/1', 100, 0, 'flac', 60, 'EM1', ?, ?, 0, 0, 1)
            """,
            arguments: [artistID, albumID]
        )
        try db.execute(
            sql: """
            INSERT INTO tracks (file_url, file_size, file_mtime, file_format, duration, title,
                                artist_id, album_id, added_at, updated_at, is_lossless)
            VALUES ('file:///em/2', 100, 0, '', 60, 'EM2', ?, ?, 0, 0, NULL)
            """,
            arguments: [artistID, albumID]
        )
    }

    private static func seedBoundaryTracks(_ db: GRDB.Database, ids: SeedIDs, maxYear: Int) throws {
        let boundaryYears: [Int?] = [-5, 0, 1899, 1900, maxYear, maxYear + 1, 99999, nil]
        for (idx, yr) in boundaryYears.enumerated() {
            let disc = idx < 4 ? 1 : 2
            let tNum = idx == 3 ? 68 : (idx + 1)
            try db.execute(
                sql: """
                INSERT INTO tracks (file_url, file_size, file_mtime, file_format, duration, title,
                                    artist_id, album_id, track_number, disc_number, year, play_count,
                                    skip_count, replaygain_track_peak, added_at, updated_at)
                VALUES (?, 100, 0, 'CAFÉ', 200, ?, ?, ?, ?, ?, ?, ?, ?, 1.0, 0, 0)
                """,
                arguments: [
                    "file:///bd/\(idx)",
                    "Café \(idx)",
                    ids.artists[3],
                    ids.multiDisc,
                    tNum,
                    disc,
                    yr,
                    idx == 0 ? 1500 : 2,
                    idx == 1 ? 5 : 0,
                ]
            )
        }
        try db.execute(
            sql: """
            INSERT INTO tracks (file_url, file_size, file_mtime, file_format, duration, title,
                                artist_id, album_id, track_number, disc_number, year, added_at, updated_at, disabled)
            VALUES ('file:///bd/dup', 100, 0, 'flac', 200, 'Dup', ?, ?, 1, 1, 1900, 0, 0, 0)
            """,
            arguments: [ids.artists[3], ids.multiDisc]
        )
        try db.execute(
            sql: """
            INSERT INTO tracks (file_url, file_size, file_mtime, file_format, duration, title,
                                artist_id, album_id, year, added_at, updated_at)
            VALUES ('file:///single/1', 100, 0, 'ogg', 42, 'Solo', ?, NULL, 2005, 0, 0)
            """,
            arguments: [ids.artists[6]]
        )
    }

    private static func seedTiedAndAbandonedTracks(_ db: GRDB.Database, ids: SeedIDs) throws {
        for idx in 1 ... 6 {
            try db.execute(
                sql: """
                INSERT INTO tracks (file_url, file_size, file_mtime, file_format, duration, title,
                                    artist_id, album_id, track_number, disc_number, play_count,
                                    skip_count, skip_after_seconds, added_at, updated_at)
                VALUES (?, 100, 0, 'mp3', 180, ?, ?, ?, ?, 1, ?, ?, ?, 0, 0)
                """,
                arguments: [
                    "file:///ab/\(idx)",
                    "Ab \(idx)",
                    ids.artists[4],
                    ids.abandoned,
                    idx,
                    idx <= 2 ? 1 : 0,
                    idx == 4 ? 4 : 0,
                    idx == 4 ? 12.5 : nil,
                ]
            )
        }
        for idx in 0 ..< 55 {
            try db.execute(
                sql: """
                INSERT INTO tracks (file_url, file_size, file_mtime, file_format, duration, title,
                                    artist_id, album_id, year, disabled, added_at, updated_at)
                VALUES (?, 10, 0, 'mp3', 10, ?, NULL, NULL, 0, 1, 0, 0)
                """,
                arguments: ["file:///miss/\(idx)", "Missing \(idx % 10)"]
            )
            try db.execute(
                sql: """
                INSERT INTO tracks (file_url, file_size, file_mtime, file_format, duration, title,
                                    artist_id, album_id, year, replaygain_track_peak, provenance_suspected,
                                    provenance_confidence, is_lossless, added_at, updated_at)
                VALUES (?, 10, 0, 'flac', 10, ?, NULL, NULL, 0, ?, 1, ?, 1, 0, 0)
                """,
                arguments: ["file:///tie/\(idx)", "Tie \(55 - idx)", 1.0 + Double(idx % 7) * 0.1, idx < 20 ? 0.8 : nil]
            )
        }
    }

    private static func fixtureEpoch(_ year: Int, _ month: Int, _ day: Int, _ hour: Int) -> Int64 {
        let cal = Calendar.current
        let date = cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour)) ?? Date(timeIntervalSince1970: 0)
        return Int64(date.timeIntervalSince1970)
    }

    private static func seedListeningHistory(_ db: GRDB.Database) throws {
        let timestamps: [Int64] = [
            Self.fixtureEpoch(1975, 6, 15, 10),
            Self.fixtureEpoch(2024, 3, 10, 1), Self.fixtureEpoch(2024, 3, 10, 3),
            Self.fixtureEpoch(2024, 3, 31, 1), Self.fixtureEpoch(2024, 3, 31, 3),
            Self.fixtureEpoch(2024, 10, 27, 1), Self.fixtureEpoch(2024, 10, 27, 3),
            Self.fixtureEpoch(2024, 11, 3, 1), Self.fixtureEpoch(2024, 11, 3, 3),
            Self.fixtureEpoch(2036, 1, 5, 22),
        ]
        for (idx, ts) in timestamps.enumerated() {
            try db.execute(
                sql: "INSERT INTO play_history (track_id, played_at, duration_played, source) VALUES (1, ?, 100, 'local')",
                arguments: [ts]
            )
            try db.execute(
                sql: "INSERT INTO imported_listens (source, played_at, artist, title) VALUES ('lastfm', ?, 'wade bowen', ?)",
                arguments: [ts + Int64(idx), "T\(idx)"]
            )
        }
        for year in [2021, 2022] {
            for day in 1 ... 3 {
                try db.execute(
                    sql: "INSERT INTO imported_listens (source, played_at, artist, title) VALUES ('lastfm', ?, 'Equinox', ?)",
                    arguments: [Self.fixtureEpoch(year, 6, day, 12), "J\(year)-\(day)"]
                )
                try db.execute(
                    sql: "INSERT INTO imported_listens (source, played_at, artist, title) VALUES ('lastfm', ?, 'Equinox', ?)",
                    arguments: [Self.fixtureEpoch(year, 12, day, 12), "D\(year)-\(day)"]
                )
            }
        }
    }

    private static func seedPodcastFixtures(_ db: GRDB.Database) throws {
        let dnow = Date().timeIntervalSince1970
        try db.execute(sql: "INSERT INTO podcasts (feed_url, title, added_at) VALUES ('https://ex/1.xml', 'Show A', 0)")
        let p1 = db.lastInsertedRowID
        try db.execute(sql: "INSERT INTO podcasts (feed_url, title, added_at) VALUES ('https://ex/2.xml', 'Show B', 0)")
        let p2 = db.lastInsertedRowID
        for idx in 0 ..< 3 {
            let pub68 = Double(Self.fixtureEpoch(1968, 5, idx + 1, 12))
            let pub24 = Double(Self.fixtureEpoch(2024, 5, idx + 1, 12))
            try db.execute(
                sql: """
                INSERT INTO podcast_episodes (podcast_id, guid, title, audio_url, duration, published_at, added_at)
                VALUES (?, ?, 'e', 'u', 1800, ?, 0)
                """,
                arguments: [p1, "old-\(idx)", pub68]
            )
            try db.execute(
                sql: """
                INSERT INTO podcast_episode_state (podcast_id, guid, play_position, play_state, last_played_at,
                                                   completed_at, download_state, download_path, download_bytes)
                VALUES (?, ?, 1800, 'played', ?, ?, 'downloaded', '/tmp/x', 1000)
                """,
                arguments: [p1, "old-\(idx)", pub68 - 100, dnow - 120 * 86400]
            )
            try db.execute(
                sql: """
                INSERT INTO podcast_episodes (podcast_id, guid, title, audio_url, duration, published_at, added_at)
                VALUES (?, ?, 'e', 'u', 3600, ?, 0)
                """,
                arguments: [p1, "new-\(idx)", pub24]
            )
            try db.execute(
                sql: """
                INSERT INTO podcast_episode_state (podcast_id, guid, play_position, play_state, last_played_at,
                                                   download_state, download_bytes)
                VALUES (?, ?, 900, 'inProgress', ?, 'downloaded', 2000)
                """,
                arguments: [p1, "new-\(idx)", dnow - 7 * 86400]
            )
        }
        try Self.seedPodcastOrphans(db, podcastID: p2, now: dnow)
    }

    private static func seedPodcastOrphans(_ db: GRDB.Database, podcastID: Int64, now: Double) throws {
        try db.execute(
            sql: """
            INSERT INTO podcast_episode_state (podcast_id, guid, play_position, play_state, completed_at,
                                               download_state, download_path, download_bytes)
            VALUES (?, 'orphan', 0, 'played', ?, 'downloaded', '/tmp/o', 5000)
            """,
            arguments: [podcastID, now - 100 * 86400]
        )
        try db.execute(
            sql: """
            INSERT INTO podcast_episodes (podcast_id, guid, title, audio_url, duration, published_at, added_at)
            VALUES (?, 'nostate', 'ns', 'u', 777, ?, 0)
            """,
            arguments: [podcastID, now - 200 * 86400]
        )
    }
}
