import Foundation
import GRDB
import Testing
@testable import Persistence

@Suite("Memory Footprint & Layout Verification")
struct MemoryFootprintTests {
    private static func makeFullTrack(
        artHash: String,
        artistID: Int64? = nil,
        albumID: Int64? = nil
    ) -> Track {
        var track = Track(
            fileURL: "file:///music/test.flac",
            fileBookmark: Data(repeating: 0xAB, count: 1024),
            fileSize: 42_000_000,
            fileMtime: 1_700_000_000,
            fileFormat: "flac",
            duration: 245.5,
            sampleRate: 96000,
            bitDepth: 24,
            bitrate: 2800,
            channelCount: 2,
            isLossless: true,
            title: "Compact Test",
            artistID: artistID,
            albumArtistID: artistID,
            albumID: albumID,
            trackNumber: 3,
            trackTotal: 12,
            discNumber: 1,
            discTotal: 2,
            year: 1997,
            yearText: "1997-06-16",
            genre: "Alternative",
            composer: "Radiohead",
            bpm: 120.5,
            key: "Am",
            isrc: "GBAYE9701377",
            playCount: 15,
            skipCount: 2,
            lastPlayedAt: 1_700_000_200,
            rating: 100,
            loved: true,
            excludedFromShuffle: true,
            playDurationTotal: 3600.0,
            skipAfterSeconds: 42.0,
            filePathDisplay: "/music/test.flac",
            contentHash: String(repeating: "f", count: 64),
            disabled: false,
            userEdited: true,
            needsConflictReview: false,
            albumTrackSortKey: "01.0003",
            coverArtHash: artHash,
            extendedTags: String(repeating: "x", count: 1024),
            addedAt: 1_700_000_000,
            updatedAt: 1_700_000_000
        )
        Self.populateExternalIDsAndAnalysis(&track)
        return track
    }

    private static func populateExternalIDsAndAnalysis(_ track: inout Track) {
        track.musicbrainzTrackID = "mb-track"
        track.musicbrainzRecordingID = "mb-rec"
        track.acoustidFingerprint = String(repeating: "A", count: 2048)
        track.acoustidID = "aid-1"
        track.musicbrainzArtistID = "mb-art"
        track.musicbrainzAlbumArtistID = "mb-aa"
        track.musicbrainzReleaseID = "mb-rel"
        track.musicbrainzReleaseGroupID = "mb-rg"
        track.replaygainTrackGain = -6.5
        track.replaygainTrackPeak = 0.98
        track.replaygainAlbumGain = -6.1
        track.replaygainAlbumPeak = 0.99
        track.provenanceSuspected = false
        track.provenanceConfidence = 0.12
        track.provenanceShelfHz = 20000
        track.provenanceAnalysedAt = 1_700_000_100
    }

    @Test("Track inline stride is tightly packed <= 200 bytes (down from ~768 bytes)")
    func trackStructStride() {
        let size = MemoryLayout<Track>.size
        let stride = MemoryLayout<Track>.stride
        let align = MemoryLayout<Track>.alignment
        #expect(stride <= 200, "Track stride \(stride) B (size=\(size), align=\(align)) regressed above 200 B")
    }

    @Test("Track cold storage is reused when uniquely owned and copied when shared")
    func coldStorageCopyOnWrite() throws {
        var track = Track(
            fileURL: "file:///music/cow.flac",
            yearText: "1997",
            addedAt: 1,
            updatedAt: 1
        )
        let originalIdentity = try ObjectIdentifier(#require(track.coldStorage))
        track.composer = "Radiohead"
        #expect(try ObjectIdentifier(#require(track.coldStorage)) == originalIdentity)

        var copy = track
        copy.yearText = "1998"
        #expect(track.yearText == "1997")
        #expect(copy.yearText == "1998")
        #expect(track.coldStorage !== copy.coldStorage)
        #expect(try ObjectIdentifier(#require(track.coldStorage)) == originalIdentity)
    }

    @Test("Track clamps out-of-range integer fields and treats sentinel values as nil")
    func scalarBoundsContract() {
        var track = Track(fileURL: "file:///music/bounds.flac", addedAt: 1, updatedAt: 1)
        track.playCount = Int.max
        #expect(track.playCount == Int(Int32.max))
        track.year = Int(Int32.max) + 1
        #expect(track.year == Int(Int32.max))
        track.year = Int(Int32.min)
        #expect(track.year == nil)
        track.sampleRate = Int(Int32.min)
        #expect(track.sampleRate == nil)
        track.id = Int64.min
        #expect(track.id == nil)
        track.lastPlayedAt = Int64.min
        #expect(track.lastPlayedAt == nil)
    }

    @Test("Track equality with NaN does not depend on shared cold storage")
    func trackNaNAffectsEquality() {
        var track = Track(fileURL: "file:///music/nan.flac", addedAt: 1, updatedAt: 1)
        track.bpm = .nan
        let copy = track
        #expect(track != copy)
    }

    @Test("Track ColdStorage round-trips every field through Equatable, Codable, and SQLite")
    func trackCompactRoundTrip() async throws {
        let db = try await Database(location: .inMemory)
        let repo = TrackRepository(database: db)
        let artist = try await ArtistRepository(database: db).findOrCreate(name: "Radiohead")
        let artistID = try #require(artist.id)
        let album = try await AlbumRepository(database: db).findOrCreate(
            title: "OK Computer",
            albumArtistID: artistID
        )
        let albumID = try #require(album.id)
        let artHash = String(repeating: "e", count: 64)
        try await CoverArtRepository(database: db).save(
            CoverArt(hash: artHash, path: "/tmp/e.jpg", width: 500, height: 500, format: "jpeg", byteSize: 1024, source: "embedded")
        )

        var full = Self.makeFullTrack(artHash: artHash, artistID: artistID, albumID: albumID)
        let id = try await repo.insert(full)
        full.id = id
        let fetched = try await repo.fetch(id: id)
        #expect(fetched == full)

        // CoW mutation isolation check
        var mutated = fetched
        mutated.composer = "Modified Composer"
        mutated.loved = false
        #expect(fetched.composer == "Radiohead")
        #expect(fetched.loved == true)
        #expect(mutated.composer == "Modified Composer")
        #expect(mutated.loved == false)

        // Codable JSON round-trip check
        let encoded = try JSONEncoder().encode(fetched)
        let decoded = try JSONDecoder().decode(Track.self, from: encoded)
        #expect(decoded == fetched)

        // Custom file format fallback check
        var customFmt = Track(fileURL: "file:///music/x.tak", fileFormat: "tak", addedAt: 1, updatedAt: 1)
        #expect(customFmt.fileFormat == "tak")
        customFmt.fileFormat = "flac"
        #expect(customFmt.fileFormat == "flac")

        var customStored = Track(fileURL: "file:///music/y.tak", fileFormat: "tak", addedAt: 1, updatedAt: 1)
        let customID = try await repo.insert(customStored)
        customStored.id = customID
        let fetchedCustom = try await repo.fetch(id: customID)
        #expect(fetchedCustom.fileFormat == "tak")
        let customJSON = try JSONEncoder().encode(fetchedCustom)
        let decodedCustom = try JSONDecoder().decode(Track.self, from: customJSON)
        #expect(decodedCustom.fileFormat == "tak")
    }

    @Test("Track tri-state fields round-trip nil, false, and true")
    func trackTriStateRoundTrip() async throws {
        let db = try await Database(location: .inMemory)
        let repo = TrackRepository(database: db)
        let values: [Bool?] = [nil, false, true]

        for (index, value) in values.enumerated() {
            var track = Track(
                fileURL: "file:///music/tri-state-\(index).flac",
                fileFormat: "flac",
                isLossless: value,
                provenanceSuspected: value,
                addedAt: 1,
                updatedAt: 1
            )
            let id = try await repo.insert(track)
            track.id = id
            let fetched = try await repo.fetch(id: id)
            #expect(fetched.isLossless == value)
            #expect(fetched.provenanceSuspected == value)
            let json = try JSONEncoder().encode(fetched)
            let decoded = try JSONDecoder().decode(Track.self, from: json)
            #expect(decoded.isLossless == value)
            #expect(decoded.provenanceSuspected == value)
        }
    }

    @Test("Track JSON omits nil optional keys")
    func jsonOmitsNilOptionalKeys() throws {
        let track = Track(fileURL: "file:///music/plain.flac", addedAt: 10, updatedAt: 10)
        let data = try JSONEncoder().encode(track)
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(!json.contains("\"file_bookmark\""))
        #expect(!json.contains("\"year_text\""))
        #expect(!json.contains("\"provenance_suspected\""))
        #expect(json.contains("\"file_url\""))
    }

    @Test("Updating a Track clears optional columns set to nil")
    func updateClearsOptionalColumns() async throws {
        let db = try await Database(location: .inMemory)
        let repo = TrackRepository(database: db)
        var track = Track(
            fileURL: "file:///music/clear.flac",
            yearText: "1997",
            composer: "Radiohead",
            contentHash: "abc123",
            addedAt: 1,
            updatedAt: 1
        )
        let id = try await repo.insert(track)
        track.id = id
        track.yearText = nil
        track.composer = nil
        track.contentHash = nil
        try await repo.update(track)
        let fetched = try await repo.fetch(id: id)
        #expect(fetched.yearText == nil)
        #expect(fetched.composer == nil)
        #expect(fetched.contentHash == nil)
    }

    @Test("SQLite cache_size is bounded on on-disk writer and reader connections")
    func sqliteCacheSizeBounded() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cache-size-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try await Database(location: .custom(dir.appendingPathComponent("library.sqlite")))
        let writerCache: Int = try await db.write { conn in
            try Int.fetchOne(conn, sql: "PRAGMA cache_size") ?? 0
        }
        let readerCache: Int = try await db.read { conn in
            try Int.fetchOne(conn, sql: "PRAGMA cache_size") ?? 0
        }
        #expect(writerCache == -2048)
        #expect(readerCache == -1024)

        await db.releaseMemory()
        let reopenedReaderCache: Int = try await db.read { conn in
            try Int.fetchOne(conn, sql: "PRAGMA cache_size") ?? 0
        }
        #expect(reopenedReaderCache == -1024)
    }

    private static func seedBlobTracks(in db: Persistence.Database, count: Int) async throws {
        let artist = try await ArtistRepository(database: db).findOrCreate(name: "Benchmark Artist")
        let album = try await AlbumRepository(database: db).findOrCreate(title: "Benchmark Album", albumArtistID: artist.id)
        let bookmark = Data(repeating: 0x5A, count: 1536)
        let extTags = "{\"ALBUM\":[\"Benchmark Album\"],\"COMMENT\":[\"" + String(repeating: "c", count: 1024) + "\"]}"
        let fingerprint = String(repeating: "F", count: 2048)
        let contentHash = String(repeating: "a", count: 64)
        let artHash = String(repeating: "b", count: 64)
        try await CoverArtRepository(database: db).save(
            CoverArt(hash: artHash, path: "/tmp/b.jpg", width: 500, height: 500, format: "jpeg", byteSize: 1024, source: "embedded")
        )

        try await db.write { conn in
            for idx in 0 ..< count {
                var track = Track(
                    fileURL: "file:///Volumes/Music/Artist/Album/Track_\(idx).flac",
                    fileBookmark: bookmark,
                    fileSize: 30_000_000,
                    fileMtime: 1_700_000_000,
                    fileFormat: "flac",
                    duration: 210.0,
                    sampleRate: 44100,
                    bitDepth: 16,
                    bitrate: 900,
                    channelCount: 2,
                    isLossless: true,
                    title: "Track Number \(idx)",
                    artistID: artist.id,
                    albumID: album.id,
                    trackNumber: (idx % 12) + 1,
                    year: 2020,
                    genre: "Electronic",
                    acoustidFingerprint: fingerprint,
                    playCount: idx % 20,
                    rating: 80,
                    filePathDisplay: "/Volumes/Music/Artist/Album/Track_\(idx).flac",
                    contentHash: contentHash,
                    albumTrackSortKey: String(format: "01.%04d", (idx % 12) + 1),
                    coverArtHash: artHash,
                    extendedTags: extTags,
                    addedAt: 1_700_000_000 + Int64(idx),
                    updatedAt: 1_700_000_000 + Int64(idx)
                )
                try track.insert(conn)
            }
        }
    }

    @Test("fetchAllForList omits blobs and unused cold fields while preserving displayed values")
    func fetchAllForListOmitsUnusedFields() async throws {
        let db = try await Database(location: .inMemory)
        let trackRepo = TrackRepository(database: db)
        let count = 100
        try await Self.seedBlobTracks(in: db, count: count)

        let fullRows = try await trackRepo.fetchAll()
        let slimRows = try await trackRepo.fetchAllForList()
        #expect(fullRows.count == count)
        #expect(slimRows.count == count)

        for (slim, full) in zip(slimRows, fullRows) {
            #expect(slim.id == full.id)
            #expect(slim.title == full.title)
            #expect(slim.fileURL == full.fileURL)
            #expect(slim.genre == full.genre)
            #expect(slim.rating == full.rating)
            #expect(slim.playCount == full.playCount)
            #expect(slim.fileBookmark == nil)
            #expect(slim.extendedTags == nil)
            #expect(slim.acoustidFingerprint == nil)
            #expect(slim.contentHash == nil)
            #expect(slim.filePathDisplay == nil)
            #expect(slim.coverArtHash == nil)
            #expect(slim.albumTrackSortKey == nil)
        }
    }
}
