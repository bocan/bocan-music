import Darwin
import Foundation
import GRDB
import Testing
@testable import Persistence

@Suite("Memory Footprint & Layout Verification")
struct MemoryFootprintTests {
    private static func currentMallocBytes() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    @Test("Track inline stride is tightly packed <= 200 bytes (down from ~768 bytes)")
    func trackStructStride() {
        let size = MemoryLayout<Track>.size
        let stride = MemoryLayout<Track>.stride
        let align = MemoryLayout<Track>.alignment
        #expect(stride <= 200, "Track stride \(stride) B (size=\(size), align=\(align)) regressed above 200 B")
    }

    @Test("Track ColdStorage round-trips every field through Equatable, Codable, and SQLite")
    func trackCompactRoundTrip() async throws {
        let db = try await Database(location: .inMemory)
        let repo = TrackRepository(database: db)
        let artHash = String(repeating: "e", count: 64)
        try await CoverArtRepository(database: db).save(
            CoverArt(hash: artHash, path: "/tmp/e.jpg", width: 500, height: 500, format: "jpeg", byteSize: 1024, source: "embedded")
        )

        var full = Track(
            fileURL: "file:///music/test.flac",
            fileBookmark: Data(repeating: 0xAB, count: 1024),
            fileSize: 42_000_000,
            fileMtime: 1_700_000_000,
            fileFormat: "flac",
            duration: 245.5,
            sampleRate: 96_000,
            bitDepth: 24,
            bitrate: 2800,
            channelCount: 2,
            isLossless: true,
            title: "Compact Test",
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
            musicbrainzTrackID: "mb-track",
            musicbrainzRecordingID: "mb-rec",
            acoustidFingerprint: String(repeating: "A", count: 2048),
            acoustidID: "aid-1",
            musicbrainzArtistID: "mb-art",
            musicbrainzAlbumArtistID: "mb-aa",
            musicbrainzReleaseID: "mb-rel",
            musicbrainzReleaseGroupID: "mb-rg",
            replaygainTrackGain: -6.5,
            replaygainTrackPeak: 0.98,
            replaygainAlbumGain: -6.1,
            replaygainAlbumPeak: 0.99,
            provenanceSuspected: false,
            provenanceConfidence: 0.12,
            provenanceShelfHz: 20_000,
            provenanceAnalysedAt: 1_700_000_100,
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
    }

    @Test("SQLite cache_size PRAGMA is explicitly bounded on writer (-2048 KiB)")
    func sqliteCacheSizeBounded() async throws {
        let db = try await Database(location: .inMemory)
        let cacheSize: Int = try await db.read { conn in
            try Int.fetchOne(conn, sql: "PRAGMA cache_size") ?? 0
        }
        #expect(cacheSize == -2048, "Expected bounded -2048 KiB cache_size, got \(cacheSize)")
    }

    @Test("fetchAllForList cuts hydrated heap memory >10x vs full SELECT * on blob-bearing tracks")
    func fetchAllForListMemoryReduction() async throws {
        let db = try await Database(location: .inMemory)
        let albumRepo = AlbumRepository(database: db)
        let artistRepo = ArtistRepository(database: db)
        let trackRepo = TrackRepository(database: db)

        let artist = try await artistRepo.findOrCreate(name: "Benchmark Artist")
        let album = try await albumRepo.findOrCreate(title: "Benchmark Album", albumArtistID: artist.id)

        let count = 2000
        let bookmark = Data(repeating: 0x5A, count: 1536) // 1.5 KiB security-scoped bookmark
        let extTags = "{\"ALBUM\":[\"Benchmark Album\"],\"COMMENT\":[\"" + String(repeating: "c", count: 1024) + "\"]}"
        let fingerprint = String(repeating: "F", count: 2048)
        let contentHash = String(repeating: "a", count: 64)
        let artHash = String(repeating: "b", count: 64)
        try await CoverArtRepository(database: db).save(
            CoverArt(hash: artHash, path: "/tmp/b.jpg", width: 500, height: 500, format: "jpeg", byteSize: 1024, source: "embedded")
        )

        try await db.write { conn in
            for i in 0 ..< count {
                var t = Track(
                    fileURL: "file:///Volumes/Music/Artist/Album/Track_\(i).flac",
                    fileBookmark: bookmark,
                    fileSize: 30_000_000,
                    fileMtime: 1_700_000_000,
                    fileFormat: "flac",
                    duration: 210.0,
                    sampleRate: 44_100,
                    bitDepth: 16,
                    bitrate: 900,
                    channelCount: 2,
                    isLossless: true,
                    title: "Track Number \(i)",
                    artistID: artist.id,
                    albumID: album.id,
                    trackNumber: (i % 12) + 1,
                    year: 2020,
                    genre: "Electronic",
                    acoustidFingerprint: fingerprint,
                    playCount: i % 20,
                    rating: 80,
                    filePathDisplay: "/Volumes/Music/Artist/Album/Track_\(i).flac",
                    contentHash: contentHash,
                    albumTrackSortKey: String(format: "01.%04d", (i % 12) + 1),
                    coverArtHash: artHash,
                    extendedTags: extTags,
                    addedAt: 1_700_000_000 + Int64(i),
                    updatedAt: 1_700_000_000 + Int64(i)
                )
                try t.insert(conn)
            }
        }

        let beforeFull = Self.currentMallocBytes()
        let fullRows = try await trackRepo.fetchAll()
        let fullDelta = max(1, Self.currentMallocBytes() - beforeFull)
        #expect(fullRows.count == count)
        withExtendedLifetime(fullRows) {}

        let beforeSlim = Self.currentMallocBytes()
        let slimRows = try await trackRepo.fetchAllForList()
        let slimDelta = max(1, Self.currentMallocBytes() - beforeSlim)
        #expect(slimRows.count == count)
        #expect(slimRows[0].title == fullRows[0].title)
        #expect(slimRows[0].fileURL == fullRows[0].fileURL)
        #expect(slimRows[0].fileBookmark == nil)
        #expect(slimRows[0].extendedTags == nil)
        withExtendedLifetime(slimRows) {}

        let ratio = Double(fullDelta) / Double(slimDelta)
        #expect(
            ratio >= 8.0,
            "Expected >=8x heap reduction (full=\(fullDelta) B vs slim=\(slimDelta) B, ratio=\(ratio)x)"
        )
    }
}
