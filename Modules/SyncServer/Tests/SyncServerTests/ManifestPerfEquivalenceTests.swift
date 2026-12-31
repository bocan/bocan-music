import Crypto
import Foundation
import Metadata
import Persistence
import Podcasts
import Testing
@testable import SyncServer

@Suite("ManifestBuilder & Http perf equivalence")
struct ManifestPerfEquivalenceTests {
    // MARK: - Reference helpers

    private static func referenceISO8601(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    private static func referenceSHA256Hex(_ data: Data, byteCount: Int = 32) -> String {
        let digest = SHA256.hash(data: data)
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(byteCount * 2))
    }

    private static func referenceRelPath(for fileURL: String, roots: [LibraryRoot]) -> String? {
        guard let url = URL(string: fileURL) else { return nil }
        let path = url.path
        for root in roots {
            let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
            guard path.hasPrefix(prefix) else { continue }
            let relative = String(path.dropFirst(prefix.count)).precomposedStringWithCanonicalMapping
            if relative.isEmpty || relative.hasPrefix("/") || relative.contains("..") {
                return nil
            }
            return relative
        }
        return nil
    }

    private static func referenceCRC32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0 ..< 8 {
                crc = (crc & 1) != 0 ? (0xEDB8_8320 ^ (crc >> 1)) : (crc >> 1)
            }
        }
        return crc ^ 0xFFFF_FFFF
    }

    // MARK: - ISO-8601

    @Test("iso8601String matches ISO8601DateFormatter across edge dates")
    func iso8601Equivalence() {
        let dates: [Date] = [
            Date(timeIntervalSince1970: 0),
            Date(timeIntervalSince1970: 0.999),
            Date(timeIntervalSince1970: -0.5),
            Date(timeIntervalSince1970: -1),
            Date(timeIntervalSince1970: -1.9),
            Date(timeIntervalSince1970: -86400),
            Date(timeIntervalSince1970: -86401.25),
            Date(timeIntervalSince1970: -1_000_000_000),
            // 1900-02-28T23:59:59Z (1900 is not a leap year)
            Date(timeIntervalSince1970: -2_203_977_601),
            // 1900-03-01T00:00:00Z
            Date(timeIntervalSince1970: -2_203_977_600),
            // 2000-02-29T12:34:56Z (2000 is a leap year)
            Date(timeIntervalSince1970: 951_827_696),
            // 2024-02-29T23:59:59Z (2024 is a leap year)
            Date(timeIntervalSince1970: 1_709_251_199),
            // 2100-03-01T00:00:00Z (2100 is not a leap year)
            Date(timeIntervalSince1970: 4_107_542_400),
            // Year boundary 1999-12-31T23:59:59Z -> 2000-01-01T00:00:00Z
            Date(timeIntervalSince1970: 946_684_799),
            Date(timeIntervalSince1970: 946_684_800),
            // 0001-01-01T00:00:00Z
            Date(timeIntervalSince1970: -62_135_596_800),
            // 9999-12-31T23:59:59Z
            Date(timeIntervalSince1970: 253_402_300_799),
            // Recent timestamps with fractional seconds
            Date(timeIntervalSince1970: 1_735_468_502.75),
            // Finite values beyond the manual formatter's range must not trap.
            Date(timeIntervalSince1970: 1e20),
            Date(timeIntervalSince1970: Double.greatestFiniteMagnitude),
        ]
        for date in dates {
            #expect(ManifestBuilder.iso8601String(date) == Self.referenceISO8601(date), "mismatch for \(date.timeIntervalSince1970)")
        }
    }

    // MARK: - LRC document hashing

    @Test("hashDocument matches SHA-256 of LyricsDocument.toLRC()")
    func hashDocumentEquivalence() {
        let documents: [LyricsDocument] = [
            .unsynced(""),
            .unsynced("Plain line 1\nPlain line 2\nCaf\u{00E9} \u{1F3B5}"),
            .synced(lines: [], offsetMS: 0),
            .synced(lines: [], offsetMS: 150),
            .synced(lines: [], offsetMS: -250),
            .synced(lines: [
                .init(start: 0, text: "Start"),
                .init(start: -5.2, text: "Clamped negative"),
                .init(start: 0.009, text: "Sub-cent"),
                .init(start: 0.29, text: "Float 0.29"),
                .init(start: 59.99, text: "Near minute"),
                .init(start: 59.999, text: "Near minute trunc"),
                .init(start: 6123.45, text: "Over 100 minutes"),
                .init(start: 12.34, text: "Caf\u{00E9} line"),
            ], offsetMS: 0),
            // Unsorted + duplicate timestamps + positive offset
            .synced(lines: [
                .init(start: 20.5, text: "Later"),
                .init(start: 5.0, text: "Earlier A"),
                .init(start: 5.0, text: "Earlier B"),
                .init(start: 10.25, text: "Middle"),
            ], offsetMS: 420),
            // Negative offset including Int.min boundary
            .synced(lines: [.init(start: 1.5, text: "X")], offsetMS: -999),
            .synced(lines: [.init(start: 1.5, text: "X")], offsetMS: Int.min),
        ]

        var scratch: [UInt8] = []
        var lineIndices: [Int] = []
        for doc in documents {
            let actual = ManifestBuilder.hashDocument(doc, scratch: &scratch, lineIndices: &lineIndices)
            let expected = Self.referenceSHA256Hex(Data(doc.toLRC().utf8))
            #expect(actual == expected, "mismatch for \(doc)")
        }
    }

    // MARK: - relPath & swapExtension

    @Test("relPath matches reference URL(string:) + NFC normalization across edge cases")
    func relPathEquivalence() {
        let roots = [
            LibraryRoot(path: "/Music", bookmark: Data([0x01]), addedAt: 0),
            LibraryRoot(path: "/External Drive/FLAC/", bookmark: Data([0x02]), addedAt: 0),
        ]
        let prepared = roots.map(ManifestBuilder.PreparedRoot.init)
        let urls = [
            "file:///Music/Artist/Album/01%20Track.flac",
            "file:///Music/Artist/Album/01_Track.flac",
            "file:///Music/Caf%C3%A9/Song.flac",
            "file:///Music/Cafe\u{0301}/Song.flac", // NFD Unicode
            "file:///Music/Cafe%CC%81/Song.flac", // percent-encoded NFD Unicode
            "file:///Music/",
            "file:///Music//double.flac",
            "file:///Music/../secret.flac",
            "file:///Music/Artist/../secret.flac",
            "file:///Music/Artist/a..b.flac",
            "file:///External%20Drive/FLAC/01%20Space.flac",
            "file:///Music/Song.flac?query=1",
            "file:///Music/Song.flac#frag",
            "file:///Music/Bad%ZZ.flac",
            "file:///Other/track.flac",
            "http://example.com/Music/track.flac",
            "not a url",
        ]

        for url in urls {
            let expected = Self.referenceRelPath(for: url, roots: roots)
            #expect(ManifestBuilder.relPath(for: url, roots: roots) == expected, "roots mismatch for \(url)")
            #expect(ManifestBuilder.relPath(for: url, preparedRoots: prepared) == expected, "prepared mismatch for \(url)")
        }

        // Root "/" edge case
        let slashRoot = [LibraryRoot(path: "/", bookmark: Data([0x01]), addedAt: 0)]
        let slashPrepared = slashRoot.map(ManifestBuilder.PreparedRoot.init)
        for url in ["file:///a/b.flac", "file:///"] {
            let expected = Self.referenceRelPath(for: url, roots: slashRoot)
            #expect(ManifestBuilder.relPath(for: url, roots: slashRoot) == expected)
            #expect(ManifestBuilder.relPath(for: url, preparedRoots: slashPrepared) == expected)
        }
    }

    @Test("swapExtension matches NSString.deletingPathExtension")
    func swapExtensionEquivalence() {
        let cases = [
            "Artist/Song.flac",
            "Artist/01. Song.name.mp3",
            "Artist/noext",
            "Artist/.hidden",
            "Artist/.hidden.flac",
            "Artist/.hidden.",
            "Artist/foo.",
            "Artist/foo..",
            "Artist/a.b.",
            "Artist.dir/noext",
            ".hidden",
            "..",
            "...",
            "a/b/c.opus",
            "plain",
        ]
        for path in cases {
            let expected = (path as NSString).deletingPathExtension + ".opus"
            #expect(ManifestBuilder.swapExtension(path, to: "opus") == expected, "mismatch for \(path)")
        }
    }

    // MARK: - Sidecar & priority resolution

    private static func makeTrack(_ id: Int64) -> ManifestTrack {
        ManifestTrack(
            id: id,
            relPath: "track\(id).flac",
            size: 1,
            sha256: "h\(id)",
            format: "flac",
            durationMs: 1000,
            rating: 0,
            loved: false
        )
    }

    @Test("populateLyricsHashes honors sidecar .lrc and source priority")
    func sidecarAndPriority() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("sync-lrc-eq-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sidecarText = "[00:01.00]From sidecar"
        try sidecarText.write(to: dir.appendingPathComponent("track1.lrc"), atomically: true, encoding: .utf8)
        try "[00:02.00]Upper sidecar".write(to: dir.appendingPathComponent("track2.LRC"), atomically: true, encoding: .utf8)

        let expectedSidecar1 = Self.referenceSHA256Hex(Data(LRCParser.parseDocument(sidecarText).toLRC().utf8))
        let expectedSidecar2 = Self.referenceSHA256Hex(Data(LRCParser.parseDocument("[00:02.00]Upper sidecar").toLRC().utf8))
        let embeddedText = "[00:03.00]Embedded synced"
        let expectedEmbedded = Self.referenceSHA256Hex(Data(LRCParser.parseDocument(embeddedText).toLRC().utf8))
        let userText = "[00:04.00]User wins"
        let expectedUser = Self.referenceSHA256Hex(Data(LRCParser.parseDocument(userText).toLRC().utf8))
        let paths = [
            dir.appendingPathComponent("track1.flac").path,
            dir.appendingPathComponent("track2.flac").path,
            dir.appendingPathComponent("track3.flac").path,
            dir.appendingPathComponent("track1.flac").path, // user override on track1
            dir.appendingPathComponent("track1.flac").path, // empty user override -> nil
        ]
        let preparedRoots = [ManifestBuilder.PreparedRoot(LibraryRoot(path: dir.path, bookmark: Data([0x01]), addedAt: 0))]
        let lyricsMap: [Int64: Lyrics] = [
            1: Lyrics(trackID: 1, lyricsText: embeddedText, isSynced: true, source: "embedded"),
            4: Lyrics(trackID: 4, lyricsText: userText, isSynced: true, source: "user"),
            5: Lyrics(trackID: 5, lyricsText: "", isSynced: false, source: "user"),
        ]

        // preferSynced: sidecar beats embedded synced, user always wins (even empty -> nil).
        var syncedTracks = (1 ... 5).map { Self.makeTrack(Int64($0)) }
        ManifestBuilder.populateLyricsHashes(
            in: &syncedTracks,
            filePaths: paths,
            lyricsByTrackID: lyricsMap,
            priority: .preferSynced,
            preparedRoots: preparedRoots
        )
        #expect(syncedTracks.map(\.lyricsHash) == [expectedSidecar1, expectedSidecar2, nil, expectedUser, nil])

        // preferEmbedded: embedded synced beats sidecar.
        var embeddedTracks = (1 ... 5).map { Self.makeTrack(Int64($0)) }
        ManifestBuilder.populateLyricsHashes(
            in: &embeddedTracks,
            filePaths: paths,
            lyricsByTrackID: lyricsMap,
            priority: .preferEmbedded,
            preparedRoots: preparedRoots
        )
        #expect(embeddedTracks.map(\.lyricsHash) == [expectedEmbedded, expectedSidecar2, nil, expectedUser, nil])
    }

    @Test("manifest sidecar hashing uses paths resolved from percent-encoded track URLs")
    func sidecarThroughTrackResolution() async throws {
        let database = try await Database(location: .inMemory)
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sync-lrc-resolve-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let audioURL = directory.appendingPathComponent("track one.flac")
        let sidecarURL = directory.appendingPathComponent("track one.lrc")
        let sidecarText = "[00:01.00]From resolved sidecar"
        try Data("audio".utf8).write(to: audioURL)
        try sidecarText.write(to: sidecarURL, atomically: true, encoding: .utf8)

        _ = try await LibraryRootRepository(database: database).upsert(LibraryRoot(
            path: directory.path,
            bookmark: Data([0x01]),
            addedAt: 0
        ))
        _ = try await TrackRepository(database: database).insert(Track(
            fileURL: audioURL.absoluteString,
            fileFormat: "flac",
            contentHash: "audio-hash",
            addedAt: 0,
            updatedAt: 0
        ))

        let manifest = try await ManifestBuilder(database: database).build(
            profile: .everything(includePodcasts: false),
            serverId: "srv",
            serverName: "Mac",
            generation: 1,
            generatedAt: Date(timeIntervalSince1970: 0)
        )
        let track = try #require(manifest.tracks.first)
        #expect(track.relPath == "track one.flac")
        #expect(track.lyricsHash == Self.referenceSHA256Hex(Data(LRCParser.parseDocument(sidecarText).toLRC().utf8)))
    }

    @Test("episode file names match DownloadStore for MIME and guid variants")
    func episodeFileNamingEquivalence() {
        let store = DownloadStore(root: URL(fileURLWithPath: "/tmp/sync-episode-names"))
        let mimes: [String?] = [
            nil,
            "",
            "audio/mpeg",
            "AUDIO/MPEG",
            "audio/mpeg; charset=binary",
            " audio/mpeg ; charset=binary",
            "audio/mp3",
            "audio/mp4",
            "audio/x-m4a",
            "audio/aac",
            "audio/ogg",
            "audio/opus",
            "audio/wav",
            "audio/x-wav",
            "audio/flac",
            "application/octet-stream",
        ]
        let guids = ["", "https://example.test/show/12", "caf\u{00E9}-ep-\u{1F3A7}"]
        for guid in guids {
            for mime in mimes {
                let expected = "\(ManifestBuilder.sha256HexPrefix32(guid)).\(ManifestBuilder.audioExtension(forMIME: mime))"
                let actual = store.fileURL(podcastID: 7, guid: guid, mime: mime).lastPathComponent
                #expect(actual == expected, "guid \(guid), mime \(String(describing: mime))")
            }
        }
    }

    // MARK: - ProfileMembership nested folder + bulk map

    @Test("ManifestBuilder resolves nested folders using pre-fetched manual map")
    func profileMembershipBulkMap() async throws {
        let database = try await Database(location: .inMemory)
        let rootRepo = LibraryRootRepository(database: database)
        let playlistRepo = PlaylistRepository(database: database)
        let trackRepo = TrackRepository(database: database)

        _ = try await rootRepo.upsert(LibraryRoot(path: "/Music", bookmark: Data([0x01]), addedAt: 0))
        let t1 = try await trackRepo.insert(Track(fileURL: "file:///Music/1.flac", contentHash: "h1", addedAt: 0, updatedAt: 0))
        let t2 = try await trackRepo.insert(Track(fileURL: "file:///Music/2.flac", contentHash: "h2", addedAt: 0, updatedAt: 0))
        _ = try await trackRepo.insert(Track(fileURL: "file:///Music/3.flac", contentHash: "h3", addedAt: 0, updatedAt: 0))

        let folder = try await playlistRepo.insert(Playlist(name: "Root", sortOrder: 0, createdAt: 0, updatedAt: 0, kind: .folder))
        let sub = try await playlistRepo.insert(Playlist(
            name: "Sub",
            sortOrder: 1,
            createdAt: 0,
            updatedAt: 0,
            parentID: folder,
            kind: .folder
        ))
        let manual = try await playlistRepo.insert(Playlist(
            name: "M",
            sortOrder: 2,
            createdAt: 0,
            updatedAt: 0,
            parentID: sub,
            kind: .manual
        ))
        try await playlistRepo.insertRows(
            [
                PlaylistTrack(playlistID: manual, trackID: t1, position: 0),
                PlaylistTrack(playlistID: manual, trackID: t2, position: 1),
            ],
            in: manual
        )

        let manifest = try await ManifestBuilder(database: database).build(
            profile: .selected(playlistIds: [folder], includePodcasts: false),
            serverId: "srv",
            serverName: "Mac",
            generation: 1,
            generatedAt: Date(timeIntervalSince1970: 0)
        )
        #expect(Set(manifest.tracks.map(\.id)) == Set([t1, t2]))
    }

    // MARK: - Hex & Gzip & HttpRequestParser edge cases

    @Test("sha256HexPrefix32 matches reference prefix")
    func guidHashEquivalence() {
        for guid in ["", "https://example.test/show/12", "caf\u{00E9}-ep-\u{1F3A7}"] {
            let expected = Self.referenceSHA256Hex(Data(guid.utf8), byteCount: 16)
            #expect(ManifestBuilder.sha256HexPrefix32(guid) == expected)
            #expect(FileServing.guidHash(guid) == expected)
        }
    }

    @Test("Gzip handles empty data and zlib CRC-32 matches reference")
    func gzipEdgeCases() throws {
        let empty = Data()
        #expect(Gzip.crc32(empty) == 0)
        let emptyGz = try #require(Gzip.compress(empty))
        #expect(emptyGz.count == 20)
        // Verify with system gzip (compression_decode_buffer returns 0 for empty output).
        let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("empty-\(UUID().uuidString).gz")
        defer { try? FileManager.default.removeItem(at: file) }
        try emptyGz.write(to: file)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        proc.arguments = ["-t", file.path]
        try proc.run()
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0)

        let large = Data((0 ..< 100_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 17) })
        #expect(Gzip.crc32(large) == Self.referenceCRC32(large))
    }

    @Test("HttpRequestParser handles percent-encoded targets, repeated headers, and malformed input")
    func httpParserEdgeCases() throws {
        var parser = HttpRequestParser()
        let raw = "get /v1/track%20info?a=hello%20world&flag&b=1&&empty= HTTP/1.1\r\n"
            + "X-Test: first\r\nx-test: second\r\nX-Note: caf\u{00E9}\r\n\r\n"
        guard case let .request(req, _) = parser.feed(Data(raw.utf8)) else {
            Issue.record("expected parsed request")
            return
        }
        #expect(req.method == "GET")
        #expect(req.path == "/v1/track info")
        #expect(req.query["a"] == "hello world")
        let flag = try #require(req.query["flag"])
        #expect(flag.isEmpty)
        #expect(req.query["b"] == "1")
        let emptyVal = try #require(req.query["empty"])
        #expect(emptyVal.isEmpty)
        #expect(req.header("x-test") == "second")
        #expect(req.header("x-note") == "caf\u{00E9}")

        var badHeader = HttpRequestParser()
        guard case let .failure(resp) = badHeader.feed(Data("GET / HTTP/1.1\r\nNoColon\r\n\r\n".utf8)) else {
            Issue.record("expected 400")
            return
        }
        #expect(resp.status == 400)
    }
}
