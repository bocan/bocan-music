import AudioEngine
import Foundation
import Persistence
import Testing
@testable import Playback

// MARK: - Stubs

/// Records every resolver call and returns canned values, so tests can assert
/// the player consulted the seam without decoding real audio.
private actor StubPodcastResolver: PodcastEpisodeResolving {
    let audioURLToReturn: URL
    let resumePositionToReturn: TimeInterval

    private(set) var audioURLCalls: [(feedURL: URL, guid: String)] = []
    private(set) var resumeCalls: [(feedURL: URL, guid: String)] = []
    /// One `persistPosition` call, as the stub received it.
    struct PersistCall {
        let feedURL: URL
        let guid: String
        let position: TimeInterval
        let duration: TimeInterval
    }

    private(set) var persistCalls: [PersistCall] = []
    private(set) var markPlayedCalls: [(feedURL: URL, guid: String)] = []

    init(audioURL: URL, resumePosition: TimeInterval = 0) {
        self.audioURLToReturn = audioURL
        self.resumePositionToReturn = resumePosition
    }

    func audioURL(feedURL: URL, episodeGUID: String) async throws -> URL {
        self.audioURLCalls.append((feedURL, episodeGUID))
        return self.audioURLToReturn
    }

    func resumePosition(feedURL: URL, episodeGUID: String) async -> TimeInterval {
        self.resumeCalls.append((feedURL, episodeGUID))
        return self.resumePositionToReturn
    }

    func persistPosition(
        feedURL: URL,
        episodeGUID: String,
        position: TimeInterval,
        duration: TimeInterval
    ) async {
        self.persistCalls.append(
            PersistCall(feedURL: feedURL, guid: episodeGUID, position: position, duration: duration)
        )
    }

    func markPlayed(feedURL: URL, episodeGUID: String) async {
        self.markPlayedCalls.append((feedURL, episodeGUID))
    }
}

/// Blocks the first `audioURL` lookup so a test can start a newer play while
/// the older request is still inside its resolver await.
private actor BlockingPodcastResolver: PodcastEpisodeResolving {
    let firstGUID: String
    let firstURL: URL
    let secondURL: URL

    private(set) var audioURLCalls: [String] = []
    private(set) var resumeCalls: [String] = []
    private var firstStarted = false
    private var startWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?

    init(firstGUID: String, firstURL: URL, secondURL: URL) {
        self.firstGUID = firstGUID
        self.firstURL = firstURL
        self.secondURL = secondURL
    }

    func audioURL(feedURL _: URL, episodeGUID: String) async throws -> URL {
        self.audioURLCalls.append(episodeGUID)
        if episodeGUID == self.firstGUID {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                self.releaseWaiter = continuation
                self.firstStarted = true
                self.startWaiter?.resume()
                self.startWaiter = nil
            }
        }
        return episodeGUID == self.firstGUID ? self.firstURL : self.secondURL
    }

    func waitForFirstAudioCall() async {
        if self.firstStarted { return }
        await withCheckedContinuation { self.startWaiter = $0 }
    }

    func releaseFirstAudioCall() {
        self.releaseWaiter?.resume()
        self.releaseWaiter = nil
    }

    func resumePosition(feedURL _: URL, episodeGUID: String) async -> TimeInterval {
        self.resumeCalls.append(episodeGUID)
        return 0
    }

    func persistPosition(
        feedURL _: URL,
        episodeGUID _: String,
        position _: TimeInterval,
        duration _: TimeInterval
    ) async {}

    func markPlayed(feedURL _: URL, episodeGUID _: String) async {}
}

/// Captures scrobble dispatch so a test can prove a podcast never scrobbles.
private actor CapturingScrobbleSink: ScrobbleSink {
    private(set) var recordPlayCalls = 0
    private(set) var recordSubsonicCalls = 0

    func recordPlay(trackID _: Int64, playedAt _: Date, durationPlayed _: TimeInterval) async {
        self.recordPlayCalls += 1
    }

    func recordSubsonicPlay(
        context _: SubsonicPlayContext,
        playedAt _: Date,
        durationPlayed _: TimeInterval
    ) async {
        self.recordSubsonicCalls += 1
    }
}

// MARK: - PodcastPlaybackTests

@Suite("QueuePlayer podcast playback")
struct PodcastPlaybackTests {
    private static let feed = URL(string: "https://example.invalid/feed.xml")!
    private static let guid = "episode-guid-1"
    private static let enclosure = URL(string: "https://example.invalid/ep1.mp3")!

    private func makeFormat() -> AudioSourceFormat {
        AudioSourceFormat(
            sampleRate: 44100,
            bitDepth: 16,
            channelCount: 2,
            isInterleaved: false,
            codec: "mp3"
        )
    }

    private func makePodcastItem(
        duration: TimeInterval = 0,
        guid: String = Self.guid,
        title: String = "Episode Title"
    ) -> QueueItem {
        QueueItem(
            trackID: -1,
            bookmark: nil,
            fileURL: "",
            duration: duration,
            sourceFormat: self.makeFormat(),
            title: title,
            artistName: "Show Name",
            playableSource: .podcast(feedURL: Self.feed, episodeGUID: guid)
        )
    }

    private func makeLocalItem() -> QueueItem {
        QueueItem(
            trackID: 1,
            bookmark: nil,
            fileURL: "/tmp/local.flac",
            duration: 100,
            sourceFormat: self.makeFormat()
        )
    }

    private func makePlayer(
        db: Database,
        resolver: StubPodcastResolver?,
        sink: CapturingScrobbleSink? = nil
    ) -> QueuePlayer {
        QueuePlayer(
            engine: AudioEngine(),
            database: db,
            scrobbleSink: sink,
            podcastResolver: resolver
        )
    }

    // MARK: - No resolver

    @Test("A .podcast item with no resolver fails the load cleanly with PlaybackError")
    func noResolverFailsCleanly() async throws {
        let db = try await Database(location: .inMemory)
        let player = self.makePlayer(db: db, resolver: nil)
        await #expect(throws: PlaybackError.self) {
            try await player.play(items: [self.makePodcastItem()])
        }
    }

    // MARK: - Rapid play replacement

    @Test(
        "A newer play request supersedes an older load before resume or Now Playing",
        .enabled(if: DeviceRouter.defaultOutputDevice() != nil)
    )
    func newerPlayRequestSupersedesOlder() async throws {
        let db = try await Database(location: .inMemory)
        let fixtureDirectory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
        let firstURL = fixtureDirectory.appendingPathComponent("gapless-a.flac")
        let secondURL = fixtureDirectory.appendingPathComponent("gapless-b.flac")
        let resolver = BlockingPodcastResolver(
            firstGUID: "episode-a",
            firstURL: firstURL,
            secondURL: secondURL
        )
        let player = QueuePlayer(engine: AudioEngine(), database: db, podcastResolver: resolver)
        await player.waitUntilActivated()
        let firstItem = self.makePodcastItem(guid: "episode-a", title: "A")
        let secondItem = self.makePodcastItem(guid: "episode-b", title: "B")

        let first = Task { try await player.play(items: [firstItem]) }
        await resolver.waitForFirstAudioCall()
        let second = Task { try await player.play(items: [secondItem]) }
        try await Task.sleep(for: .milliseconds(100))
        let callsWhileBlocked = await resolver.audioURLCalls
        #expect(callsWhileBlocked == ["episode-a"], "the second request must wait behind the first")

        await resolver.releaseFirstAudioCall()
        try await first.value
        try await second.value

        let audioCalls = await resolver.audioURLCalls
        let resumeCalls = await resolver.resumeCalls
        let current = await player.queue.currentItem
        #expect(audioCalls == ["episode-a", "episode-b"])
        #expect(resumeCalls == ["episode-b"], "the superseded request must not reach resume or seek")
        #expect(current?.title == "B")
        #expect(await player.lastEmittedState == .playing)
    }

    // MARK: - Resume on load

    @Test("Resume on load consults the resolver and seeks to the returned position")
    func resumeOnLoadConsultsResolver() async throws {
        let db = try await Database(location: .inMemory)
        let stub = StubPodcastResolver(audioURL: Self.enclosure, resumePosition: 42)
        let player = self.makePlayer(db: db, resolver: stub)

        let sought = await player.applyPodcastResumeIfNeeded(for: self.makePodcastItem())

        #expect(sought == 42)
        let calls = await stub.resumeCalls
        #expect(calls.count == 1)
        #expect(calls.first?.feedURL == Self.feed)
        #expect(calls.first?.guid == Self.guid)
    }

    @Test("A resume position of <= 1 does not seek")
    func resumeOfOneOrLessDoesNotSeek() async throws {
        let db = try await Database(location: .inMemory)
        for resume in [TimeInterval(0), 1] {
            let stub = StubPodcastResolver(audioURL: Self.enclosure, resumePosition: resume)
            let player = self.makePlayer(db: db, resolver: stub)
            let sought = await player.applyPodcastResumeIfNeeded(for: self.makePodcastItem())
            #expect(sought == nil, "resume \(resume) should not seek")
        }
    }

    @Test("Resume is a no-op for a non-podcast item (resolver not consulted)")
    func resumeIgnoresNonPodcast() async throws {
        let db = try await Database(location: .inMemory)
        let stub = StubPodcastResolver(audioURL: Self.enclosure, resumePosition: 42)
        let player = self.makePlayer(db: db, resolver: stub)

        let sought = await player.applyPodcastResumeIfNeeded(for: self.makeLocalItem())

        #expect(sought == nil)
        let calls = await stub.resumeCalls
        #expect(calls.isEmpty)
    }

    // MARK: - Position write-back

    @Test("persistPodcastPositionIfNeeded writes back when the current item is a podcast")
    func writeBackForPodcast() async throws {
        let db = try await Database(location: .inMemory)
        let stub = StubPodcastResolver(audioURL: Self.enclosure)
        let player = self.makePlayer(db: db, resolver: stub)
        await player.queue.replace(with: [self.makePodcastItem()], startAt: 0)

        await player.persistPodcastPositionIfNeeded()

        let calls = await stub.persistCalls
        #expect(calls.count == 1)
        #expect(calls.first?.feedURL == Self.feed)
        #expect(calls.first?.guid == Self.guid)
    }

    @Test("persistPodcastPositionIfNeeded is a no-op for a non-podcast current item")
    func writeBackSkipsNonPodcast() async throws {
        let db = try await Database(location: .inMemory)
        let stub = StubPodcastResolver(audioURL: Self.enclosure)
        let player = self.makePlayer(db: db, resolver: stub)
        await player.queue.replace(with: [self.makeLocalItem()], startAt: 0)

        await player.persistPodcastPositionIfNeeded()

        let calls = await stub.persistCalls
        #expect(calls.isEmpty)
    }

    @Test("pause() persists a podcast position once")
    func pausePersistsPodcast() async throws {
        let db = try await Database(location: .inMemory)
        let stub = StubPodcastResolver(audioURL: Self.enclosure)
        let player = self.makePlayer(db: db, resolver: stub)
        await player.queue.replace(with: [self.makePodcastItem()], startAt: 0)

        await player.pause()

        let calls = await stub.persistCalls
        #expect(calls.count == 1)
    }

    @Test("stop() persists a podcast position once")
    func stopPersistsPodcast() async throws {
        let db = try await Database(location: .inMemory)
        let stub = StubPodcastResolver(audioURL: Self.enclosure)
        let player = self.makePlayer(db: db, resolver: stub)
        await player.queue.replace(with: [self.makePodcastItem()], startAt: 0)

        await player.stop()

        let calls = await stub.persistCalls
        #expect(calls.count == 1)
    }

    @Test("savePositionForSuspend persists a podcast position even when idle")
    func suspendPersistsPodcast() async throws {
        let db = try await Database(location: .inMemory)
        let stub = StubPodcastResolver(audioURL: Self.enclosure)
        let player = self.makePlayer(db: db, resolver: stub)
        await player.queue.replace(with: [self.makePodcastItem()], startAt: 0)

        await player.savePositionForSuspend()

        let calls = await stub.persistCalls
        #expect(calls.count == 1)
    }

    @Test("pause() does not persist for a non-podcast current item")
    func pauseSkipsNonPodcast() async throws {
        let db = try await Database(location: .inMemory)
        let stub = StubPodcastResolver(audioURL: Self.enclosure)
        let player = self.makePlayer(db: db, resolver: stub)
        await player.queue.replace(with: [self.makeLocalItem()], startAt: 0)

        await player.pause()

        let calls = await stub.persistCalls
        #expect(calls.isEmpty)
    }

    // MARK: - Mark played

    @Test("A podcast item reaching end is marked played exactly once")
    func markPlayedOnEnd() async throws {
        let db = try await Database(location: .inMemory)
        let stub = StubPodcastResolver(audioURL: Self.enclosure)
        let player = self.makePlayer(db: db, resolver: stub)
        await player.queue.replace(with: [self.makePodcastItem()], startAt: 0)

        await player.handleTrackEnded()

        let calls = await stub.markPlayedCalls
        #expect(calls.count == 1)
        #expect(calls.first?.guid == Self.guid)
    }

    @Test("A non-podcast item reaching end does not call markPlayed")
    func markPlayedSkipsNonPodcast() async throws {
        let db = try await Database(location: .inMemory)
        let stub = StubPodcastResolver(audioURL: Self.enclosure)
        let player = self.makePlayer(db: db, resolver: stub)
        await player.queue.replace(with: [self.makeLocalItem()], startAt: 0)

        await player.handleTrackEnded()

        let calls = await stub.markPlayedCalls
        #expect(calls.isEmpty)
    }

    // MARK: - Scrobble skip

    @Test("A completed podcast item is marked played but never scrobbles")
    func podcastDoesNotScrobble() async throws {
        let db = try await Database(location: .inMemory)
        let stub = StubPodcastResolver(audioURL: Self.enclosure)
        let sink = CapturingScrobbleSink()
        let player = self.makePlayer(db: db, resolver: stub, sink: sink)
        await player.queue.replace(with: [self.makePodcastItem()], startAt: 0)

        await player.handleTrackEnded()

        let markPlayed = await stub.markPlayedCalls
        #expect(markPlayed.count == 1, "podcast end should mark played")
        let scrobbles = await sink.recordPlayCalls
        let subsonicScrobbles = await sink.recordSubsonicCalls
        #expect(scrobbles == 0, "podcasts must never scrobble to Last.fm / ListenBrainz")
        #expect(subsonicScrobbles == 0)
    }
}
