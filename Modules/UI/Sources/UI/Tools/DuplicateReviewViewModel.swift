import Foundation
import Observability
import Persistence

// MARK: - DuplicateGroup

/// A set of tracks that appear to be duplicates of each other.
///
/// Tracks are grouped by normalized title, artist name, and duration bucket.
public struct DuplicateGroup: Identifiable, Sendable {
    /// Stable identity for use in SwiftUI lists.
    public let id = UUID()

    /// The tracks in this group (always ≥ 2).
    public let tracks: [Track]

    /// Display title for the group header.
    public let representativeTitle: String

    /// Display artist name for the group header.
    public let representativeArtist: String

    /// Creates a group from the given tracks and display strings.
    public init(tracks: [Track], representativeTitle: String, representativeArtist: String) {
        self.tracks = tracks
        self.representativeTitle = representativeTitle
        self.representativeArtist = representativeArtist
    }
}

// MARK: - DuplicateReviewViewModel

/// Loads all library tracks and groups them into ``DuplicateGroup`` values.
///
/// Two tracks are considered duplicates when they share the same:
/// - Normalized title (lowercased, whitespace-trimmed)
/// - Artist name (resolved via `ArtistRepository`)
/// - Duration bucket (`Int(duration)` — second-level granularity)
@MainActor
public final class DuplicateReviewViewModel: ObservableObject, Identifiable {
    // MARK: - Published state

    /// Duplicate groups found in the library, ordered by title.
    @Published public private(set) var groups: [DuplicateGroup] = []

    /// `true` while the initial load is running.
    @Published public private(set) var isLoading = false

    /// Human-readable description of any load error, or `nil`.
    @Published public var loadError: String?

    // MARK: - Identifiable

    /// Stable identity for use as a sheet item.
    public let id = UUID()

    // MARK: - Dependencies

    private let database: Database
    private let library: LibraryViewModel
    private let log = AppLogger.make(.ui)

    // MARK: - Init

    /// Creates a view-model that uses the provided database and library.
    public init(database: Database, library: LibraryViewModel) {
        self.database = database
        self.library = library
    }

    // MARK: - Public API

    /// Loads all tracks and computes duplicate groups.
    public func load() async {
        let start = Date()
        self.log.debug("duplicate_review.load.start")
        self.isLoading = true
        self.loadError = nil
        do {
            let trackRepo = TrackRepository(database: self.database)
            let albumRepo = AlbumRepository(database: self.database)
            async let tracksTask = trackRepo.fetchAll()
            async let artistMapTask = albumRepo.fetchArtistNameMap()
            let (allTracks, artistMap) = try await (tracksTask, artistMapTask)
            self.groups = Self.findDuplicates(tracks: allTracks, artistNames: artistMap)
        } catch {
            self.loadError = error.localizedDescription
            self.log.error("duplicate_review.load.failed", ["error": String(reflecting: error)])
        }
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        self.log.debug("duplicate_review.load.end", ["groups": self.groups.count, "ms": ms])
        self.isLoading = false
    }

    /// Soft-deletes (disables) the track with the given ID and reloads.
    public func removeTrack(id: Int64) async {
        await self.library.removeTrack(id: id)
        await self.load()
    }

    // MARK: - Duplicate detection

    private struct ArenaEntry {
        let hash: UInt64
        let titleOffset: UInt32
        let titleLength: UInt32
        let artistKeyID: UInt32
        let duration: Int
        let firstTrackIndex: Int32
        var lastTrackIndex: Int32
        var count: Int32
    }

    @inline(__always)
    private static func mixHash(
        titlePtr: UnsafePointer<UInt8>?,
        titleLen: Int,
        artistKeyID: UInt32,
        duration: Int
    ) -> UInt64 {
        // Fast FNV-1a-style 64-bit hash over normalized UTF-8 bytes + artistKeyID + duration.
        var h: UInt64 = 14_695_981_039_346_656_037
        if let ptr = titlePtr {
            for i in 0..<titleLen {
                h ^= UInt64(ptr[i])
                h = h &* 1_099_511_628_211
            }
        }
        h ^= UInt64(artistKeyID) &* 0x9E37_79B9_7F4A_7C15
        h = h &* 1_099_511_628_211
        h ^= UInt64(bitPattern: Int64(duration)) &* 0xBF58_476D_1CE4_E5B9
        h ^= h >> 30
        h = h &* 0xBF58_476D_1CE4_E5B9
        h ^= h >> 27
        return h
    }

    @inline(__always)
    private static func normalizeArtist(_ raw: String) -> String {
        let fast: String?? = raw.utf8.withContiguousStorageIfAvailable { (buf) -> String? in
            let n = buf.count
            guard n > 0 else { return "" }
            let p = buf.baseAddress!
            var hasUpper = false
            for idx in 0..<n {
                let b = p[idx]
                if b >= 0x80 { return nil }
                if b >= 0x41 && b <= 0x5A { hasUpper = true }
            }
            guard hasUpper else { return raw }
            let bytes = [UInt8](unsafeUninitializedCapacity: n) { out, count in
                let dst = out.baseAddress!
                for i in 0..<n {
                    let b = p[i]
                    dst[i] = (b >= 0x41 && b <= 0x5A) ? (b | 0x20) : b
                }
                count = n
            }
            return String(decoding: bytes, as: UTF8.self)
        }
        return (fast ?? nil) ?? raw.lowercased()
    }

    /// Writes trimmed, lowercased UTF-8 bytes of `raw` into `arena`, returning
    /// `(offset, length)`. Pure-ASCII inputs incur zero heap allocations.
    @inline(__always)
    private static func appendNormalizedTitle(
        _ raw: String,
        into arena: inout [UInt8]
    ) -> (offset: UInt32, length: UInt32) {
        let startOffset = arena.count
        let handled: UInt32? = raw.utf8.withContiguousStorageIfAvailable { (buf) -> UInt32? in
            let n = buf.count
            guard n > 0 else { return 0 }
            let p = buf.baseAddress!
            var start = 0
            while start < n {
                let b = p[start]
                if b == 0x20 || b == 0x09 {
                    start += 1
                } else {
                    break
                }
            }
            var end = n
            while end > start {
                let b = p[end - 1]
                if b == 0x20 || b == 0x09 {
                    end -= 1
                } else {
                    break
                }
            }
            guard start < end else { return 0 }
            let len = end - start
            for idx in start..<end where p[idx] >= 0x80 {
                return nil
            }
            arena.reserveCapacity(startOffset + len)
            for idx in start..<end {
                let b = p[idx]
                arena.append((b >= 0x41 && b <= 0x5A) ? (b | 0x20) : b)
            }
            return UInt32(len)
        } ?? nil

        if let len = handled {
            return (UInt32(startOffset), len)
        }
        let normalized = raw.trimmingCharacters(in: .whitespaces).lowercased()
        let utf8 = normalized.utf8
        arena.append(contentsOf: utf8)
        return (UInt32(startOffset), UInt32(arena.count - startOffset))
    }

    static func findDuplicates(
        tracks: [Track],
        artistNames: [Int64: String]
    ) -> [DuplicateGroup] {
        guard tracks.count >= 2 else { return [] }

        // Deduplicate normalized artist names into compact integer IDs (0 = no artist).
        var artistNameToKeyID: [String: UInt32] = ["": 0]
        artistNameToKeyID.reserveCapacity(artistNames.count + 1)
        var artistIDToKeyID: [Int64: UInt32] = [:]
        artistIDToKeyID.reserveCapacity(artistNames.count)
        var nextArtistKeyID: UInt32 = 1
        for (id, name) in artistNames {
            let norm = Self.normalizeArtist(name)
            if let existing = artistNameToKeyID[norm] {
                artistIDToKeyID[id] = existing
            } else {
                artistNameToKeyID[norm] = nextArtistKeyID
                artistIDToKeyID[id] = nextArtistKeyID
                nextArtistKeyID &+= 1
            }
        }

        // Open-addressing power-of-2 hash table over zero-ARC flat byte arena.
        let n = tracks.count
        var tableSize = 16
        while tableSize < n * 2 {
            tableSize <<= 1
        }
        let mask = tableSize - 1
        var buckets = ContiguousArray<Int32>(repeating: -1, count: tableSize)
        var entries = ContiguousArray<ArenaEntry>()
        entries.reserveCapacity(n)
        var arena: [UInt8] = []
        arena.reserveCapacity(n * 24)

        var nextInGroup = ContiguousArray<Int32>(repeating: -1, count: n)
        var duplicateEntryIndices = ContiguousArray<Int32>()

        tracks.withUnsafeBufferPointer { trackBuf in
            for idx in 0..<n {
                let titleSpan: (offset: UInt32, length: UInt32)
                if let title = trackBuf[idx].title {
                    titleSpan = Self.appendNormalizedTitle(title, into: &arena)
                } else {
                    titleSpan = (UInt32(arena.count), 0)
                }
                let artistKeyID = trackBuf[idx].artistID.flatMap { artistIDToKeyID[$0] } ?? 0
                let duration = Int(trackBuf[idx].duration)
                let tOff = Int(titleSpan.offset)
                let tLen = Int(titleSpan.length)

                var slot = 0
                var hash: UInt64 = 0
                var matchedEntryIdx = -1
                arena.withUnsafeBufferPointer { aBuf in
                    let base = aBuf.baseAddress
                    let tPtr = base.map { $0 + tOff }
                    hash = Self.mixHash(
                        titlePtr: tLen > 0 ? tPtr : nil,
                        titleLen: tLen,
                        artistKeyID: artistKeyID,
                        duration: duration
                    )
                    slot = Int(truncatingIfNeeded: hash) & mask
                    while true {
                        let eIdx = Int(buckets[slot])
                        if eIdx == -1 { break }
                        let e = entries[eIdx]
                        if e.hash == hash
                            && e.artistKeyID == artistKeyID
                            && e.duration == duration
                            && Int(e.titleLength) == tLen
                            && (tLen == 0 || (base != nil && memcmp(base! + Int(e.titleOffset), base! + tOff, tLen) == 0))
                        {
                            matchedEntryIdx = eIdx
                            break
                        }
                        slot = (slot + 1) & mask
                    }
                }

                if matchedEntryIdx >= 0 {
                    // Roll back duplicate title bytes from arena to keep memory tight.
                    if tLen > 0 { arena.removeLast(tLen) }
                    if entries[matchedEntryIdx].count == 1 {
                        duplicateEntryIndices.append(Int32(matchedEntryIdx))
                    }
                    let prevTail = Int(entries[matchedEntryIdx].lastTrackIndex)
                    nextInGroup[prevTail] = Int32(idx)
                    entries[matchedEntryIdx].lastTrackIndex = Int32(idx)
                    entries[matchedEntryIdx].count &+= 1
                } else {
                    buckets[slot] = Int32(entries.count)
                    entries.append(
                        ArenaEntry(
                            hash: hash,
                            titleOffset: titleSpan.offset,
                            titleLength: titleSpan.length,
                            artistKeyID: artistKeyID,
                            duration: duration,
                            firstTrackIndex: Int32(idx),
                            lastTrackIndex: Int32(idx),
                            count: 1
                        )
                    )
                }
            }
        }

        guard !duplicateEntryIndices.isEmpty else { return [] }
        let unknown = L10n.string("Unknown")
        let groupCount = duplicateEntryIndices.count
        var groupTitles: [String] = []
        groupTitles.reserveCapacity(groupCount)
        tracks.withUnsafeBufferPointer { trackBuf in
            for eIdx in duplicateEntryIndices {
                let firstIdx = Int(entries[Int(eIdx)].firstTrackIndex)
                groupTitles.append(trackBuf[firstIdx].title ?? unknown)
            }
        }
        let order = TrackRowFastSort.sortedIndicesLocalized(groupTitles)
        var groups: [DuplicateGroup] = []
        groups.reserveCapacity(groupCount)
        tracks.withUnsafeBufferPointer { trackBuf in
            for gPos in order {
                let entry = entries[Int(duplicateEntryIndices[gPos])]
                var groupTracks: [Track] = []
                groupTracks.reserveCapacity(Int(entry.count))
                var cur = Int(entry.firstTrackIndex)
                while cur != -1 {
                    groupTracks.append(trackBuf[cur])
                    cur = Int(nextInGroup[cur])
                }
                let artist = trackBuf[Int(entry.firstTrackIndex)].artistID.flatMap { artistNames[$0] } ?? ""
                groups.append(
                    DuplicateGroup(
                        tracks: groupTracks,
                        representativeTitle: groupTitles[gPos],
                        representativeArtist: artist
                    )
                )
            }
        }
        return groups
    }
}
