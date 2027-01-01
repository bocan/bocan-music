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

    private struct ProbeResult {
        let slot: Int
        let hash: UInt64
        let matchedEntry: Int?
    }

    @MainActor
    private struct DuplicateArena {
        let mask: Int
        var buckets: ContiguousArray<Int32>
        var entries: ContiguousArray<ArenaEntry>
        var arena: [UInt8] = []
        var nextInGroup: ContiguousArray<Int32>
        var duplicateEntryIndices = ContiguousArray<Int32>()

        init(trackCount: Int) {
            var tableSize = 16
            while tableSize < trackCount * 2 {
                tableSize <<= 1
            }
            self.mask = tableSize - 1
            self.buckets = ContiguousArray<Int32>(repeating: -1, count: tableSize)
            self.entries = ContiguousArray<ArenaEntry>()
            self.entries.reserveCapacity(trackCount)
            self.arena.reserveCapacity(trackCount * 24)
            self.nextInGroup = ContiguousArray<Int32>(repeating: -1, count: trackCount)
        }

        mutating func insert(track: Track, index idx: Int, artistKeyID: UInt32) {
            let titleSpan: (offset: UInt32, length: UInt32) = if let title = track.title {
                DuplicateReviewViewModel.appendNormalizedTitle(title, into: &self.arena)
            } else {
                (UInt32(self.arena.count), 0)
            }
            let duration = Int(track.duration)
            let tOff = Int(titleSpan.offset)
            let tLen = Int(titleSpan.length)
            let probe = self.probe(tOff: tOff, tLen: tLen, artistKeyID: artistKeyID, duration: duration)
            if let matchedEntryIdx = probe.matchedEntry {
                if tLen > 0 {
                    self.arena.removeLast(tLen)
                }
                if self.entries[matchedEntryIdx].count == 1 {
                    self.duplicateEntryIndices.append(Int32(matchedEntryIdx))
                }
                let prevTail = Int(self.entries[matchedEntryIdx].lastTrackIndex)
                self.nextInGroup[prevTail] = Int32(idx)
                self.entries[matchedEntryIdx].lastTrackIndex = Int32(idx)
                self.entries[matchedEntryIdx].count &+= 1
            } else {
                self.buckets[probe.slot] = Int32(self.entries.count)
                self.entries.append(
                    ArenaEntry(
                        hash: probe.hash,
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

        private func probe(
            tOff: Int,
            tLen: Int,
            artistKeyID: UInt32,
            duration: Int
        ) -> ProbeResult {
            self.arena.withUnsafeBufferPointer { aBuf in
                let base = aBuf.baseAddress
                let tPtr = base.map { $0 + tOff }
                let hash = DuplicateReviewViewModel.mixHash(
                    titlePtr: tLen > 0 ? tPtr : nil,
                    titleLen: tLen,
                    artistKeyID: artistKeyID,
                    duration: duration
                )
                var slot = Int(truncatingIfNeeded: hash) & self.mask
                while true {
                    let eIdx = Int(self.buckets[slot])
                    if eIdx == -1 {
                        return ProbeResult(slot: slot, hash: hash, matchedEntry: nil)
                    }
                    let entry = self.entries[eIdx]
                    if entry.hash == hash,
                       entry.artistKeyID == artistKeyID,
                       entry.duration == duration,
                       Int(entry.titleLength) == tLen,
                       Self.bytesMatch(base: base, offsetA: Int(entry.titleOffset), offsetB: tOff, length: tLen) {
                        return ProbeResult(slot: slot, hash: hash, matchedEntry: eIdx)
                    }
                    slot = (slot + 1) & self.mask
                }
            }
        }

        private static func bytesMatch(
            base: UnsafePointer<UInt8>?,
            offsetA: Int,
            offsetB: Int,
            length: Int
        ) -> Bool {
            if length == 0 {
                return true
            }
            guard let base else { return false }
            return memcmp(base + offsetA, base + offsetB, length) == 0
        }
    }

    @inline(__always)
    private static func mixHash(
        titlePtr: UnsafePointer<UInt8>?,
        titleLen: Int,
        artistKeyID: UInt32,
        duration: Int
    ) -> UInt64 {
        // Fast FNV-1a-style 64-bit hash over normalized UTF-8 bytes + artistKeyID + duration.
        var hash: UInt64 = 14_695_981_039_346_656_037
        if let ptr = titlePtr {
            for idx in 0 ..< titleLen {
                hash ^= UInt64(ptr[idx])
                hash = hash &* 1_099_511_628_211
            }
        }
        hash ^= UInt64(artistKeyID) &* 0x9E37_79B9_7F4A_7C15
        hash = hash &* 1_099_511_628_211
        hash ^= UInt64(bitPattern: Int64(duration)) &* 0xBF58_476D_1CE4_E5B9
        hash ^= hash >> 30
        hash = hash &* 0xBF58_476D_1CE4_E5B9
        hash ^= hash >> 27
        return hash
    }

    @inline(__always)
    private static func normalizeArtist(_ raw: String) -> String {
        let fast: String?? = raw.utf8.withContiguousStorageIfAvailable { buf -> String? in
            let count = buf.count
            guard count > 0 else { return "" }
            guard let ptr = buf.baseAddress else { return nil }
            var hasUpper = false
            for idx in 0 ..< count {
                let byte = ptr[idx]
                if byte >= 0x80 {
                    return nil
                }
                if byte >= 0x41, byte <= 0x5A {
                    hasUpper = true
                }
            }
            guard hasUpper else { return raw }
            let bytes = [UInt8](unsafeUninitializedCapacity: count) { out, outCount in
                guard let dst = out.baseAddress else { return }
                for idx in 0 ..< count {
                    let byte = ptr[idx]
                    dst[idx] = (byte >= 0x41 && byte <= 0x5A) ? (byte | 0x20) : byte
                }
                outCount = count
            }
            return String(bytes: bytes, encoding: .utf8)
        }
        return fast.flatMap(\.self) ?? raw.lowercased()
    }

    /// Writes trimmed, lowercased UTF-8 bytes of `raw` into `arena`, returning
    /// `(offset, length)`. Pure-ASCII inputs incur zero heap allocations.
    @inline(__always)
    private static func appendNormalizedTitle(
        _ raw: String,
        into arena: inout [UInt8]
    ) -> (offset: UInt32, length: UInt32) {
        let startOffset = arena.count
        let handled: UInt32?? = raw.utf8.withContiguousStorageIfAvailable { buf -> UInt32? in
            let count = buf.count
            guard count > 0 else { return 0 }
            guard let ptr = buf.baseAddress else { return nil }
            var start = 0
            while start < count, ptr[start] == 0x20 || ptr[start] == 0x09 {
                start += 1
            }
            var end = count
            while end > start, ptr[end - 1] == 0x20 || ptr[end - 1] == 0x09 {
                end -= 1
            }
            guard start < end else { return 0 }
            let len = end - start
            for idx in start ..< end where ptr[idx] >= 0x80 {
                return nil
            }
            arena.reserveCapacity(startOffset + len)
            for idx in start ..< end {
                let byte = ptr[idx]
                arena.append((byte >= 0x41 && byte <= 0x5A) ? (byte | 0x20) : byte)
            }
            return UInt32(len)
        }
        if let len = handled.flatMap(\.self) {
            return (UInt32(startOffset), len)
        }
        let normalized = raw.trimmingCharacters(in: .whitespaces)
            .lowercased()
            .precomposedStringWithCanonicalMapping
        arena.append(contentsOf: normalized.utf8)
        return (UInt32(startOffset), UInt32(arena.count - startOffset))
    }

    private static func buildArtistKeyIDs(_ artistNames: [Int64: String]) -> [Int64: UInt32] {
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
        return artistIDToKeyID
    }

    static func findDuplicates(
        tracks: [Track],
        artistNames: [Int64: String]
    ) -> [DuplicateGroup] {
        guard tracks.count >= 2 else { return [] }
        let artistIDToKeyID = Self.buildArtistKeyIDs(artistNames)
        var table = DuplicateArena(trackCount: tracks.count)
        for idx in tracks.indices {
            let artistKeyID = tracks[idx].artistID.flatMap { artistIDToKeyID[$0] } ?? 0
            table.insert(track: tracks[idx], index: idx, artistKeyID: artistKeyID)
        }
        guard !table.duplicateEntryIndices.isEmpty else { return [] }
        let unknown = L10n.string("Unknown")
        let groupTitles = table.duplicateEntryIndices.map { eIdx in
            tracks[Int(table.entries[Int(eIdx)].firstTrackIndex)].title ?? unknown
        }
        let order = TrackRowFastSort.sortedIndicesLocalized(groupTitles)
        var groups: [DuplicateGroup] = []
        groups.reserveCapacity(groupTitles.count)
        for gPos in order {
            let entry = table.entries[Int(table.duplicateEntryIndices[gPos])]
            var groupTracks: [Track] = []
            groupTracks.reserveCapacity(Int(entry.count))
            var cur = Int(entry.firstTrackIndex)
            while cur != -1 {
                groupTracks.append(tracks[cur])
                cur = Int(table.nextInGroup[cur])
            }
            let artist = tracks[Int(entry.firstTrackIndex)].artistID.flatMap { artistNames[$0] } ?? ""
            groups.append(
                DuplicateGroup(
                    tracks: groupTracks,
                    representativeTitle: groupTitles[gPos],
                    representativeArtist: artist
                )
            )
        }
        return groups
    }
}
