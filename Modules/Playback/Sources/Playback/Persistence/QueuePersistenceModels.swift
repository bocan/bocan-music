import AudioEngine
import Foundation

// MARK: - RestoredQueue

/// What `QueuePersistence.restore()` read back from the settings table.
public struct RestoredQueue: Sendable {
    /// The queue's items, in order.
    public let items: [QueueItem]
    /// The index of the item that was current, if one was.
    public let currentIndex: Int?
    /// The repeat mode in effect when the queue was saved.
    public let repeatMode: RepeatMode
    /// The shuffle state in effect when the queue was saved.
    public let shuffleState: ShuffleState
    /// A message for the user when the saved queue was discarded because a
    /// newer build wrote it; `nil` otherwise.
    public let schemaWarning: String?
}

struct QueueCursorState: Codable, Sendable, Equatable {
    /// Cursor record schema version. Mismatched records are ignored.
    var version: Int
    /// Identifies the full payload this cursor belongs to. A cursor that does
    /// not match the current payload token is stale and must not be applied.
    var queueToken: UUID?
    /// Stable queue-item identity for the current item. Survives lenient
    /// restore dropping unrelated items, unlike a raw array index.
    var currentItemID: UUID?
    var currentIndex: Int?
    var repeatMode: RepeatMode
    var shuffleState: ShuffleState

    init(
        queueToken: UUID?,
        currentItemID: UUID?,
        currentIndex: Int?,
        repeatMode: RepeatMode,
        shuffleState: ShuffleState,
        version: Int = QueuePersistence.currentSchemaVersion
    ) {
        self.version = version
        self.queueToken = queueToken
        self.currentItemID = currentItemID
        self.currentIndex = currentIndex
        self.repeatMode = repeatMode
        self.shuffleState = shuffleState
    }

    private enum CodingKeys: String, CodingKey {
        case version, queueToken, currentItemID, currentIndex, repeatMode, shuffleState
    }

    init(from decoder: any Swift.Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 2
        self.queueToken = try c.decodeIfPresent(UUID.self, forKey: .queueToken)
        self.currentItemID = try c.decodeIfPresent(UUID.self, forKey: .currentItemID)
        self.currentIndex = try c.decodeIfPresent(Int.self, forKey: .currentIndex)
        self.repeatMode = try c.decode(RepeatMode.self, forKey: .repeatMode)
        self.shuffleState = try c.decode(ShuffleState.self, forKey: .shuffleState)
    }
}
