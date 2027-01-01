import Foundation
import Library
import Persistence

/// The one profile-membership walk: which track ids the sync profile selects.
///
/// This logic used to live twice, flagged "keep in sync", in ManifestBuilder
/// and FileServing; the transcode coordinator (ADR-088) is the third
/// consumer, so it lives here now, exactly once.
struct ProfileMembership {
    private let playlistRepository: PlaylistRepository
    private let smartService: SmartPlaylistService

    init(playlistRepository: PlaylistRepository, smartService: SmartPlaylistService) {
        self.playlistRepository = playlistRepository
        self.smartService = smartService
    }

    /// The selected track ids, or `nil` for `.everything` so callers can
    /// short-circuit without materializing the whole library. Pass
    /// `playlists` and `manualTrackIDsByPlaylist` when the caller already
    /// fetched them (the manifest build).
    func selectedTrackIDs(
        profile: SyncProfile,
        playlists: [Playlist]? = nil,
        manualTrackIDsByPlaylist: [Int64: [Int64]]? = nil
    ) async throws -> Set<Int64>? {
        switch profile {
        case .everything:
            return nil

        case let .selected(playlistIds, _):
            let all: [Playlist] = if let playlists {
                playlists
            } else {
                try await self.playlistRepository.fetchAll()
            }
            var byID: [Int64: Playlist] = [:]
            byID.reserveCapacity(all.count)
            var childrenByParent: [Int64: [Int64]] = [:]
            for playlist in all {
                guard let id = playlist.id else { continue }
                byID[id] = playlist
                if let parentID = playlist.parentID {
                    childrenByParent[parentID, default: []].append(id)
                }
            }
            var ids: Set<Int64> = []
            for playlistId in playlistIds {
                try await self.gather(
                    playlistId,
                    byID: byID,
                    childrenByParent: childrenByParent,
                    manualTrackIDsByPlaylist: manualTrackIDsByPlaylist,
                    into: &ids
                )
            }
            return ids
        }
    }

    private func gather(
        _ playlistId: Int64,
        byID: [Int64: Playlist],
        childrenByParent: [Int64: [Int64]],
        manualTrackIDsByPlaylist: [Int64: [Int64]]?,
        into ids: inout Set<Int64>
    ) async throws {
        guard let playlist = byID[playlistId] else { return }
        switch playlist.kind {
        case .manual:
            if let manualTrackIDsByPlaylist {
                ids.formUnion(manualTrackIDsByPlaylist[playlistId] ?? [])
            } else {
                try await ids.formUnion(self.playlistRepository.fetchTrackIDs(playlistID: playlistId))
            }

        case .smart:
            try await ids.formUnion(self.smartService.tracks(for: playlistId).compactMap(\.id))

        case .folder:
            for childId in childrenByParent[playlistId] ?? [] {
                try await self.gather(
                    childId,
                    byID: byID,
                    childrenByParent: childrenByParent,
                    manualTrackIDsByPlaylist: manualTrackIDsByPlaylist,
                    into: &ids
                )
            }
        }
    }
}
