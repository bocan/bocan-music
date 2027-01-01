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
}
