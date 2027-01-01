import Foundation
import Observability
import Persistence

/// Decides which freshly discovered episodes to auto-download after a refresh,
/// keeping that policy out of the bare `EpisodeDownloadManager`.
///
/// When a show has `auto_download` enabled, the newest `newestN` episodes that
/// are not already downloaded or played are enqueued. The App layer (ADR-041
/// refresh / scheduler) calls `handleRefresh` with the `RefreshOutcome`.
public struct AutoDownloadCoordinator: Sendable {
    private let podcastRepo: PodcastRepository
    private let episodeRepo: EpisodeRepository
    private let stateRepo: EpisodeStateRepository
    private let manager: EpisodeDownloadManager
    private let newestN: Int
    private let log = AppLogger.make(.podcasts)

    public init(
        podcastRepo: PodcastRepository,
        episodeRepo: EpisodeRepository,
        stateRepo: EpisodeStateRepository,
        manager: EpisodeDownloadManager,
        newestN: Int = 3
    ) {
        self.podcastRepo = podcastRepo
        self.episodeRepo = episodeRepo
        self.stateRepo = stateRepo
        self.manager = manager
        self.newestN = max(0, newestN)
    }

    /// Enqueue the newest qualifying episodes for an auto-download show after a
    /// refresh found new episodes. A no-op when the show is not auto-download or
    /// the refresh added nothing.
    public func handleRefresh(podcastID: Int64, outcome: RefreshOutcome) async {
        guard !outcome.newEpisodeGUIDs.isEmpty, self.newestN > 0 else { return }
        guard await self.isAutoDownloadEnabled(podcastID: podcastID) else { return }

        let episodes: [PodcastEpisode]
        do {
            // Newest first; the manager orders downloads by this list.
            episodes = try await self.episodeRepo.fetchByGUIDs(
                podcastID: podcastID,
                guids: outcome.newEpisodeGUIDs
            )
        } catch {
            self.log.warning(
                "autoDownload.fetchEpisodesFailed",
                ["podcastID": podcastID, "error": String(reflecting: error)]
            )
            return
        }

        var enqueued = 0
        for episode in episodes {
            if enqueued >= self.newestN {
                break
            }
            let state: PodcastEpisodeState?
            do {
                state = try await self.stateRepo.fetch(podcastID: podcastID, guid: episode.guid)
            } catch {
                // A failed read is indistinguishable from "no state row", so the
                // episode is downloaded again even when it is already on disk or
                // already heard (#495).
                self.log.warning("autoDownload.stateReadFailed", [
                    "podcastID": podcastID,
                    "guid": episode.guid,
                    "error": String(reflecting: error),
                ])
                state = nil
            }
            if let state, state.downloadState == .downloaded || state.playState == .played {
                continue // already downloaded or already heard
            }
            do {
                try await self.manager.download(podcastID: podcastID, guid: episode.guid)
                enqueued += 1
            } catch {
                // Already logged with its context by `download`. Nobody asked
                // for this download, so there is nobody to tell; the next
                // refresh tries the episode again.
                continue
            }
        }
        self.log.debug("autoDownload.enqueued", ["podcastID": podcastID, "count": enqueued])
    }

    private func isAutoDownloadEnabled(podcastID: Int64) async -> Bool {
        do {
            return try await self.podcastRepo.fetch(id: podcastID).autoDownload
        } catch {
            self.log.warning(
                "autoDownload.fetchPodcastFailed",
                ["podcastID": podcastID, "error": String(reflecting: error)]
            )
            return false
        }
    }
}
