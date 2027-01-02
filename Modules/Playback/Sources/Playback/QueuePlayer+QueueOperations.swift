import AudioEngine
import Foundation
import Observability
import Persistence

// MARK: - QueuePlayer + Queue operations

/// The queue commands: replace and play, append, skip, and the queue's modes.
public extension QueuePlayer {
    // MARK: - Queue operations

    /// Replace the queue with `trackIDs` and begin playing at `index`.
    func play(trackIDs: [Int64], startingAt index: Int = 0) async throws {
        try await self.withPlayRequest { token in
            let items = try await self.buildItems(for: trackIDs)
            try self.requireCurrentPlayRequest(token)
            await self.gaplessScheduler.reset()
            try self.requireCurrentPlayRequest(token)
            await self.queue.replace(with: items, startAt: index)
            try self.requireCurrentPlayRequest(token)
            // Load then play directly. Do NOT call self.play() here because that method
            // contains an extra loadCurrentItem() guard for the "press Play on idle engine"
            // path, which would cause a redundant double-load of the same URL.
            try await self.loadCurrentItem(requestToken: token)
            try self.requireCurrentPlayRequest(token)
            try await self.engine.play()
            try self.requireCurrentPlayRequest(token)
            await self.nowPlayingCentre?.setPlaying(true)
        }
    }

    /// Replace the queue with pre-built `items` and begin playing at `index`.
    ///
    /// Prefer this over `play(trackIDs:)` when the caller already has the `Track`
    /// objects in memory (e.g. the current browse view).  Avoids the per-track DB
    /// round-trips inside `buildItems(for:)`, which become the dominant latency
    /// when queueing a large library (~32 queries/track, seconds for 10k+ tracks).
    ///
    /// Pass `shuffle: true` to pre-shuffle the items with a fresh seed before
    /// loading them into the queue.  This ensures the **first** track played is
    /// already a randomly-selected one — not the original `items[0]`.  The queue
    /// shuffle flag is also set so that auto-advance continues in shuffle order.
    func play(items: [QueueItem], startingAt index: Int = 0, shuffle: Bool = false) async throws {
        guard !items.isEmpty else { throw PlaybackError.queueEmpty }
        try await self.withPlayRequest { token in
            await self.gaplessScheduler.reset()
            try self.requireCurrentPlayRequest(token)
            let clampedIndex = items.indices.contains(index) ? index : 0
            await self.queue.replace(with: items, startAt: clampedIndex)
            try self.requireCurrentPlayRequest(token)
            if shuffle {
                // Single shuffle in place: pins `items[clampedIndex]` at index 0,
                // excludes `excludedFromShuffle`, and preserves original `sourceOrder`
                // (eliminating the previous double-shuffle and ~54 MB transient spike).
                await self.queue.setShuffle(true)
                try self.requireCurrentPlayRequest(token)
            }
            try await self.loadCurrentItem(requestToken: token)
            try self.requireCurrentPlayRequest(token)
            try await self.engine.play()
            try self.requireCurrentPlayRequest(token)
            await self.nowPlayingCentre?.setPlaying(true)
        }
    }

    /// Insert `trackIDs` immediately after the current item.
    func playNext(_ trackIDs: [Int64]) async throws {
        let items = try await buildItems(for: trackIDs)
        await queue.appendNext(items)
    }

    /// Insert already-built items (e.g. podcast episodes) immediately after the
    /// current item, in order (#651).
    func playNext(items: [QueueItem]) async {
        guard !items.isEmpty else { return }
        await self.queue.appendNext(items)
    }

    /// Jump to and start playing the queue item at `index` in the existing queue.
    /// No-op when the index is out of range.  Preserves shuffle / repeat state —
    /// only the current cursor moves.  Used by the "Play From Here" Up Next
    /// context-menu action so users can resume from any point in the queue
    /// without rebuilding it.
    func playAt(index: Int) async throws {
        try await self.withPlayRequest { token in
            let snapshot = await self.queue.items
            try self.requireCurrentPlayRequest(token)
            guard snapshot.indices.contains(index) else { return }
            await self.gaplessScheduler.reset()
            try self.requireCurrentPlayRequest(token)
            let elapsed = await self.engine.currentTime
            try self.requireCurrentPlayRequest(token)
            await self.historyRecorder.trackSkipped(elapsed: elapsed)
            try self.requireCurrentPlayRequest(token)
            await self.queue.replace(with: snapshot, startAt: index)
            try self.requireCurrentPlayRequest(token)
            try await self.loadCurrentItem(requestToken: token)
            try self.requireCurrentPlayRequest(token)
            try await self.engine.play()
            try self.requireCurrentPlayRequest(token)
            await self.nowPlayingCentre?.setPlaying(true)
        }
    }

    /// Append `trackIDs` to the end of the queue.
    func addToQueue(_ trackIDs: [Int64]) async throws {
        let items = try await buildItems(for: trackIDs)
        await queue.append(items)
    }

    /// Append already-built items (e.g. streamed Subsonic songs) to the end of
    /// the queue. Used by drag-and-drop of `.subsonic` sources into Up Next (#332).
    func addToQueue(items: [QueueItem]) async {
        guard !items.isEmpty else { return }
        await self.queue.append(items)
    }

    /// Replace the queue with all tracks from `albumID` and start playing.
    /// Pass `shuffle: true` to shuffle before playback begins.
    func playAlbum(_ albumID: Int64, shuffle: Bool = false) async throws {
        try await self.withPlayRequest { token in
            let tracks = try await self.trackRepo.fetchAll(albumID: albumID)
            try self.requireCurrentPlayRequest(token)
            guard !tracks.isEmpty else {
                throw PlaybackError.queueEmpty
            }
            let ids = tracks.compactMap(\.id)
            let items = try await self.buildItems(for: ids)
            try self.requireCurrentPlayRequest(token)
            try await self.replaceAndPlay(items: items, shuffle: shuffle, requestToken: token)
        }
    }

    /// Replace the queue with all tracks by `artistID` and start playing.
    /// Pass `shuffle: true` to shuffle before playback begins.
    func playArtist(_ artistID: Int64, shuffle: Bool = false) async throws {
        try await self.withPlayRequest { token in
            let tracks = try await self.trackRepo.fetchAll(artistID: artistID)
            try self.requireCurrentPlayRequest(token)
            guard !tracks.isEmpty else {
                throw PlaybackError.queueEmpty
            }
            let ids = tracks.compactMap(\.id)
            let items = try await self.buildItems(for: ids)
            try self.requireCurrentPlayRequest(token)
            try await self.replaceAndPlay(items: items, shuffle: shuffle, requestToken: token)
        }
    }

    /// Replace the queue with `items`, choosing a random eligible first track
    /// when shuffling. A single `setShuffle(true)` then shuffles the rest and
    /// preserves `items` as the unshuffled source order.
    private func replaceAndPlay(
        items: [QueueItem],
        shuffle: Bool,
        requestToken: UInt64
    ) async throws {
        let startIndex = shuffle ? self.randomShuffleStartIndex(in: items) : 0
        await self.gaplessScheduler.reset()
        try self.requireCurrentPlayRequest(requestToken)
        await self.queue.replace(with: items, startAt: startIndex)
        try self.requireCurrentPlayRequest(requestToken)
        if shuffle {
            await self.queue.setShuffle(true)
            try self.requireCurrentPlayRequest(requestToken)
        }
        try await self.loadCurrentItem(requestToken: requestToken)
        try self.requireCurrentPlayRequest(requestToken)
        try await self.engine.play()
        try self.requireCurrentPlayRequest(requestToken)
        await self.nowPlayingCentre?.setPlaying(true)
    }

    private func randomShuffleStartIndex(in items: [QueueItem]) -> Int {
        let eligible = items.indices.filter { !items[$0].excludedFromShuffle }
        let pool = eligible.isEmpty ? Array(items.indices) : eligible
        return pool.randomElement() ?? 0
    }

    /// Advance to the next item — or, when the current track carries CUE
    /// markers (ADR-087), jump to the next marker first; past the last one
    /// the queue advances as always.
    func next() async throws {
        try await self.withPlayRequest { token in
            if !self.currentMarkers.isEmpty {
                let elapsed = await self.engine.currentTime
                try self.requireCurrentPlayRequest(token)
                if let target = MarkerNavigation.nextTarget(markers: self.currentMarkers, elapsed: elapsed) {
                    try await self.seek(to: target)
                    return
                }
            }
            await self.gaplessScheduler.reset()
            try self.requireCurrentPlayRequest(token)
            let elapsed = await self.engine.currentTime
            try self.requireCurrentPlayRequest(token)
            await self.historyRecorder.trackSkipped(elapsed: elapsed)
            try self.requireCurrentPlayRequest(token)

            // Use advanceManual so repeat-one is treated as repeat-all for user skips.
            // Repeat-one should only govern automatic end-of-track advance.
            guard let next = await self.queue.advanceManual() else {
                try self.requireCurrentPlayRequest(token)
                await self.stop()
                return
            }
            try self.requireCurrentPlayRequest(token)
            try await self.loadAndPlay(item: next, requestToken: token)
        }
    }

    /// Go back to the previous item (or start of current if < 3 s in). With
    /// CUE markers (ADR-087) the same restart threshold applies at marker
    /// granularity: restart the current marker when past it, jump to the
    /// previous marker otherwise; a track that has only just started still
    /// retreats to the previous queue item.
    func previous() async throws {
        try await self.withPlayRequest { token in
            let elapsed = await self.engine.currentTime
            try self.requireCurrentPlayRequest(token)
            switch MarkerNavigation.previousAction(markers: self.currentMarkers, elapsed: elapsed) {
            case let .seek(target):
                try await self.seek(to: target)

            case .retreat:
                await self.gaplessScheduler.reset()
                try self.requireCurrentPlayRequest(token)
                await self.historyRecorder.trackSkipped(elapsed: elapsed)
                try self.requireCurrentPlayRequest(token)
                guard let prev = await self.queue.retreat() else { return }
                try self.requireCurrentPlayRequest(token)
                try await self.loadAndPlay(item: prev, requestToken: token)
            }
        }
    }

    /// Toggle shuffle on/off.
    func setShuffle(_ on: Bool, strategy: (any ShuffleStrategy)? = nil) async {
        await self.queue.setShuffle(on)
    }

    /// Set the playback volume [0–1], forwarded to the audio engine.
    func setVolume(_ volume: Float) async {
        await self.engine.setVolume(volume)
    }

    /// Set pitch-preserving playback rate (0.5×–2.0×). Clamped by the DSP chain.
    func setRate(_ rate: Float) async {
        await self.engine.setRate(rate)
    }

    /// Change the repeat mode.
    func setRepeat(_ mode: RepeatMode) async {
        await self.queue.setRepeatMode(mode)
    }

    /// Enable or disable stop-after-current.
    ///
    /// When enabled, playback halts at the end of the current track, the flag
    /// auto-resets, and the queue position is preserved. If repeat-one is also
    /// active, stop-after-current wins.
    func setStopAfterCurrent(_ enabled: Bool) async {
        await self.queue.setStopAfterCurrent(enabled)
    }

    /// Update the crossfade configuration forwarded from `DSPViewModel`.
    ///
    /// When `config.durationSeconds > 0`, the next track fades in while the
    /// current one fades out, at every boundary between two local files.
    /// Same-album boundaries remain sample-accurate gapless when
    /// `config.albumGapless` is true (the default).
    func setCrossfadeConfig(_ config: CrossfadeScheduler.Config) async {
        await self.crossfadeScheduler.setConfig(config)
        self.log.debug("queueplayer.crossfade.config", [
            "durationSeconds": config.durationSeconds,
            "albumGapless": config.albumGapless,
        ])
    }

    /// The crossfade configuration in effect: the last one set, or crossfade
    /// off when none was.
    func crossfadeConfig() async -> CrossfadeScheduler.Config {
        await self.crossfadeScheduler.config
    }

    // MARK: Item building

    private func buildItems(for trackIDs: [Int64]) async throws -> [QueueItem] {
        // Fetch all artist names once up front rather than per-track. For a
        // 16k-track queue this collapses ~16,000 DB round-trips into one, which
        // is the difference between a sub-second replace and a multi-second stall.
        // An empty map builds the whole queue with blank artist names, which
        // reads as a library whose tags are missing (#494).
        var artists: [Artist] = []
        do {
            artists = try await self.artistRepo.fetchAll()
        } catch {
            self.log.warning("queueplayer.buildItems.artistsUnavailable", [
                "error": String(reflecting: error),
            ])
        }
        var artistNames: [Int64: String] = [:]
        artistNames.reserveCapacity(artists.count)
        for artist in artists {
            if let aid = artist.id {
                artistNames[aid] = artist.name
            }
        }
        let fetchedTracks = try await trackRepo.fetchByIDs(trackIDs)
        var tracksByID: [Int64: Track] = [:]
        tracksByID.reserveCapacity(fetchedTracks.count)
        for track in fetchedTracks {
            if let id = track.id {
                tracksByID[id] = track
            }
        }

        var items: [QueueItem] = []
        items.reserveCapacity(trackIDs.count)
        for id in trackIDs {
            guard let track = tracksByID[id] else {
                throw PersistenceError.notFound(entity: "Track", id: id)
            }
            let name = track.artistID.flatMap { artistNames[$0] }
            items.append(QueueItem.make(from: track, artistName: name))
        }
        return items
    }
}
