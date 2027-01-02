import Foundation
import Persistence
import Testing
@testable import UI

// MARK: - Stubs

/// Minimal library seam that supplies one subscribed show for resume tests.
private final class ContinueListeningLibraryStub: PodcastLibraryDataSource, @unchecked Sendable {
    var podcasts: [Podcast] = []

    func subscribedPodcasts() async throws -> [Podcast] {
        self.podcasts
    }

    func episodes(podcastID _: Int64) async throws -> [EpisodeListItem] {
        []
    }

    func episodes(podcastID _: Int64, order _: EpisodeSortOrder) async throws -> [EpisodeListItem] {
        []
    }

    func observeSubscribed() async -> AsyncThrowingStream<[Podcast], Error> {
        AsyncThrowingStream { _ in }
    }

    func observeEpisodes(podcastID _: Int64) async -> AsyncThrowingStream<[EpisodeListItem], Error> {
        AsyncThrowingStream { _ in }
    }

    func observeEpisodes(
        podcastID _: Int64,
        order _: EpisodeSortOrder
    ) async -> AsyncThrowingStream<[EpisodeListItem], Error> {
        AsyncThrowingStream { _ in }
    }

    func episodeCounts() async throws -> [Int64: Int] {
        [:]
    }

    func unplayedCounts() async throws -> [Int64: Int] {
        [:]
    }

    func observeUnplayedCounts() async -> AsyncThrowingStream<[Int64: Int], Error> {
        AsyncThrowingStream { _ in }
    }

    func continueListening() async throws -> [ContinueListeningItem] {
        []
    }

    func observeContinueListening() async -> AsyncThrowingStream<[ContinueListeningItem], Error> {
        AsyncThrowingStream { _ in }
    }

    func observeDownloadedEpisodes() async -> AsyncThrowingStream<[EpisodeListItem], Error> {
        AsyncThrowingStream { _ in }
    }

    func showNotesHTML(podcastID _: Int64, guid _: String) async throws -> String? {
        nil
    }
}

/// Blocks the first play call so a test can activate the same Continue
/// Listening card again while the first request is still awaiting it.
private actor BlockingPodcastPlayActions: PodcastActions {
    private(set) var playCalls = 0
    private var startWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?

    func play(episode _: EpisodeListItem, podcast _: Podcast) async {
        self.playCalls += 1
        guard self.playCalls == 1 else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            self.releaseWaiter = continuation
            self.startWaiter?.resume()
            self.startWaiter = nil
        }
    }

    func waitUntilPlayStarted() async {
        if self.playCalls > 0 { return }
        await withCheckedContinuation { self.startWaiter = $0 }
    }

    func releasePlay() {
        self.releaseWaiter?.resume()
        self.releaseWaiter = nil
    }

    @discardableResult
    func subscribe(
        feedURL _: URL,
        podcastIndexID _: Int?,
        itunesCollectionID _: Int?
    ) async throws -> Int64 {
        1
    }

    func unsubscribe(podcastID _: Int64) async throws {}
    func refresh(podcastID _: Int64) async throws {}
    func refreshAll() async {}
    func setAutoDownload(_: Bool, podcastID _: Int64) async throws {}
    func setPlaybackSpeed(_: Double?, podcastID _: Int64) async throws {}
    func setEpisodeSort(_: String?, podcastID _: Int64) async throws {}
    func setRetentionLimit(_: Int?, podcastID _: Int64) async throws {}
    func enqueue(_: [EpisodeListItem], shows _: [Int64: Podcast], placement _: PodcastQueuePlacement) async {}
    func markPlayed(podcastID _: Int64, guid _: String) async throws {}
    func markUnplayed(podcastID _: Int64, guid _: String) async throws {}
    func markPlayed(podcastID _: Int64, guids _: [String]) async throws {}
    func markUnplayed(podcastID _: Int64, guids _: [String]) async throws {}
    func markAllPlayed(podcastID _: Int64) async throws {}
    func download(podcastID _: Int64, guid _: String) async throws {}
    func removeDownload(podcastID _: Int64, guid _: String) async {}
    func downloadProgress() async -> AsyncStream<UIEpisodeDownloadProgress> {
        AsyncStream { continuation in continuation.finish() }
    }

    func chapters(podcastID _: Int64, guid _: String) async throws -> [UIChapter] {
        []
    }

    func importOPML(
        data _: Data,
        progress _: @escaping @Sendable (Int, Int) -> Void
    ) async throws -> UIOPMLImportSummary {
        UIOPMLImportSummary()
    }

    func exportOPML() async throws -> Data {
        Data()
    }
}

/// Builds a podcast row with a non-nil id for resume tests.
private func continueListeningShow(id: Int64, title: String) -> Podcast {
    var podcast = Podcast(
        feedURL: "https://example.com/feed.xml",
        title: title,
        addedAt: 0
    )
    podcast.id = id
    return podcast
}

/// Builds a Continue Listening card for resume tests.
private func continueListeningItem(podcastID: Int64) -> ContinueListeningItem {
    ContinueListeningItem(
        podcastID: podcastID,
        guid: "episode-1",
        showTitle: "Show",
        episodeTitle: "Episode",
        artworkPath: nil,
        artworkURL: nil,
        playPosition: 12,
        duration: 60,
        lastPlayedAt: 1
    )
}

// MARK: - PodcastsContinueListeningTests

@Suite("Podcasts Continue Listening Resume Tests")
@MainActor
struct PodcastsContinueListeningTests {
    @Test("Repeated Continue Listening activation while loading is ignored")
    func continueListeningDoubleClickIgnored() async {
        let lib = ContinueListeningLibraryStub()
        lib.podcasts = [continueListeningShow(id: 7, title: "Show")]
        let actions = BlockingPodcastPlayActions()
        let vm = PodcastsViewModel(library: lib, actions: actions)
        await vm.loadSubscribed()
        let item = continueListeningItem(podcastID: 7)

        let first = Task { await vm.resume(item) }
        await actions.waitUntilPlayStarted()
        await vm.resume(item)
        let callsWhileLoading = await actions.playCalls
        #expect(callsWhileLoading == 1, "the second click must not start another play request")

        await actions.releasePlay()
        await first.value
        let totalCalls = await actions.playCalls
        #expect(totalCalls == 1)
    }
}
