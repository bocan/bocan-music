import Foundation

// MARK: - PersistedQueueItemV2

/// Codable DTO used for queue persistence (schema v2).
///
/// Adds `playableSource` so remote Subsonic items round-trip correctly.
/// Like the v1 shape, this deliberately **omits** the security-scoped
/// `BookmarkBlob` from `QueueItem` — each bookmark is a 2–8 KB binary
/// blob and 14 000+ items can produce 100+ MB of Base64 in the JSON
/// payload, which starves the CoreAudio IOWorkLoop and causes audible
/// pops. Bookmarks are re-fetched from the Library database on demand.
struct PersistedQueueItemV2: Codable {
    let id: UUID
    let trackID: Int64
    let fileURL: String
    let duration: TimeInterval
    let sourceFormat: AudioSourceFormat
    let title: String?
    let artistName: String?
    let genre: String?
    let rating: Int
    let loved: Bool
    let playCount: Int
    let excludedFromShuffle: Bool
    let lastPlayedAt: Int64?
    let albumID: Int64?
    let artistID: Int64?
    let playableSource: PlayableSource

    init(from item: QueueItem) {
        self.id = item.id
        self.trackID = item.trackID
        self.fileURL = item.fileURL
        self.duration = item.duration
        self.sourceFormat = item.sourceFormat
        self.title = item.title
        self.artistName = item.artistName
        self.genre = item.genre
        self.rating = item.rating
        self.loved = item.loved
        self.playCount = item.playCount
        self.excludedFromShuffle = item.excludedFromShuffle
        self.lastPlayedAt = item.lastPlayedAt
        self.albumID = item.albumID
        self.artistID = item.artistID
        // Strip embedded security-scoped bookmark bytes from `.localBookmark`
        // so 50k local items never serialize 150–400 MB of Base64 JSON (which
        // also caused 450 MB–1.2 GB spikes on every track change). Remote
        // sources (`.subsonic`, `.jellyfin`, `.podcast`, `.internetRadio`) are
        // preserved verbatim.
        self.playableSource = Self.strippedLocalBookmark(item.playableSource)
    }

    private static func strippedLocalBookmark(_ source: PlayableSource) -> PlayableSource {
        if case .localBookmark = source {
            return .localBookmark(Data())
        }
        return source
    }

    func toQueueItem() -> QueueItem {
        QueueItem(
            id: self.id,
            trackID: self.trackID,
            bookmark: nil, // re-fetched from Library database on demand
            fileURL: self.fileURL,
            duration: self.duration,
            sourceFormat: self.sourceFormat,
            title: self.title,
            artistName: self.artistName,
            genre: self.genre,
            rating: self.rating,
            loved: self.loved,
            playCount: self.playCount,
            excludedFromShuffle: self.excludedFromShuffle,
            lastPlayedAt: self.lastPlayedAt,
            albumID: self.albumID,
            artistID: self.artistID,
            playableSource: Self.strippedLocalBookmark(self.playableSource)
        )
    }
}

// MARK: - LenientQueueItemV2

/// One saved queue item that is allowed to fail to decode.
///
/// A build cannot read a `PlayableSource` kind that a newer build wrote (for
/// example a `.jellyfin` item, ADR-097, read by a build that has no such case).
/// Before this, one such item failed the whole payload and the user lost the
/// entire queue. Now that item is dropped and the reason is kept for the log.
struct LenientQueueItemV2: Decodable {
    let item: PersistedQueueItemV2?
    /// Why the item did not decode, for the restore log; `nil` when it did.
    let failure: String?

    init(from decoder: any Decoder) throws {
        do {
            self.item = try PersistedQueueItemV2(from: decoder)
            self.failure = nil
        } catch {
            self.item = nil
            self.failure = String(reflecting: error)
        }
    }
}

// MARK: - PersistedQueueItemV1 (legacy)

/// Legacy queue item shape without `playableSource`. Decoded only during a
/// one-shot migration on first launch after upgrading to schema v2.
struct PersistedQueueItemV1: Codable {
    let id: UUID
    let trackID: Int64
    let fileURL: String
    let duration: TimeInterval
    let sourceFormat: AudioSourceFormat
    let title: String?
    let artistName: String?
    let genre: String?
    let rating: Int
    let loved: Bool
    let playCount: Int
    let excludedFromShuffle: Bool
    let lastPlayedAt: Int64?
    let albumID: Int64?
    let artistID: Int64?

    func toQueueItem() -> QueueItem {
        QueueItem(
            id: self.id,
            trackID: self.trackID,
            bookmark: nil,
            fileURL: self.fileURL,
            duration: self.duration,
            sourceFormat: self.sourceFormat,
            title: self.title,
            artistName: self.artistName,
            genre: self.genre,
            rating: self.rating,
            loved: self.loved,
            playCount: self.playCount,
            excludedFromShuffle: self.excludedFromShuffle,
            lastPlayedAt: self.lastPlayedAt,
            albumID: self.albumID,
            artistID: self.artistID,
            playableSource: .localBookmark(Data())
        )
    }
}

// MARK: - Codable payloads

struct QueuePayloadV2: Codable {
    /// Schema version written by this build.  Old blobs without a `version`
    /// field decode as `2` (the original v2 schema).  A future build that
    /// bumps this number will be detectable by downgraded builds.
    var version: Int
    /// Matches the companion cursor record to this exact payload. Nil on old
    /// v2 blobs; such blobs ignore any cursor key.
    var queueToken: UUID?
    var items: [PersistedQueueItemV2]
    var currentIndex: Int?
    var repeatMode: RepeatMode
    var shuffleState: ShuffleState
    /// Why each dropped item did not decode. Never written; filled only by
    /// the decoder, so `restore()` can log what the user lost.
    var droppedItemFailures: [String] = []
    /// Decode-only survival mask for remapping a saved index through dropped
    /// items. Never written.
    var itemSurvived: [Bool] = []

    private enum CodingKeys: String, CodingKey {
        case version, queueToken, items, currentIndex, repeatMode, shuffleState
    }

    /// Forward-compatible decoder: `version` defaults to `2` so blobs written
    /// before this field was added continue to decode correctly. An item that
    /// does not decode is dropped on its own (see `LenientQueueItemV2`), and
    /// `currentIndex` moves so it still points at the same item, or at the
    /// next one that survived when the current item itself was dropped.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 2
        self.queueToken = try c.decodeIfPresent(UUID.self, forKey: .queueToken)
        let lenient = try c.decode([LenientQueueItemV2].self, forKey: .items)
        self.items = lenient.compactMap(\.item)
        self.droppedItemFailures = lenient.compactMap(\.failure)
        self.itemSurvived = lenient.map { $0.item != nil }
        let savedIndex = try c.decodeIfPresent(Int.self, forKey: .currentIndex)
        self.currentIndex = Self.adjustedIndex(savedIndex, in: self.itemSurvived)
        self.repeatMode = try c.decode(RepeatMode.self, forKey: .repeatMode)
        self.shuffleState = try c.decode(ShuffleState.self, forKey: .shuffleState)
    }

    /// The index of the saved current item among the items that survived.
    /// `kept[i]` says whether saved item `i` decoded. A dropped current item
    /// hands over to the next survivor; with none after it, nothing is current.
    static func adjustedIndex(_ index: Int?, in kept: [Bool]) -> Int? {
        guard let index, index >= 0, index < kept.count else { return index }
        let survivorsBefore = kept[..<index].count { $0 }
        let survivorsTotal = kept.count { $0 }
        return survivorsBefore < survivorsTotal ? survivorsBefore : nil
    }

    func adjustedIndex(for index: Int?) -> Int? {
        Self.adjustedIndex(index, in: self.itemSurvived)
    }

    init(
        version: Int,
        items: [PersistedQueueItemV2],
        currentIndex: Int?,
        repeatMode: RepeatMode,
        shuffleState: ShuffleState,
        queueToken: UUID? = nil
    ) {
        self.version = version
        self.queueToken = queueToken
        self.items = items
        self.currentIndex = currentIndex
        self.repeatMode = repeatMode
        self.shuffleState = shuffleState
    }
}

struct QueuePayloadV1: Codable {
    var items: [PersistedQueueItemV1]
    var currentIndex: Int?
    var repeatMode: RepeatMode
    var shuffleState: ShuffleState
}
