import Foundation
import Persistence

actor PendingTracks {
    private var tracks: [Track]?
    private var generation: UInt64 = 0

    func store(_ newTracks: [Track]) -> UInt64 {
        self.tracks = newTracks
        self.generation &+= 1
        return self.generation
    }

    func takeIfMatchingGeneration(_ expectedGeneration: UInt64) -> [Track]? {
        guard self.generation == expectedGeneration else { return nil }
        let latest = self.tracks
        self.tracks = nil
        return latest
    }

    func takeLatest() -> [Track]? {
        let latest = self.tracks
        self.tracks = nil
        return latest
    }
}
