import Foundation
import Observability
import Persistence

// MARK: - PersistedQueueItemV2

/// Codable DTO used for queue persistence (schema v2).
///
/// Adds `playableSource` so remote Subsonic items round-trip correctly.
/// Like the v1 shape, this deliberately **omits** the security-scoped
/// `BookmarkBlob` from `QueueItem` — each bookmark is a 2–8 KB binary
/// blob and 14 000+ items can produce 100+ MB of Base64 in the JSON
/// payload, which starves the CoreAudio IOWorkLoop and causes audible
/// pops. Bookmarks are re-fetched from the Library database on demand.
private struct PersistedQueueItemV2: Codable {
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
private struct LenientQueueItemV2: Decodable {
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
private struct PersistedQueueItemV1: Codable {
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

private struct QueuePayloadV2: Codable {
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
        queueToken: UUID? = nil,
        items: [PersistedQueueItemV2],
        currentIndex: Int?,
        repeatMode: RepeatMode,
        shuffleState: ShuffleState
    ) {
        self.version = version
        self.queueToken = queueToken
        self.items = items
        self.currentIndex = currentIndex
        self.repeatMode = repeatMode
        self.shuffleState = shuffleState
    }
}

private struct QueuePayloadV1: Codable {
    var items: [PersistedQueueItemV1]
    var currentIndex: Int?
    var repeatMode: RepeatMode
    var shuffleState: ShuffleState
}

// MARK: - QueuePersistence

/// Saves and restores the playback queue from the `settings` table.
///
/// Active key: `"playback.queue.v2"` (Codable JSON blob via
/// `SettingsRepository`). Cursor-only updates (`currentIndex`, `repeatMode`,
/// `shuffleState`) write a small `"playback.queue.cursor.v3"` record
/// instead of re-serializing the entire item list on every track transition.
public actor QueuePersistence {
    static let settingsKeyV1 = "playback.queue.v1"
    static let settingsKeyV2 = "playback.queue.v2"
    static let settingsKeyCursor = "playback.queue.cursor.v3"
    static let legacyCursorKey = "playback.queue.cursor.v2"
    static let cursorKeysToRemove = [settingsKeyCursor, legacyCursorKey]
    /// The schema version this build writes. Increment when changing the queue
    /// or cursor format in a way older builds cannot interpret safely.
    public static let currentSchemaVersion = 3

    private struct PendingFullSave {
        var items: [QueueItem]
        var cursor: QueueCursorState
        var token: UUID
    }

    private let repo: SettingsRepository
    private let log = AppLogger.make(.playback)
    /// How long `scheduleSave` coalesces rapid calls before writing. Injectable
    /// so tests can collapse the window instead of sleeping past the 2 s default.
    private let debounce: Duration
    private var pendingFullSave: PendingFullSave?
    private var pendingCursorSave: QueueCursorState?
    private var pendingSaveTask: Task<Void, Never>?
    private var saveGeneration: UInt64 = 0
    private var currentQueueToken = UUID()
    /// Tail of the background write chain. Every database write waits for the
    /// previous write, so full and cursor saves cannot finish out of order.
    private var writeTail: Task<Void, Never>?

    /// Creates a persistence actor that reads and writes the `settings` table
    /// of `database`. `debounce` is how long `scheduleSave` waits before it writes.
    public init(database: Database, debounce: Duration = .seconds(2)) {
        self.repo = SettingsRepository(database: database)
        self.debounce = debounce
    }

    // MARK: - Save

    /// Debounced full save (items + cursor). Multiple rapid calls coalesce into one write.
    public func scheduleSave(
        items: [QueueItem],
        currentIndex: Int?,
        repeatMode: RepeatMode,
        shuffleState: ShuffleState
    ) {
        let token = UUID()
        self.currentQueueToken = token
        self.pendingFullSave = PendingFullSave(
            items: items,
            cursor: QueueCursorState(
                queueToken: token,
                currentItemID: nil,
                currentIndex: currentIndex,
                repeatMode: repeatMode,
                shuffleState: shuffleState
            ),
            token: token
        )
        self.pendingCursorSave = nil
        self.schedulePendingFlush()
    }

    /// Lightweight debounced save for cursor-only changes (`currentIndex`,
    /// `repeatMode`, `shuffleState`) when the item array is unchanged (~64 B
    /// instead of re-encoding up to 50k items into JSON on every track advance).
    public func scheduleCursorSave(
        currentItemID: UUID? = nil,
        currentIndex: Int?,
        repeatMode: RepeatMode,
        shuffleState: ShuffleState
    ) {
        let cursor = QueueCursorState(
            queueToken: self.currentQueueToken,
            currentItemID: currentItemID,
            currentIndex: currentIndex,
            repeatMode: repeatMode,
            shuffleState: shuffleState
        )
        // A pending full save owns the structural write. Fold the latest cursor
        // into it instead of racing a second write; the full save's debounce
        // still fires on schedule.
        if var full = self.pendingFullSave {
            full.cursor = cursor
            self.pendingFullSave = full
            return
        }
        self.pendingCursorSave = cursor
        self.schedulePendingFlush()
    }

    private func schedulePendingFlush() {
        self.saveGeneration &+= 1
        let generation = self.saveGeneration
        self.pendingSaveTask?.cancel()
        let debounce = self.debounce
        self.pendingSaveTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled else { return }
            await self.flushPending(generation: generation)
        }
    }

    private func flushPending(generation: UInt64) async {
        guard generation == self.saveGeneration else { return }
        if let full = self.pendingFullSave {
            self.pendingFullSave = nil
            self.pendingCursorSave = nil
            self.enqueueWrite(self.fullSaveOperation(items: full.items, cursor: full.cursor, token: full.token))
        } else if let cursor = self.pendingCursorSave {
            self.pendingCursorSave = nil
            self.enqueueWrite(self.cursorSaveOperation(cursor))
        }
    }

    private func enqueueWrite(_ operation: @escaping @Sendable () async -> Void) {
        let previous = self.writeTail
        self.writeTail = Task.detached(priority: .background) {
            await previous?.value
            await operation()
        }
    }

    private func fullSaveOperation(
        items: [QueueItem],
        cursor: QueueCursorState,
        token: UUID
    ) -> @Sendable () async -> Void {
        let repo = self.repo
        let log = self.log
        let count = items.count
        return {
            let slimItems = items.map { PersistedQueueItemV2(from: $0) }
            let payload = QueuePayloadV2(
                version: QueuePersistence.currentSchemaVersion,
                queueToken: token,
                items: slimItems,
                currentIndex: cursor.currentIndex,
                repeatMode: cursor.repeatMode,
                shuffleState: cursor.shuffleState
            )
            do {
                try await repo.set(
                    payload,
                    for: QueuePersistence.settingsKeyV2,
                    removingKeys: QueuePersistence.cursorKeysToRemove
                )
                log.debug("queue.saved", ["count": count, "schema": QueuePersistence.currentSchemaVersion])
            } catch {
                log.error("queue.save.failed", ["error": String(reflecting: error)])
            }
        }
    }

    private func cursorSaveOperation(_ cursor: QueueCursorState) -> @Sendable () async -> Void {
        let repo = self.repo
        let log = self.log
        return {
            do {
                try await repo.set(cursor, for: QueuePersistence.settingsKeyCursor)
            } catch {
                log.error("queue.cursor.save.failed", ["error": String(reflecting: error)])
            }
        }
    }

    #if DEBUG
        /// Awaits any in-flight debounced save. Test-only seam so suites can
        /// deterministically wait for `scheduleSave` / `scheduleCursorSave` to
        /// complete instead of sleeping past a guessed window (#323).
        func awaitPendingSaveForTesting() async {
            while true {
                let generation = self.saveGeneration
                if let task = self.pendingSaveTask {
                    await task.value
                }
                if generation == self.saveGeneration,
                   self.pendingFullSave == nil,
                   self.pendingCursorSave == nil {
                    break
                }
            }
            await self.writeTail?.value
        }
    #endif

    // MARK: - Restore

    /// Returns the previously persisted queue, or `nil` if none exists.
    ///
    /// Also returns a human-readable `schemaWarning` string when the on-disk
    /// blob was written by a *newer* build (i.e. its `version` field exceeds
    /// ``currentSchemaVersion``).  In that case the blob is discarded and the
    /// queue starts empty; callers should surface the warning to the user.
    ///
    /// Transparently migrates a legacy v1 blob to v2 on first read.
    public func restore() async -> RestoredQueue? {
        do {
            if let payload: QueuePayloadV2 = try await repo.get(QueuePayloadV2.self, for: Self.settingsKeyV2) {
                return await self.restoreV2Payload(payload)
            }
            if let legacy: QueuePayloadV1 = try await repo.get(QueuePayloadV1.self, for: Self.settingsKeyV1) {
                return await self.restoreLegacyPayload(legacy)
            }
            return nil
        } catch {
            self.log.error("queue.restore.failed", ["error": String(reflecting: error)])
            return nil
        }
    }

    private func restoreV2Payload(_ payload: QueuePayloadV2) async -> RestoredQueue {
        // Guard against future-version blobs written by a newer build.
        if payload.version > Self.currentSchemaVersion {
            return await self.discardFutureSchemaBlob(onDiskVersion: payload.version)
        }
        let items = payload.items.map { $0.toQueueItem() }
        self.log.debug("queue.restore", ["count": items.count, "schema": payload.version])
        if !payload.droppedItemFailures.isEmpty {
            // The rest of the queue restores; these items are gone.
            self.log.warning("queue.restore.itemsDropped", [
                "dropped": payload.droppedItemFailures.count,
                "firstError": payload.droppedItemFailures[0],
            ])
        }
        self.currentQueueToken = payload.queueToken ?? UUID()
        var currentIndex = payload.currentIndex
        var repeatMode = payload.repeatMode
        var shuffleState = payload.shuffleState
        do {
            if let cursor: QueueCursorState = try await self.repo.get(
                QueueCursorState.self,
                for: Self.settingsKeyCursor
            ) {
                if cursor.version == QueuePersistence.currentSchemaVersion,
                   let payloadToken = payload.queueToken,
                   cursor.queueToken == payloadToken {
                    if let itemID = cursor.currentItemID,
                       let index = items.firstIndex(where: { $0.id == itemID }) {
                        currentIndex = index
                    } else if let rawIndex = cursor.currentIndex {
                        if let mapped = payload.adjustedIndex(for: rawIndex),
                           items.indices.contains(mapped) {
                            currentIndex = mapped
                        }
                    } else if cursor.currentItemID == nil {
                        currentIndex = nil
                    }
                    repeatMode = cursor.repeatMode
                    shuffleState = cursor.shuffleState
                } else {
                    self.log.debug("queue.restore.cursorStale", [:])
                }
            }
        } catch {
            self.log.warning("queue.restore.cursorReadFailed", [
                "error": String(reflecting: error),
            ])
        }
        return RestoredQueue(
            items: items,
            currentIndex: currentIndex,
            repeatMode: repeatMode,
            shuffleState: shuffleState,
            schemaWarning: nil
        )
    }

    private func restoreLegacyPayload(_ legacy: QueuePayloadV1) async -> RestoredQueue {
        let items = legacy.items.map { $0.toQueueItem() }
        self.log.info("queue.restore.migrate.v1.v2", ["count": items.count])
        await self.flush(
            items: items,
            currentIndex: legacy.currentIndex,
            repeatMode: legacy.repeatMode,
            shuffleState: legacy.shuffleState
        )
        do {
            try await self.repo.remove(key: Self.settingsKeyV1)
        } catch {
            // The v1 blob survives, so this migration runs again on
            // the next launch, and the one after (#494).
            self.log.warning("queue.restore.legacyBlobRemoveFailed", [
                "error": String(reflecting: error),
            ])
        }
        return RestoredQueue(
            items: items,
            currentIndex: legacy.currentIndex,
            repeatMode: legacy.repeatMode,
            shuffleState: legacy.shuffleState,
            schemaWarning: nil
        )
    }

    /// Logs and deletes a blob written by a newer build, and returns the
    /// empty queue with the warning the user sees.
    private func discardFutureSchemaBlob(onDiskVersion: Int) async -> RestoredQueue {
        self.log.warning("queue.restore.future_schema", [
            "on_disk": onDiskVersion,
            "build": Self.currentSchemaVersion,
        ])
        // Delete the incompatible blob and any cursor records so we don't hit
        // this on every launch and stale cursor state cannot survive.
        do {
            try await self.repo.remove(keys: [Self.settingsKeyV2] + Self.cursorKeysToRemove)
        } catch {
            // It stays on disk, so the warning above repeats on
            // every launch with nothing explaining why (#494).
            self.log.warning("queue.restore.futureBlobRemoveFailed", [
                "error": String(reflecting: error),
            ])
        }
        return RestoredQueue(
            items: [],
            currentIndex: nil,
            repeatMode: .off,
            shuffleState: .off,
            schemaWarning: "Saved queue is from a newer version of Bòcan — starting fresh."
        )
    }

    // MARK: - Private

    private func flush(
        items: [QueueItem],
        currentIndex: Int?,
        repeatMode: RepeatMode,
        shuffleState: ShuffleState
    ) async {
        let token = UUID()
        self.currentQueueToken = token
        let cursor = QueueCursorState(
            queueToken: token,
            currentItemID: nil,
            currentIndex: currentIndex,
            repeatMode: repeatMode,
            shuffleState: shuffleState
        )
        self.enqueueWrite(self.fullSaveOperation(items: items, cursor: cursor, token: token))
        await self.writeTail?.value
    }
}
