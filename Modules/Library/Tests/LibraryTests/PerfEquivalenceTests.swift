import CoreGraphics
import Foundation
import ImageIO
import Metadata
import Persistence
import Testing
import UniformTypeIdentifiers
@testable import Library

@Suite("Performance equivalence and edge cases")
struct PerfEquivalenceTests {
    private func makeDB() async throws -> Database {
        try await Database(location: .inMemory)
    }

    private func makeTrack(
        url: String,
        title: String,
        artistID: Int64?,
        duration: Double = 200,
        disabled: Bool = false
    ) -> Track {
        Track(
            fileURL: url,
            fileFormat: "flac",
            duration: duration,
            title: title,
            artistID: artistID,
            disabled: disabled,
            addedAt: 1,
            updatedAt: 1
        )
    }

    private func trackResolverSeedTracks(trackRepo: TrackRepository, artistRepo: ArtistRepository) async throws -> [Int64] {
        let beatles = try await artistRepo.findOrCreate(name: "The Beatles")
        let cafe = try await artistRepo.findOrCreate(name: "Café Tacvba")
        let tExact = try await trackRepo.insert(self.makeTrack(url: "file:///music/My%20Song.flac", title: "My Song", artistID: beatles.id))
        let tDis = try await trackRepo.insert(self.makeTrack(
            url: "file:///music/gone.flac",
            title: "Gone",
            artistID: beatles.id,
            duration: 150,
            disabled: true
        ))
        let tMoved = try await trackRepo.insert(self.makeTrack(
            url: "file:///music/sub/unique_name.flac",
            title: "Unique",
            artistID: beatles.id,
            duration: 180
        ))
        let tDur1 = try await trackRepo.insert(self.makeTrack(
            url: "file:///music/d1.flac",
            title: "Dup Title",
            artistID: beatles.id,
            duration: 100.0
        ))
        let tDur2 = try await trackRepo.insert(self.makeTrack(
            url: "file:///music/d2.flac",
            title: "Dup Title",
            artistID: beatles.id,
            duration: 101.2
        ))
        let tUni = try await trackRepo.insert(self.makeTrack(
            url: "file:///music/cafe.flac",
            title: "Ingrata",
            artistID: cafe.id,
            duration: 210.0
        ))
        let tWild = try await trackRepo.insert(self.makeTrack(
            url: "file:///music/100%_test.flac",
            title: "Wild",
            artistID: beatles.id,
            duration: 120.0
        ))
        return [tExact, tDis, tMoved, tDur1, tDur2, tUni, tWild]
    }

    @Test("TrackResolver batch resolve matches single-entry resolveEntry on all steps and edge cases")
    func trackResolverDifferential() async throws {
        let db = try await makeDB()
        let trackRepo = TrackRepository(database: db)
        let ids = try await self.trackResolverSeedTracks(trackRepo: trackRepo, artistRepo: ArtistRepository(database: db))
        let entries = Self.resolverEntries()
        let resolver = TrackResolver(trackRepo: trackRepo)
        let batch = await resolver.resolve(PlaylistPayload(name: "Diff", entries: entries), tolerance: 2.0)

        var batchByIdx: [Int: Int64] = [:]
        for match in batch.matches {
            batchByIdx[match.entryIndex] = match.trackID
        }
        for (idx, entry) in entries.enumerated() {
            let expected = await resolver.resolveEntry(entry, tolerance: 2.0)
            #expect(batchByIdx[idx] == expected, "Differential mismatch at entry \(idx)")
        }

        let expectedIDs: [Int64?] = [ids[0], ids[1], ids[2], nil, ids[6], ids[4], nil, ids[3], ids[5], nil]
        for (idx, expected) in expectedIDs.enumerated() {
            #expect(batchByIdx[idx] == expected)
        }
    }

    @Test("Batch resolver applies the same NFC rule as single-entry lookup for stored metadata")
    func resolverNFDConsistency() async throws {
        let db = try await makeDB()
        let artistRepo = ArtistRepository(database: db)
        let trackRepo = TrackRepository(database: db)
        let nfdArtist = try await artistRepo.findOrCreate(name: "Cafe\u{0301} Tacvba")
        let nfdID = try await trackRepo.insert(self.makeTrack(
            url: "file:///music/nfd.flac",
            title: "Cafe\u{0301}",
            artistID: nfdArtist.id
        ))
        let nfcArtist = try await artistRepo.findOrCreate(name: "Caf\u{00E9} Tacvba")
        let nfcID = try await trackRepo.insert(self.makeTrack(
            url: "file:///music/nfc.flac",
            title: "Caf\u{00E9}",
            artistID: nfcArtist.id
        ))
        let nfdEntry = PlaylistPayload.Entry(
            path: "",
            absoluteURL: nil,
            durationHint: 200,
            titleHint: "Caf\u{00E9}",
            artistHint: "Caf\u{00E9} Tacvba"
        )
        let otherEntry = PlaylistPayload.Entry(path: "/missing.flac", absoluteURL: URL(fileURLWithPath: "/missing.flac"))
        let resolver = TrackResolver(trackRepo: trackRepo)
        #expect(await resolver.resolveEntry(nfdEntry, tolerance: 2.0) == nfcID)
        let batch = await resolver.resolve(
            PlaylistPayload(name: "NFD consistency", entries: [nfdEntry, otherEntry]),
            tolerance: 2.0
        )
        #expect(batch.matches.first { $0.entryIndex == 0 }?.trackID == nfcID)
        #expect(batch.matches.first { $0.entryIndex == 0 }?.trackID != nfdID)
    }

    private static func resolverEntries() -> [PlaylistPayload.Entry] {
        [
            .init(path: "/music/My Song.flac", absoluteURL: URL(string: "file:///music/My%20Song.flac")),
            .init(path: "/music/gone.flac", absoluteURL: URL(string: "file:///music/gone.flac")),
            .init(path: "/elsewhere/UNIQUE_NAME.FLAC", absoluteURL: URL(fileURLWithPath: "/elsewhere/UNIQUE_NAME.FLAC")),
            .init(path: "/elsewhere/gone.flac", absoluteURL: URL(fileURLWithPath: "/elsewhere/gone.flac")),
            .init(path: "/elsewhere/100%_test.flac", absoluteURL: URL(fileURLWithPath: "/elsewhere/100%_test.flac")),
            .init(path: "", absoluteURL: nil, durationHint: 101.0, titleHint: "dup title", artistHint: "the beatles"),
            .init(path: "", absoluteURL: nil, durationHint: 110.0, titleHint: "dup title", artistHint: "the beatles"),
            .init(path: "", absoluteURL: nil, durationHint: 100.1, titleHint: "dup title", artistHint: nil),
            .init(path: "", absoluteURL: nil, durationHint: 210.0, titleHint: "ingrata", artistHint: "cafe\u{0301} tacvba"),
            .init(path: "/nope/nothing.flac", absoluteURL: URL(fileURLWithPath: "/nope/nothing.flac"), titleHint: "No Such Song"),
        ]
    }

    @Test("LastFMExportParser UTF-8 scanner matches edge cases (CRLF, escaped quotes, blanks, unicode, overflow)")
    func lastFMScannerEdgeCases() throws {
        let csv = "\r\n\n" +
            "uts,utc_time,artist,album,track,track_mbid\r\n" +
            "\r\n" +
            "\"1000\",\"01 Jan 2024, 12:00\",\"A, \"\"B\"\" & C\",\"Alb\u{00E9}\",\"Track 1\",\"mb-1\"\r" +
            "2000,plain,\"  Trimmed  \",,  Unquoted Track  ,\n" +
            "9999999999999999999999999,x,Overflow,A,T,\n" +
            "0,x,Zero,A,T,\n" +
            "-5,x,Neg,A,T,\n" +
            "3000,x,Last,Alb,Title"

        let result = try LastFMExportParser.parse(csv)
        #expect(result.malformedRows == 3)
        #expect(result.listens.count == 3)
        #expect(result.listens[0] == ImportedListen(
            playedAt: 1000,
            artist: "A, \"B\" & C",
            title: "Track 1",
            album: "Alb\u{00E9}",
            trackMbid: "mb-1"
        ))
        #expect(result.listens[1] == ImportedListen(playedAt: 2000, artist: "Trimmed", title: "Unquoted Track", album: nil, trackMbid: nil))
        #expect(result.listens[2] == ImportedListen(playedAt: 3000, artist: "Last", title: "Title", album: "Alb", trackMbid: nil))

        let rows = LastFMExportParser.csvRows(csv)
        #expect(rows.count == 7)
        #expect(rows[1][2] == "A, \"B\" & C")

        let blankQuoted = "uts,utc_time,artist,album,track,track_mbid\r\n\"\"\r\n1000,x,A,,T,\r\n"
        let blankResult = try LastFMExportParser.parse(blankQuoted)
        #expect(blankResult.listens.count == 1)
        #expect(blankResult.malformedRows == 0)
        #expect(LastFMExportParser.csvRows(blankQuoted).count == 2)
    }

    @Test("LRC timestamp detection matches LRCParser for non-ASCII digits")
    func lrcTimestampUsesParserForNonASCII() {
        let text = "[٠٠:٠١.٠٠]Line"
        let parsed = if case .synced = LRCParser.parseDocument(text) { true } else { false }
        #expect(TrackImporter.hasLRCTimestamp(text) == parsed)
        #expect(TrackImporter.hasLRCTimestamp("[00:01.00]Line"))
    }

    @Test("ExtendedTagsJSON matches JSONEncoder sortedKeys output byte-for-byte")
    func extendedTagsJSONParity() throws {
        let maps: [[String: [String]]] = [
            [:],
            ["Z": ["z"], "A": ["a", "b"]],
            ["COMMENT": ["quote \"here\", slash \\, path /a/b, nl\n, tab\t, ctrl\u{0007}, utf8 café 日本語"]],
            ["ARTIST": ["a/b"]],
        ]
        let ref = JSONEncoder()
        ref.outputFormatting = [.sortedKeys]
        for map in maps {
            let expected = try #require(try String(data: ref.encode(map), encoding: .utf8))
            let actual = try ExtendedTagsJSON.encode(map)
            #expect(actual == expected)
        }
    }

    @Test("CoverArtCache stores working-file dimensions when the row is rebuilt")
    func coverArtExistingDownsampledDimensions() async throws {
        let db = try await makeDB()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cover-art-dimensions-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil,
            width: 4100,
            height: 100,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 4100, height: 100))
        let image = try #require(ctx.makeImage())
        let data = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        let art = ExtractedCoverArt(data: data as Data, mimeType: "image/png", pictureType: 3)

        let cache = CoverArtCache(cacheRoot: root, repo: CoverArtRepository(database: db))
        let first = try #require(try await cache.persist([art], source: "embedded"))
        #expect(FileManager.default.fileExists(atPath: first.path))

        try await db.write { conn in
            try conn.execute(sql: "DELETE FROM cover_art WHERE hash = ?", arguments: [art.sha256])
        }

        let freshCache = CoverArtCache(cacheRoot: root, repo: CoverArtRepository(database: db))
        let prepared = try #require(try await freshCache.prepare([art], source: "embedded"))
        let record = try #require(prepared.pending.first?.record)
        #expect(record.width == 4096)
        #expect(record.width != 4100)
    }

    @Test("CoverArtCache rebuilds file when deleted externally after caching")
    func coverArtRebuildsIfDeleted() async throws {
        let db = try await makeDB()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cover-art-rebuild-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil,
            width: 16,
            height: 16,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let img = try #require(ctx.makeImage())
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, img, nil)
        #expect(CGImageDestinationFinalize(dest))
        let art = try #require(CoverArtExtractor.extract(from: [RawCoverArt(data: data as Data, mimeType: "image/png", pictureType: 3)])
            .first)

        let cache = CoverArtCache(cacheRoot: root, repo: CoverArtRepository(database: db))
        let first = try #require(try await cache.persist([art], source: "embedded"))
        #expect(FileManager.default.fileExists(atPath: first.path))

        try FileManager.default.removeItem(atPath: first.path)
        #expect(!FileManager.default.fileExists(atPath: first.path))

        let second = try #require(try await cache.persist([art], source: "embedded"))
        #expect(second.path == first.path)
        #expect(FileManager.default.fileExists(atPath: second.path))
    }

    private static func makeBatchTags(title: String, trackNumber: Int, lyrics: String, duration: Double) -> TrackTags {
        var tags = TrackTags(
            title: title,
            artist: "Art",
            album: "Alb",
            year: 2020,
            trackNumber: trackNumber,
            trackTotal: 2,
            discNumber: 1,
            discTotal: 1,
            lyrics: lyrics,
            musicbrainzReleaseID: "rel-1",
            musicbrainzReleaseGroupID: "rg-1",
            duration: duration
        )
        tags.extendedTags = ["ARTIST": ["Art"]]
        return tags
    }

    @Test("TrackImporter.importBatch matches importTrack semantics for shared album, lyrics, and rollups")
    func importBatchEquivalence() async throws {
        let db = try await makeDB()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("batch-import-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let cache = CoverArtCache(cacheRoot: root, repo: CoverArtRepository(database: db))
        let importer = TrackImporter(
            artistRepo: ArtistRepository(database: db),
            albumRepo: AlbumRepository(database: db),
            trackRepo: TrackRepository(database: db),
            lyricsRepo: LyricsRepository(database: db),
            coverArtCache: cache
        )
        let t1 = Self.makeBatchTags(title: "T1", trackNumber: 1, lyrics: "[00:01.00]Hello", duration: 100)
        let t2 = Self.makeBatchTags(title: "T2", trackNumber: 2, lyrics: "Plain lyrics", duration: 120)

        let ids = try await importer.importBatch([
            .init(url: URL(fileURLWithPath: "/m/1.flac"), bookmark: nil, tags: t1, fileMtime: 10, fileSize: 1000, existing: .known(nil)),
            .init(url: URL(fileURLWithPath: "/m/2.flac"), bookmark: nil, tags: t2, fileMtime: 20, fileSize: 2000, existing: .known(nil)),
        ])
        #expect(ids.count == 2)
        let albums = try await AlbumRepository(database: db).fetchAll()
        #expect(albums.count == 1)
        #expect(albums[0].totalTracks == 2)
        #expect(albums[0].musicbrainzReleaseID == "rel-1")
        #expect(albums[0].musicbrainzReleaseGroupID == "rg-1")
        let l1 = try await LyricsRepository(database: db).fetch(trackID: ids[0])
        let l2 = try await LyricsRepository(database: db).fetch(trackID: ids[1])
        #expect(l1?.isSynced == true)
        #expect(l2?.isSynced == false)
    }
}
