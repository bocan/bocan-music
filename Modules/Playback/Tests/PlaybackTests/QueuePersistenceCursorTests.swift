import AudioEngine
import Foundation
import Persistence
import Testing
@testable import Playback

@Suite("QueuePersistence cursor saves")
struct QueuePersistenceCursorTests {
    private func makeFormat() -> AudioSourceFormat {
        AudioSourceFormat(
            sampleRate: 44100,
            bitDepth: 16,
            channelCount: 2,
            isInterleaved: false,
            codec: "flac"
        )
    }

    private func makeItem(trackID: Int64) -> QueueItem {
        QueueItem(
            trackID: trackID,
            bookmark: nil,
            fileURL: "/tmp/\(trackID).flac",
            duration: 60,
            sourceFormat: self.makeFormat()
        )
    }

    private func makeItems(count: Int) -> [QueueItem] {
        (0 ..< count).map { self.makeItem(trackID: Int64($0)) }
    }

    @Test("cursor-only save restores the latest cursor and leaves the items intact")
    func cursorOnlySaveRestores() async throws {
        let db = try await Database(location: .inMemory)
        let persistence = QueuePersistence(database: db, debounce: .milliseconds(1))
        let items = self.makeItems(count: 3)

        await persistence.scheduleSave(
            items: items,
            currentIndex: 0,
            repeatMode: .off,
            shuffleState: .off
        )
        await persistence.awaitPendingSaveForTesting()

        await persistence.scheduleCursorSave(
            currentIndex: 2,
            repeatMode: .all,
            shuffleState: .on(seed: 77)
        )
        await persistence.awaitPendingSaveForTesting()

        let cursor = try await SettingsRepository(database: db).get(
            QueueCursorState.self,
            for: QueuePersistence.settingsKeyCursor
        )
        #expect(cursor?.currentIndex == 2)

        let restored = try #require(await persistence.restore())
        #expect(restored.items.map(\.id) == items.map(\.id))
        #expect(restored.currentIndex == 2)
        #expect(restored.repeatMode == .all)
        #expect(restored.shuffleState == .on(seed: 77))
    }

    @Test("full save folds a pending cursor update and clears the cursor key atomically")
    func fullSaveFoldsPendingCursor() async throws {
        let db = try await Database(location: .inMemory)
        let persistence = QueuePersistence(database: db, debounce: .milliseconds(1))
        let items = self.makeItems(count: 200)

        await persistence.scheduleSave(
            items: items,
            currentIndex: 0,
            repeatMode: .off,
            shuffleState: .off
        )
        await persistence.scheduleCursorSave(
            currentIndex: 2,
            repeatMode: .all,
            shuffleState: .on(seed: 42)
        )
        await persistence.awaitPendingSaveForTesting()

        let cursor = try await SettingsRepository(database: db).get(
            QueueCursorState.self,
            for: QueuePersistence.settingsKeyCursor
        )
        #expect(cursor == nil)

        let restored = try #require(await persistence.restore())
        #expect(restored.items.count == 200)
        #expect(restored.currentIndex == 2)
        #expect(restored.repeatMode == .all)
        #expect(restored.shuffleState == .on(seed: 42))
    }

    @Test("many cursor updates before a pending full save keep only the latest one")
    func pendingFullSaveKeepsLatestCursor() async throws {
        let db = try await Database(location: .inMemory)
        let persistence = QueuePersistence(database: db, debounce: .milliseconds(1))
        let items = self.makeItems(count: 100)

        await persistence.scheduleSave(
            items: items,
            currentIndex: 0,
            repeatMode: .off,
            shuffleState: .off
        )
        for index in 1 ... 5 {
            await persistence.scheduleCursorSave(
                currentIndex: index,
                repeatMode: .one,
                shuffleState: .off
            )
        }
        await persistence.awaitPendingSaveForTesting()

        let restored = try #require(await persistence.restore())
        #expect(restored.currentIndex == 5)
        #expect(restored.repeatMode == .one)
    }

    private func restoreWithUnknownItems(
        count: Int,
        unknown: Set<Int>,
        cursorIndex: Int,
        currentItemID: UUID?
    ) async throws -> (restored: RestoredQueue, items: [QueueItem]) {
        let db = try await Database(location: .inMemory)
        let persistence = QueuePersistence(database: db, debounce: .milliseconds(1))
        let items = self.makeItems(count: count)

        await persistence.scheduleSave(
            items: items,
            currentIndex: 0,
            repeatMode: .off,
            shuffleState: .off
        )
        await persistence.awaitPendingSaveForTesting()
        await persistence.scheduleCursorSave(
            currentIndex: cursorIndex,
            repeatMode: .all,
            shuffleState: .off,
            currentItemID: currentItemID ?? items[cursorIndex].id
        )
        await persistence.awaitPendingSaveForTesting()

        let repo = SettingsRepository(database: db)
        let saved = try #require(try await repo.get(CursorAnyJSON.self, for: QueuePersistence.settingsKeyV2))
        guard case var .object(payload) = saved, case var .array(rows) = payload["items"] else {
            throw CursorTestError.unexpectedShape
        }
        for index in unknown {
            guard case var .object(row) = rows[index], case var .object(source) = row["playableSource"] else { continue }
            source["kind"] = .string("aKindFromTheFuture")
            row["playableSource"] = .object(source)
            rows[index] = .object(row)
        }
        payload["items"] = .array(rows)
        try await repo.set(CursorAnyJSON.object(payload), for: QueuePersistence.settingsKeyV2)

        let restored = try #require(await persistence.restore())
        return (restored, items)
    }

    @Test("cursor current item ID survives lenient restore dropping an earlier item")
    func cursorItemIDSurvivesDrop() async throws {
        let result = try await self.restoreWithUnknownItems(
            count: 4,
            unknown: [1],
            cursorIndex: 2,
            currentItemID: nil
        )
        #expect(result.restored.items.map(\.trackID) == [0, 2, 3])
        let index = try #require(result.restored.currentIndex)
        #expect(result.restored.items[index].id == result.items[2].id)
        #expect(result.restored.repeatMode == .all)
    }

    @Test("dropped current item maps through the cursor index to the next survivor")
    func droppedCurrentMapsToNextSurvivor() async throws {
        let result = try await self.restoreWithUnknownItems(
            count: 4,
            unknown: [2],
            cursorIndex: 2,
            currentItemID: nil
        )
        #expect(result.restored.items.map(\.trackID) == [0, 1, 3])
        #expect(result.restored.currentIndex == 2)
        #expect(result.restored.items[2].id == result.items[3].id)
    }

    @Test("a cursor with a different queue token is ignored")
    func staleCursorTokenIgnored() async throws {
        let db = try await Database(location: .inMemory)
        let persistence = QueuePersistence(database: db, debounce: .milliseconds(1))
        let items = self.makeItems(count: 3)

        await persistence.scheduleSave(
            items: items,
            currentIndex: 1,
            repeatMode: .off,
            shuffleState: .off
        )
        await persistence.awaitPendingSaveForTesting()

        let stale = QueueCursorState(
            queueToken: UUID(),
            currentItemID: items[0].id,
            currentIndex: 0,
            repeatMode: .all,
            shuffleState: .on(seed: 9)
        )
        let repo = SettingsRepository(database: db)
        try await repo.set(stale, for: QueuePersistence.settingsKeyCursor)

        let restored = try #require(await persistence.restore())
        #expect(restored.currentIndex == 1)
        #expect(restored.repeatMode == .off)
        #expect(restored.shuffleState == .off)
    }

    @Test("a later full save clears a previously written cursor")
    func fullSaveAfterCursorClearsIt() async throws {
        let db = try await Database(location: .inMemory)
        let persistence = QueuePersistence(database: db, debounce: .milliseconds(1))
        let items = self.makeItems(count: 3)

        await persistence.scheduleSave(
            items: items,
            currentIndex: 0,
            repeatMode: .off,
            shuffleState: .off
        )
        await persistence.awaitPendingSaveForTesting()
        await persistence.scheduleCursorSave(
            currentIndex: 2,
            repeatMode: .all,
            shuffleState: .off
        )
        await persistence.awaitPendingSaveForTesting()

        await persistence.scheduleSave(
            items: items,
            currentIndex: 1,
            repeatMode: .one,
            shuffleState: .off
        )
        await persistence.awaitPendingSaveForTesting()

        let cursor = try await SettingsRepository(database: db).get(
            QueueCursorState.self,
            for: QueuePersistence.settingsKeyCursor
        )
        #expect(cursor == nil)
        let restored = try #require(await persistence.restore())
        #expect(restored.currentIndex == 1)
        #expect(restored.repeatMode == .one)
    }

    @Test("a cursor with an older schema version is ignored")
    func olderCursorVersionIgnored() async throws {
        let db = try await Database(location: .inMemory)
        let persistence = QueuePersistence(database: db, debounce: .milliseconds(1))
        let items = self.makeItems(count: 3)

        await persistence.scheduleSave(
            items: items,
            currentIndex: 0,
            repeatMode: .off,
            shuffleState: .off
        )
        await persistence.awaitPendingSaveForTesting()
        await persistence.scheduleCursorSave(
            currentIndex: 2,
            repeatMode: .all,
            shuffleState: .on(seed: 3),
            currentItemID: items[2].id
        )
        await persistence.awaitPendingSaveForTesting()

        let repo = SettingsRepository(database: db)
        var cursor = try #require(try await repo.get(
            QueueCursorState.self,
            for: QueuePersistence.settingsKeyCursor
        ))
        cursor.version = QueuePersistence.currentSchemaVersion - 1
        try await repo.set(cursor, for: QueuePersistence.settingsKeyCursor)

        let restored = try #require(await persistence.restore())
        #expect(restored.currentIndex == 0)
        #expect(restored.repeatMode == .off)
        #expect(restored.shuffleState == .off)
    }

    @Test("discarding a future schema blob also removes cursor keys")
    func futureSchemaDiscardRemovesCursors() async throws {
        let db = try await Database(location: .inMemory)
        let repo = SettingsRepository(database: db)
        let persistence = QueuePersistence(database: db, debounce: .milliseconds(1))
        let future = FutureQueuePayload(
            version: QueuePersistence.currentSchemaVersion + 1,
            items: [],
            currentIndex: nil,
            repeatMode: .off,
            shuffleState: .off
        )
        try await repo.set(future, for: QueuePersistence.settingsKeyV2)
        let cursor = QueueCursorState(
            queueToken: UUID(),
            currentItemID: nil,
            currentIndex: nil,
            repeatMode: .all,
            shuffleState: .off
        )
        try await repo.set(cursor, for: QueuePersistence.settingsKeyCursor)
        try await repo.set(cursor, for: QueuePersistence.legacyCursorKey)

        let restored = try #require(await persistence.restore())
        #expect(restored.schemaWarning != nil)
        #expect(restored.items.isEmpty)
        #expect(try await repo.get(QueueCursorState.self, for: QueuePersistence.settingsKeyCursor) == nil)
        #expect(try await repo.get(QueueCursorState.self, for: QueuePersistence.legacyCursorKey) == nil)
    }

    @Test("queue changes route to cursor, full, or ignored persistence")
    func changeRouting() {
        #expect(QueuePlayer.persistenceAction(for: .currentChanged(newIndex: 1, previousIndex: 0)) == .cursor)
        #expect(QueuePlayer.persistenceAction(for: .repeatChanged(.all)) == .cursor)
        #expect(QueuePlayer.persistenceAction(for: .stopAfterCurrentChanged(true)) == .ignore)
        #expect(QueuePlayer.persistenceAction(for: .shuffleChanged(.off)) == .full)
        #expect(QueuePlayer.persistenceAction(for: .cleared) == .full)
        #expect(QueuePlayer.persistenceAction(for: .moved(fromIndex: 0, toIndex: 1)) == .full)
    }

    @Test("legacy v1 migration removes stale cursor records")
    func legacyMigrationClearsCursorKeys() async throws {
        let db = try await Database(location: .inMemory)
        let repo = SettingsRepository(database: db)
        let persistence = QueuePersistence(database: db, debounce: .milliseconds(1))
        let legacy = LegacyEmptyQueuePayload(
            items: [],
            currentIndex: nil,
            repeatMode: .off,
            shuffleState: .off
        )
        try await repo.set(legacy, for: QueuePersistence.settingsKeyV1)
        let cursor = QueueCursorState(
            queueToken: UUID(),
            currentItemID: nil,
            currentIndex: nil,
            repeatMode: .all,
            shuffleState: .off
        )
        try await repo.set(cursor, for: QueuePersistence.settingsKeyCursor)
        try await repo.set(cursor, for: QueuePersistence.legacyCursorKey)

        let restored = try #require(await persistence.restore())
        #expect(restored.items.isEmpty)
        #expect(restored.schemaWarning == nil)
        #expect(try await repo.get(QueueCursorState.self, for: QueuePersistence.settingsKeyCursor) == nil)
        #expect(try await repo.get(QueueCursorState.self, for: QueuePersistence.legacyCursorKey) == nil)
        #expect(try await repo.get(Data.self, for: QueuePersistence.settingsKeyV1) == nil)
    }

    @Test("restoring an old blob strips embedded local bookmark bytes")
    func restoreStripsOldLocalBookmarkBytes() async throws {
        let db = try await Database(location: .inMemory)
        let persistence = QueuePersistence(database: db, debounce: .milliseconds(1))
        let repo = SettingsRepository(database: db)
        let items = self.makeItems(count: 2)

        await persistence.scheduleSave(
            items: items,
            currentIndex: 0,
            repeatMode: .off,
            shuffleState: .off
        )
        await persistence.awaitPendingSaveForTesting()

        let saved = try #require(try await repo.get(CursorAnyJSON.self, for: QueuePersistence.settingsKeyV2))
        guard case var .object(payload) = saved, case var .array(rows) = payload["items"] else {
            throw CursorTestError.unexpectedShape
        }
        guard case var .object(first) = rows[0], case var .object(source) = first["playableSource"] else {
            throw CursorTestError.unexpectedShape
        }
        source["bookmark"] = .string(Data([0x01, 0x02, 0x03]).base64EncodedString())
        first["playableSource"] = .object(source)
        rows[0] = .object(first)
        payload["items"] = .array(rows)
        try await repo.set(CursorAnyJSON.object(payload), for: QueuePersistence.settingsKeyV2)

        let restored = try #require(await persistence.restore())
        #expect(restored.items.count == 2)
        #expect(restored.items[0].playableSource == .localBookmark(Data()))
        #expect(restored.items[0].bookmark == nil)
    }

    @Test("an old v2 payload without a queue token ignores a cursor")
    func oldPayloadIgnoresCursor() async throws {
        let db = try await Database(location: .inMemory)
        let persistence = QueuePersistence(database: db, debounce: .milliseconds(1))
        let items = self.makeItems(count: 3)
        let repo = SettingsRepository(database: db)

        await persistence.scheduleSave(
            items: items,
            currentIndex: 1,
            repeatMode: .off,
            shuffleState: .off
        )
        await persistence.awaitPendingSaveForTesting()
        await persistence.scheduleCursorSave(
            currentIndex: 2,
            repeatMode: .all,
            shuffleState: .off,
            currentItemID: items[2].id
        )
        await persistence.awaitPendingSaveForTesting()

        let saved = try #require(try await repo.get(CursorAnyJSON.self, for: QueuePersistence.settingsKeyV2))
        guard case var .object(payload) = saved else { throw CursorTestError.unexpectedShape }
        payload["version"] = .number(Double(QueuePersistence.currentSchemaVersion - 1))
        payload.removeValue(forKey: "queueToken")
        try await repo.set(CursorAnyJSON.object(payload), for: QueuePersistence.settingsKeyV2)

        let restored = try #require(await persistence.restore())
        #expect(restored.currentIndex == 1)
        #expect(restored.repeatMode == .off)
    }
}

private struct LegacyEmptyQueuePayload: Codable, Sendable {
    let items: [CursorAnyJSON]
    let currentIndex: Int?
    let repeatMode: RepeatMode
    let shuffleState: ShuffleState
}

private struct FutureQueuePayload: Codable, Sendable {
    let version: Int
    let items: [CursorAnyJSON]
    let currentIndex: Int?
    let repeatMode: RepeatMode
    let shuffleState: ShuffleState
}

private enum CursorTestError: Error {
    case unexpectedShape
}

private enum CursorAnyJSON: Codable, Sendable {
    case object([String: Self])
    case array([Self])
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    init(from decoder: any Swift.Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([Self].self) {
            self = .array(value)
        } else {
            self = try .object(container.decode([String: Self].self))
        }
    }

    func encode(to encoder: any Swift.Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .object(value):
            try container.encode(value)

        case let .array(value):
            try container.encode(value)

        case let .string(value):
            try container.encode(value)

        case let .number(value):
            try container.encode(value)

        case let .bool(value):
            try container.encode(value)

        case .null:
            try container.encodeNil()
        }
    }
}
