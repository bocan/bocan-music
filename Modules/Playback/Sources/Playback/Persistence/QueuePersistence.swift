import Foundation
import Observability
import Persistence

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

    private struct CursorRestoreState {
        let currentIndex: Int?
        let repeatMode: RepeatMode
        let shuffleState: ShuffleState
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
        currentIndex: Int?,
        repeatMode: RepeatMode,
        shuffleState: ShuffleState,
        currentItemID: UUID? = nil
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
                items: slimItems,
                currentIndex: cursor.currentIndex,
                repeatMode: cursor.repeatMode,
                shuffleState: cursor.shuffleState,
                queueToken: token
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
        self.logRestore(payload, itemCount: items.count)
        self.currentQueueToken = payload.queueToken ?? UUID()
        let state = await self.restoreCursorState(payload: payload, items: items)
        return RestoredQueue(
            items: items,
            currentIndex: state.currentIndex,
            repeatMode: state.repeatMode,
            shuffleState: state.shuffleState,
            schemaWarning: nil
        )
    }

    private func logRestore(_ payload: QueuePayloadV2, itemCount: Int) {
        self.log.debug("queue.restore", ["count": itemCount, "schema": payload.version])
        if !payload.droppedItemFailures.isEmpty {
            // The rest of the queue restores; these items are gone.
            self.log.warning("queue.restore.itemsDropped", [
                "dropped": payload.droppedItemFailures.count,
                "firstError": payload.droppedItemFailures[0],
            ])
        }
    }

    private func restoreCursorState(
        payload: QueuePayloadV2,
        items: [QueueItem]
    ) async -> CursorRestoreState {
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
        return CursorRestoreState(
            currentIndex: currentIndex,
            repeatMode: repeatMode,
            shuffleState: shuffleState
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
