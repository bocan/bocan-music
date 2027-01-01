import Foundation
import Testing
@testable import Persistence

@Suite("REGEXP cache and bulk Wave 2 repository helpers")
struct PerformanceHelpersAndRegexpTests {
    private func makeDB() async throws -> Database {
        try await Database(location: .inMemory)
    }

    private func makeTrack(url: String, duration: Double, title: String, artistID: Int64?, albumID: Int64?) -> Track {
        Track(
            fileURL: url,
            fileSize: 10,
            fileMtime: 100,
            fileFormat: "flac",
            duration: duration,
            title: title,
            artistID: artistID,
            albumID: albumID,
            disabled: false,
            addedAt: 1,
            updatedAt: 1
        )
    }

    @Test("REGEXP matches NSRegularExpression case-insensitive semantics on ASCII, Unicode, invalid, and LRU-evicted patterns")
    func regexpEquivalence() async throws {
        let db = try await makeDB()
        let titles = [
            "Symphony No. 5 in C Minor",
            "Violin Concerto in D",
            "Piano Sonata Op. 13",
            "Nocturne Op. 9",
            "Café au lait",
            "Über alles",
            "Große Straße",
            "Kind of ſong",
            "Kelvin scale",
            "Simple [bracket] (paren) + $ ^ . * ?",
            "日本語のタイトル",
            "",
        ]
        try await db.write { conn in
            for (idx, title) in titles.enumerated() {
                try conn.execute(
                    sql: """
                    INSERT INTO tracks (file_url, file_size, file_mtime, file_format, duration, title, added_at, updated_at)
                    VALUES (?, 100, 1, 'flac', 100.0, ?, 1, 1)
                    """,
                    arguments: ["file:///t/\(idx).flac", title]
                )
            }
        }
        try await self.verifyRegexpPatterns(db: db, titles: titles)
        let nullCheck: Int = try await db.read { conn in
            try Int.fetchOne(conn, sql: "SELECT (NULL REGEXP 'a') + ('a' REGEXP NULL) + (NULL REGEXP NULL)") ?? -1
        }
        #expect(nullCheck == 0)
        for idx in 0 ..< 80 {
            let pat = "symphony|token\(idx)"
            let cnt: Int = try await db.read { conn in
                try Int.fetchOne(conn, sql: "SELECT COUNT(*) FROM tracks WHERE title REGEXP ?", arguments: [pat]) ?? -1
            }
            #expect(cnt == 1, "LRU mismatch for \(pat)")
        }
    }

    private func verifyRegexpPatterns(db: Database, titles: [String]) async throws {
        let patterns = [
            "(?i)symphony|concerto|sonata", "CONCERTO|NOCTURNE", "café", "strasse",
            "song", "kelvin", "日本語", "\\[bracket\\]", "^simple", "(unclosed", "",
        ]
        for pattern in patterns {
            let expected: [String] = {
                guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else {
                    return []
                }
                return titles.filter { title in
                    let range = NSRange(location: 0, length: title.utf16.count)
                    return regex.rangeOfFirstMatch(in: title, options: [], range: range).location != NSNotFound
                }
            }()
            let actual: [String] = try await db.read { conn in
                try String.fetchAll(conn, sql: "SELECT title FROM tracks WHERE title REGEXP ? ORDER BY id", arguments: [pattern])
            }
            #expect(actual == expected, "Mismatch for pattern: \(pattern)")
        }
    }

    @Test("Bulk helpers: fetchAll lyrics, fetchAllTrackIDsByPlaylist, fetchTitleAndCoverArtMap, fetchEnabledSeedInfo, fetchResolverIndex")
    func bulkHelpers() async throws {
        let db = try await makeDB()
        let artistRepo = ArtistRepository(database: db)
        let albumRepo = AlbumRepository(database: db)
        let trackRepo = TrackRepository(database: db)
        let artist = try await artistRepo.findOrCreate(name: "Artist A")
        let album1 = try await albumRepo.findOrCreate(title: "Album 1", albumArtistID: artist.id)
        let album2 = try await albumRepo.findOrCreate(title: "Album 2", albumArtistID: artist.id)
        try await CoverArtRepository(database: db).save(CoverArt(hash: "h1", path: "/art/h1.jpg", source: "embedded"))
        if let aid = album1.id {
            try await albumRepo.setCoverArt(albumID: aid, hash: "h1", path: "/art/h1.jpg")
        }
        let ids = try await self.seedBulkTracks(trackRepo: trackRepo, artistID: artist.id, album1ID: album1.id, album2ID: album2.id)
        try await self.verifyLyricsAndPlaylists(db: db, track1: ids.first, track2: ids.second)
        try await self.verifyAlbumSeedResolver(
            albumRepo: albumRepo,
            trackRepo: trackRepo,
            album1ID: album1.id,
            album2ID: album2.id,
            track1: ids.first
        )
    }

    private func seedBulkTracks(
        trackRepo: TrackRepository,
        artistID: Int64?,
        album1ID: Int64?,
        album2ID: Int64?
    ) async throws -> (first: Int64, second: Int64) {
        var track1 = self.makeTrack(url: "file:///a/1.flac", duration: 180, title: "One", artistID: artistID, albumID: album1ID)
        track1.extendedTags = "{}"
        let first = try await trackRepo.insert(track1)
        let second = try await trackRepo.insert(self.makeTrack(
            url: "file:///a/2.flac",
            duration: 210,
            title: "Two",
            artistID: artistID,
            albumID: album2ID
        ))
        var disabled = self.makeTrack(url: "file:///a/3.flac", duration: 240, title: "Disabled", artistID: artistID, albumID: album2ID)
        disabled.disabled = true
        disabled.extendedTags = "{}"
        _ = try await trackRepo.insert(disabled)
        return (first, second)
    }

    private func verifyAlbumSeedResolver(
        albumRepo: AlbumRepository,
        trackRepo: TrackRepository,
        album1ID: Int64?,
        album2ID: Int64?,
        track1: Int64
    ) async throws {
        let albumMap = try await albumRepo.fetchTitleAndCoverArtMap()
        #expect(try albumMap.titles[#require(album1ID)] == "Album 1")
        #expect(try albumMap.titles[#require(album2ID)] == "Album 2")
        #expect(try albumMap.artPaths[#require(album1ID)] == "/art/h1.jpg")
        #expect(try albumMap.artPaths[#require(album2ID)] == nil)
        let seedInfo = try await trackRepo.fetchEnabledSeedInfo()
        #expect(seedInfo.count == 2)
        let byURL = Dictionary(uniqueKeysWithValues: seedInfo.map { ($0.fileURL, $0) })
        #expect(byURL["file:///a/1.flac"]?.hasTagMap == true)
        #expect(byURL["file:///a/2.flac"]?.hasTagMap == false)
        let resolverRows = try await trackRepo.fetchResolverIndex()
        #expect(resolverRows.count == 3)
        #expect(resolverRows.first { $0.id == track1 }?.artistName == "Artist A")
        #expect(resolverRows.first { $0.title == "Disabled" }?.disabled == true)
    }

    private func verifyLyricsAndPlaylists(db: Database, track1: Int64, track2: Int64) async throws {
        let lyricsRepo = LyricsRepository(database: db)
        let playlistRepo = PlaylistRepository(database: db)
        try await lyricsRepo.save(Lyrics(trackID: track1, lyricsText: "Line 1", isSynced: false, source: "embedded"))
        try await lyricsRepo.save(Lyrics(trackID: track2, lyricsText: "[00:01.00]Line 2", isSynced: true, source: "lrclib"))
        let allLyrics = try await lyricsRepo.fetchAll()
        #expect(allLyrics.count == 2)
        #expect(Set(allLyrics.map(\.trackID)) == [track1, track2])
        let p1 = try await playlistRepo.insert(Playlist(name: "P1", createdAt: 1, updatedAt: 1))
        let p2 = try await playlistRepo.insert(Playlist(name: "P2", createdAt: 1, updatedAt: 1))
        try await playlistRepo.replaceMembership(playlistID: p1, ordered: [(track2, 100), (track1, 50)])
        try await playlistRepo.replaceMembership(playlistID: p2, ordered: [(track1, 10)])
        let mapByPlaylist = try await playlistRepo.fetchAllTrackIDsByPlaylist()
        #expect(mapByPlaylist[p1] == [track1, track2])
        #expect(mapByPlaylist[p2] == [track1])
    }

    @Test("ListenImportRepository rematch preserves rowid-ordered memoized matching and overlap deletion")
    func listenRematchEquivalence() async throws {
        let db = try await makeDB()
        let repo = ListenImportRepository(database: db)
        let trackID: Int64 = try await db.write { conn in
            var artist = Artist(name: "Simon & Garfunkel")
            try artist.insert(conn)
            var track = Track(
                fileURL: "file:///lib/sound.flac",
                fileFormat: "flac",
                duration: 185,
                title: "The Sound of Silence - 2015 Remaster",
                artistID: artist.id,
                addedAt: 0,
                updatedAt: 0
            )
            try track.insert(conn)
            return try #require(track.id)
        }
        try await db.write { conn in
            try conn.execute(
                sql: "INSERT INTO play_history (track_id, played_at, duration_played, source) VALUES (?, ?, ?, ?)",
                arguments: [trackID, 10000, 180, "queue"]
            )
        }
        _ = try await repo.insert([
            ImportedListen(playedAt: 10050, artist: "Simon and Garfunkel", title: "The Sound of Silence"),
            ImportedListen(playedAt: 20000, artist: "Simon and Garfunkel", title: "The Sound of Silence"),
            ImportedListen(playedAt: 20010, artist: "Simon and Garfunkel", title: "The Sound of Silence"),
            ImportedListen(playedAt: 20020, artist: "Unknown", title: "Unmatched Song"),
            ImportedListen(playedAt: 20030, artist: "Unknown", title: "Unmatched Song"),
        ])
        let summary = try await repo.rematch()
        #expect(summary.newlyMatched == 3)
        #expect(summary.overlapRemoved == 1)
        let counts = try await repo.counts()
        #expect(counts.total == 4)
        #expect(counts.matched == 2)
    }
}
