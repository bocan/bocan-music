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
    /// Identifies the full payload this cursor belongs to. A cursor that does
    /// not match the current payload token is stale and must not be applied.
    var queueToken: UUID?
    /// Stable queue-item identity for the current item. Survives lenient
    /// restore dropping unrelated items, unlike a raw array index.
    var currentItemID: UUID?
    var currentIndex: Int?
    var repeatMode: RepeatMode
    var shuffleState: ShuffleState
}
