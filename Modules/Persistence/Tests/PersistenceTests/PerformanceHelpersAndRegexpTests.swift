import Foundation
import Testing
@testable import Persistence

@Suite("REGEXP cache and bulk Wave 2 repository helpers")
struct PerformanceHelpersAndRegexpTests {
    private func makeDB() async throws -> Database {
        try await Database(location: .inMemory)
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
            "Kind of ſong", // U+017F long s
            "Kelvin scale", // U+212A Kelvin sign
            "Simple [bracket] (paren) + $ ^ . * ?",
            "日本語のタイトル",
            "",
        ]
        try await db.write { g in
            for (i, t) in titles.enumerated() {
                try g.execute(
                    sql: """
                    INSERT INTO tracks (file_url, file_size, file_mtime, file_format, duration, title, added_at, updated_at)
                    VALUES (?, 100, 1, 'flac', 100.0, ?, 1, 1)
                    """,
                    arguments: ["file:///t/\(i).flac", t]
                )
            }
        }

        let patterns = [
            "(?i)symphony|concerto|sonata",
            "CONCERTO|NOCTURNE",
            "café",
            "strasse", // should match "Straße" via ICU fallback
            "song", // should match "ſong" via ICU fallback
            "kelvin", // should match "Kelvin" via ICU fallback
            "日本語",
            "\\[bracket\\]",
            "^simple",
            "(unclosed", // invalid regex -> false
            "", // empty pattern -> matches non-null via NSRegularExpression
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
            let actual: [String] = try await db.read { g in
                try String.fetchAll(
                    g,
                    sql: "SELECT title FROM tracks WHERE title REGEXP ? ORDER BY id",
                    arguments: [pattern]
                )
            }
            #expect(actual == expected, "Mismatch for pattern: \(pattern)")
        }

        // NULL safety
        let nullCheck: Int = try await db.read { g in
            try Int.fetchOne(g, sql: "SELECT (NULL REGEXP 'a') + ('a' REGEXP NULL) + (NULL REGEXP NULL)") ?? -1
        }
        #expect(nullCheck == 0)

        // LRU eviction (> 64 distinct patterns) must remain exact
        for i in 0 ..< 80 {
            let pat = "symphony|token\(i)"
            let cnt: Int = try await db.read { g in
                try Int.fetchOne(g, sql: "SELECT COUNT(*) FROM tracks WHERE title REGEXP ?", arguments: [pat]) ?? -1
            }
            #expect(cnt == 1, "LRU mismatch for \(pat)")
        }
    }

    @Test("Bulk helpers: fetchAll lyrics, fetchAllTrackIDsByPlaylist, fetchTitleAndCoverArtMap, fetchEnabledSeedInfo, fetchResolverIndex")
    func bulkHelpers() async throws {
        let db = try await makeDB()
        let artistRepo = ArtistRepository(database: db)
        let albumRepo = AlbumRepository(database: db)
        let trackRepo = TrackRepository(database: db)
        let lyricsRepo = LyricsRepository(database: db)
        let playlistRepo = PlaylistRepository(database: db)
        let coverArtRepo = CoverArtRepository(database: db)

        let artist = try await artistRepo.findOrCreate(name: "Artist A")
        var album1 = try await albumRepo.findOrCreate(title: "Album 1", albumArtistID: artist.id)
        let album2 = try await albumRepo.findOrCreate(title: "Album 2", albumArtistID: artist.id)
        try await coverArtRepo.save(CoverArt(hash: "h1", path: "/art/h1.jpg", source: "embedded"))
        if let aid = album1.id {
            try await albumRepo.setCoverArt(albumID: aid, hash: "h1", path: "/art/h1.jpg")
            album1.coverArtPath = "/art/h1.jpg"
        }

        let t1 = try await trackRepo.insert(Track(
            fileURL: "file:///a/1.flac", fileSize: 10, fileMtime: 100, fileFormat: "flac",
            duration: 180, title: "One", artistID: artist.id, albumID: album1.id,
            disabled: false, extendedTags: "{}", addedAt: 1, updatedAt: 1
        ))
        let t2 = try await trackRepo.insert(Track(
            fileURL: "file:///a/2.flac", fileSize: 20, fileMtime: 200, fileFormat: "flac",
            duration: 210, title: "Two", artistID: artist.id, albumID: album2.id,
            disabled: false, extendedTags: nil, addedAt: 2, updatedAt: 2
        ))
        _ = try await trackRepo.insert(Track(
            fileURL: "file:///a/3.flac", fileSize: 30, fileMtime: 300, fileFormat: "flac",
            duration: 240, title: "Disabled", artistID: artist.id, albumID: album2.id,
            disabled: true, extendedTags: "{}", addedAt: 3, updatedAt: 3
        ))

        try await lyricsRepo.save(Lyrics(trackID: t1, lyricsText: "Line 1", isSynced: false, source: "embedded"))
        try await lyricsRepo.save(Lyrics(trackID: t2, lyricsText: "[00:01.00]Line 2", isSynced: true, source: "lrclib"))
        let allLyrics = try await lyricsRepo.fetchAll()
        #expect(allLyrics.count == 2)
        #expect(Set(allLyrics.map(\.trackID)) == [t1, t2])

        let p1 = try await playlistRepo.insert(Playlist(name: "P1", createdAt: 1, updatedAt: 1))
        let p2 = try await playlistRepo.insert(Playlist(name: "P2", createdAt: 1, updatedAt: 1))
        try await playlistRepo.replaceMembership(playlistID: p1, ordered: [(t2, 100), (t1, 50)])
        try await playlistRepo.replaceMembership(playlistID: p2, ordered: [(t1, 10)])
        let mapByPlaylist = try await playlistRepo.fetchAllTrackIDsByPlaylist()
        #expect(mapByPlaylist[p1] == [t1, t2])
        #expect(mapByPlaylist[p2] == [t1])

        let albumMap = try await albumRepo.fetchTitleAndCoverArtMap()
        #expect(albumMap.titles[album1.id!] == "Album 1")
        #expect(albumMap.titles[album2.id!] == "Album 2")
        #expect(albumMap.artPaths[album1.id!] == "/art/h1.jpg")
        #expect(albumMap.artPaths[album2.id!] == nil)

        let seedInfo = try await trackRepo.fetchEnabledSeedInfo()
        #expect(seedInfo.count == 2)
        let byURL = Dictionary(uniqueKeysWithValues: seedInfo.map { ($0.fileURL, $0) })
        #expect(byURL["file:///a/1.flac"]?.hasTagMap == true)
        #expect(byURL["file:///a/2.flac"]?.hasTagMap == false)

        let resolverRows = try await trackRepo.fetchResolverIndex()
        #expect(resolverRows.count == 3)
        #expect(resolverRows.first { $0.id == t1 }?.artistName == "Artist A")
        #expect(resolverRows.first { $0.title == "Disabled" }?.disabled == true)
    }

    @Test("ListenImportRepository rematch preserves rowid-ordered memoized matching and overlap deletion")
    func listenRematchEquivalence() async throws {
        let db = try await makeDB()
        let repo = ListenImportRepository(database: db)
        let trackID: Int64 = try await db.write { g in
            var artist = Artist(name: "Simon & Garfunkel")
            try artist.insert(g)
            var track = Track(
                fileURL: "file:///lib/sound.flac", fileFormat: "flac", duration: 185,
                title: "The Sound of Silence - 2015 Remaster", artistID: artist.id,
                addedAt: 0, updatedAt: 0
            )
            try track.insert(g)
            return try #require(track.id)
        }
        try await db.write { g in
            try g.execute(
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
