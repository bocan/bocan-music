import AudioEngine
import Crypto
import Foundation
import Library
import Observability
import Persistence
import Podcasts

/// Builds the Phone Sync manifest (sync-protocol.md section 7) from the library.
///
/// The Mac schema does not match the wire shape one-to-one; this builder owns the
/// impedance handling documented in ADR-065:
/// - `relPath` is derived from `tracks.file_url` relative to a library root (there
///   is no stored relative path and no root foreign key; roots are matched by
///   path prefix);
/// - the wire `clip` field is never emitted: the virtual-track CUE design was
///   superseded by in-track markers (ADR-087) and its columns dropped (M044);
/// - a track with no `content_hash` cannot be served and is excluded;
/// - `lyricsHash` is computed from the assembled lyrics document (there is no
///   stored hash);
/// - artist/album names are resolved from their id tables;
/// - ReplayGain is emitted only when a track gain is present.
///
/// Podcasts are added in ADR-065C.
public struct ManifestBuilder: Sendable {
    private let trackRepository: TrackRepository
    private let albumRepository: AlbumRepository
    private let playlistRepository: PlaylistRepository
    private let rootRepository: LibraryRootRepository
    private let podcastRepository: PodcastRepository
    private let episodeRepository: EpisodeRepository
    private let episodeStateRepository: EpisodeStateRepository
    private let chaptersRepository: ChaptersRepository
    private let lyricsRepository: LyricsRepository
    private let smartService: SmartPlaylistService
    private let downloadStore: DownloadStore
    private let transcodeLedger: SyncTranscodeRepository
    let log = AppLogger.make(.sync)

    /// - Parameter downloadRoot: overrides the podcast Downloads directory (tests
    ///   only); production uses the default Application Support location.
    public init(database: Database, downloadRoot: URL? = nil) {
        self.trackRepository = TrackRepository(database: database)
        self.albumRepository = AlbumRepository(database: database)
        self.playlistRepository = PlaylistRepository(database: database)
        self.rootRepository = LibraryRootRepository(database: database)
        self.podcastRepository = PodcastRepository(database: database)
        self.episodeRepository = EpisodeRepository(database: database)
        self.episodeStateRepository = EpisodeStateRepository(database: database)
        self.chaptersRepository = ChaptersRepository(database: database)
        self.lyricsRepository = LyricsRepository(database: database)
        self.smartService = SmartPlaylistService(database: database)
        self.downloadStore = DownloadStore(root: downloadRoot)
        self.transcodeLedger = SyncTranscodeRepository(database: database)
    }

    func build(
        profile: SyncProfile,
        serverId: String,
        serverName: String,
        generation: Int,
        generatedAt: Date,
        transcode: TranscodeSettings = .original
    ) async throws -> Manifest {
        let allTracks = try await self.trackRepository.fetchAllIncludingDisabledForList()
        let albumTitle = try await self.albumRepository.fetchTitleAndCoverArtMap().titles
        let artistName = try await self.albumRepository.fetchArtistNameMap()
        let playlists = try await self.playlistRepository.fetchAll()
        let roots = try await self.rootRepository.fetchAll()
        let manualTrackIDsByPlaylist = try await self.loadManualTrackIDs(playlists: playlists)
        let profileTrackIds = try await self.inProfileTrackIds(
            profile: profile,
            allTracks: allTracks,
            playlists: playlists,
            manualTrackIDsByPlaylist: manualTrackIDsByPlaylist
        )
        let ledgerRows = try await self.loadTranscodeLedger(preset: transcode.preset)
        let preparedRoots = roots.map(PreparedRoot.init)
        let builtTracks = self.buildTracksWithPaths(
            allTracks: allTracks,
            profileTrackIds: profileTrackIds,
            lookups: TrackLookups(roots: roots, artistName: artistName, albumTitle: albumTitle),
            preparedRoots: preparedRoots,
            transcode: TranscodeContext(preset: transcode.preset, ledger: ledgerRows)
        )
        var manifestTracks = builtTracks.tracks
        try await self.attachLyricsHashes(
            in: &manifestTracks,
            filePaths: builtTracks.filePaths,
            preparedRoots: preparedRoots
        )
        let includedIds = Set(manifestTracks.map(\.id))
        let manifestPlaylists = try await self.buildPlaylists(
            playlists: playlists,
            includedTrackIds: includedIds,
            manualTrackIDsByPlaylist: manualTrackIDsByPlaylist
        )
        let podcasts = try await self.buildPodcasts(profile: profile)
        return Manifest(
            protocolVersion: 1,
            serverId: serverId,
            serverName: serverName,
            generation: generation,
            generatedAt: Self.iso8601String(generatedAt),
            tracks: manifestTracks,
            playlists: manifestPlaylists,
            podcasts: podcasts.shows,
            episodes: podcasts.episodes
        )
    }

    private func loadManualTrackIDs(playlists: [Playlist]) async throws -> [Int64: [Int64]] {
        guard playlists.contains(where: { $0.kind == .manual }) else { return [:] }
        return try await self.playlistRepository.fetchAllTrackIDsByPlaylist()
    }

    private func loadTranscodeLedger(preset: TranscodePreset?) async throws -> [Int64: SyncTranscode] {
        guard let preset else { return [:] }
        let validRows = try await self.transcodeLedger.allValid(preset: preset.rawValue)
        var ledgerRows: [Int64: SyncTranscode] = [:]
        ledgerRows.reserveCapacity(validRows.count)
        for row in validRows {
            ledgerRows[row.trackID] = row
        }
        return ledgerRows
    }

    private func attachLyricsHashes(
        in manifestTracks: inout [ManifestTrack],
        filePaths: [String],
        preparedRoots: [PreparedRoot]
    ) async throws {
        // Bulk-load all lyrics in one query instead of an N+1 per-track loop.
        let allLyrics = try await self.lyricsRepository.fetchAll()
        var lyricsByTrackID: [Int64: Lyrics] = [:]
        lyricsByTrackID.reserveCapacity(allLyrics.count)
        for row in allLyrics {
            lyricsByTrackID[row.trackID] = row
        }
        let priority = LyricsSourcePriority(
            rawValue: UserDefaults.standard.string(forKey: "lyrics.sourcePriority") ?? ""
        ) ?? .preferSynced
        Self.populateLyricsHashes(
            in: &manifestTracks,
            filePaths: filePaths,
            lyricsByTrackID: lyricsByTrackID,
            priority: priority,
            preparedRoots: preparedRoots,
            log: self.log
        )
    }

    // MARK: - Podcasts

    private func buildPodcasts(profile: SyncProfile) async throws -> (shows: [ManifestPodcast], episodes: [ManifestEpisode]) {
        guard profile.includesPodcasts else { return ([], []) }

        let downloaded = try await self.episodeStateRepository.fetchByDownloadState([.downloaded])
        let statesByPodcast = Dictionary(grouping: downloaded, by: \.podcastID)
        guard !statesByPodcast.isEmpty else { return ([], []) }

        var shows: [ManifestPodcast] = []
        var episodes: [ManifestEpisode] = []
        episodes.reserveCapacity(downloaded.count)

        for podcast in try await self.podcastRepository.fetchAllSubscribed() {
            guard let podcastId = podcast.id, let states = statesByPodcast[podcastId] else { continue }
            let added = try await self.appendPodcastEpisodes(
                for: podcast,
                podcastId: podcastId,
                states: states,
                into: &episodes
            )
            if added {
                shows.append(ManifestPodcast(
                    id: podcastId,
                    title: podcast.title,
                    author: podcast.author,
                    descriptionHtml: podcast.description,
                    artworkHash: Self.servableArtworkHash(podcast),
                    playbackSpeed: podcast.playbackSpeed
                ))
            }
        }

        return (shows.sorted { $0.id < $1.id }, episodes.sorted { $0.id < $1.id })
    }

    private func appendPodcastEpisodes(
        for _: Podcast,
        podcastId: Int64,
        states: [PodcastEpisodeState],
        into episodes: inout [ManifestEpisode]
    ) async throws -> Bool {
        let fetchedEpisodes = try await self.episodeRepository.fetchForPodcast(podcastID: podcastId)
        var contentByGUID: [String: PodcastEpisode] = [:]
        contentByGUID.reserveCapacity(fetchedEpisodes.count)
        for episode in fetchedEpisodes where contentByGUID[episode.guid] == nil {
            contentByGUID[episode.guid] = episode
        }
        // `hasChapters` promises that `/v1/chapters` has a document to serve (#608).
        let withChapters = try await self.chaptersRepository.guidsWithCurrentChapters(podcastID: podcastId)

        var addedAny = false
        for state in states {
            guard let content = contentByGUID[state.guid],
                  let episode = self.makeEpisode(
                      content: content,
                      state: state,
                      podcastId: podcastId,
                      hasChapters: withChapters.contains(state.guid)
                  ) else { continue }
            episodes.append(episode)
            addedAny = true
        }
        return addedAny
    }

    private func makeEpisode(
        content: PodcastEpisode,
        state: PodcastEpisodeState,
        podcastId: Int64,
        hasChapters: Bool
    ) -> ManifestEpisode? {
        let idHash = Self.sha256HexPrefix32(content.guid)
        let ext = Self.audioExtension(forMIME: content.audioMIME)
        let fileName = "\(idHash).\(ext)"
        let sha256: String
        let size: Int64
        if let stored = state.contentHash {
            sha256 = stored
            if let storedBytes = state.downloadBytes {
                size = storedBytes
            } else {
                let fileURL = self.downloadStore.fileURL(podcastID: podcastId, guid: content.guid, mime: content.audioMIME)
                size = Int64((try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        } else {
            // Legacy fallback for episodes downloaded before M032 added content_hash.
            let fileURL = self.downloadStore.fileURL(podcastID: podcastId, guid: content.guid, mime: content.audioMIME)
            guard let computed = self.hashFile(fileURL) else { return nil }
            sha256 = computed
            size = state.downloadBytes ?? Int64((try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return ManifestEpisode(
            id: idHash,
            podcastId: podcastId,
            guid: content.guid,
            title: content.title,
            publishedAt: content.publishedAt.map { Self.iso8601String(Date(timeIntervalSince1970: $0)) },
            durationMs: content.duration.map { Int(($0 * 1000).rounded()) },
            descriptionHtml: content.descriptionHTML,
            relPath: "Podcasts/\(podcastId)/\(fileName)",
            size: size,
            sha256: sha256,
            hasChapters: hasChapters,
            playPositionMs: Int((state.playPosition * 1000).rounded()),
            playState: state.playState.rawValue
        )
    }

    /// The stored artwork hash (M033), only when its bytes are actually servable.
    private static func servableArtworkHash(_ podcast: Podcast) -> String? {
        guard let hash = podcast.artworkHash, let path = podcast.artworkPath,
              FileManager.default.fileExists(atPath: path) else { return nil }
        return hash
    }

    /// Streams a file through SHA-256 without loading it whole into memory (#485).
    private func hashFile(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        do {
            while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
                hasher.update(data: chunk)
            }
        } catch {
            self.log.warning("manifest.hashFile.readFailed", [
                "file": url.lastPathComponent,
                "error": String(reflecting: error),
            ])
            return nil
        }
        return Self.hexString(hasher.finalize())
    }

    // MARK: - Playlists

    private func buildPlaylists(
        playlists: [Playlist],
        includedTrackIds: Set<Int64>,
        manualTrackIDsByPlaylist: [Int64: [Int64]]
    ) async throws -> [ManifestPlaylist] {
        var result: [ManifestPlaylist] = []
        result.reserveCapacity(playlists.count)
        for playlist in playlists {
            guard let id = playlist.id else { continue }
            let trackIds: [Int64] = switch playlist.kind {
            case .folder:
                []

            case .manual:
                (manualTrackIDsByPlaylist[id] ?? []).filter { includedTrackIds.contains($0) }

            case .smart:
                try await self.smartService.tracks(for: id)
                    .compactMap(\.id)
                    .filter { includedTrackIds.contains($0) }
            }
            result.append(ManifestPlaylist(
                id: id,
                name: playlist.name,
                kind: playlist.kind.rawValue,
                parentId: playlist.parentID,
                sortOrder: playlist.sortOrder,
                accentColor: playlist.accentColor,
                artworkHash: nil,
                trackIds: trackIds
            ))
        }
        return result
    }

    // MARK: - Profile

    private func inProfileTrackIds(
        profile: SyncProfile,
        allTracks: [Track],
        playlists: [Playlist],
        manualTrackIDsByPlaylist: [Int64: [Int64]]? = nil
    ) async throws -> Set<Int64> {
        let membership = ProfileMembership(
            playlistRepository: self.playlistRepository,
            smartService: self.smartService
        )
        return try await membership.selectedTrackIDs(
            profile: profile,
            playlists: playlists,
            manualTrackIDsByPlaylist: manualTrackIDsByPlaylist
        ) ?? Set(allTracks.compactMap(\.id))
    }
}

// MARK: - Size estimate

/// Size and transcode-progress figures for the sync settings pane.
public extension ManifestBuilder {
    /// The on-disk cost of a sync profile, for the Settings size estimate.
    struct SizeEstimate: Sendable, Equatable {
        public let bytes: Int64
        public let trackCount: Int
        public let episodeCount: Int
    }

    /// The estimate for `profile` at Original quality.
    func sizeEstimate(for profile: SyncProfile) async throws -> SizeEstimate {
        try await self.sizeEstimates(for: profile)[nil] ?? SizeEstimate(bytes: 0, trackCount: 0, episodeCount: 0)
    }

    /// Per-rung estimates for the settings quality picker (ADR-088).
    func sizeEstimates(for profile: SyncProfile) async throws -> [TranscodePreset?: SizeEstimate] {
        let candidates = try await self.estimateCandidates(profile: profile)
        let episodes = try await self.episodeEstimate(profile: profile)

        var estimates: [TranscodePreset?: SizeEstimate] = [:]
        let originalBytes = candidates.reduce(Int64(0)) { $0 + $1.fileSize }
        estimates[nil] = SizeEstimate(
            bytes: originalBytes + episodes.bytes,
            trackCount: candidates.count,
            episodeCount: episodes.count
        )
        for preset in TranscodePreset.allCases {
            let bytes = candidates.reduce(Int64(0)) { sum, track in
                if TranscodeCoordinator.needsTranscode(track, preset: preset) {
                    sum + Int64(track.duration * Double(preset.targetKbps) * 125.0)
                } else {
                    sum + track.fileSize
                }
            }
            estimates[preset] = SizeEstimate(
                bytes: bytes + episodes.bytes,
                trackCount: candidates.count,
                episodeCount: episodes.count
            )
        }
        return estimates
    }

    /// The figures behind the settings preparing-progress row.
    struct TranscodeProgress: Sendable, Equatable {
        /// The targets that have a valid ledger row.
        public let prepared: Int
        /// The selection's transcodable-track count.
        public let total: Int
        /// The prepared-but-unserved artifact bytes the prepare window counts.
        public let unservedBytes: Int64
    }

    /// The progress under `preset`.
    func transcodeProgress(
        for profile: SyncProfile,
        preset: TranscodePreset
    ) async throws -> TranscodeProgress {
        let targets = try await self.estimateCandidates(profile: profile)
            .filter { TranscodeCoordinator.needsTranscode($0, preset: preset) }
        let targetIDs = Set(targets.compactMap(\.id))
        let rows = try await self.transcodeLedger.allValid(preset: preset.rawValue)
            .filter { targetIDs.contains($0.trackID) }
        let unserved = rows.filter { $0.servedAt == nil }.reduce(Int64(0)) { $0 + $1.size }
        return TranscodeProgress(prepared: rows.count, total: targets.count, unservedBytes: unserved)
    }

    private func estimateCandidates(profile: SyncProfile) async throws -> [Track] {
        let allTracks = try await self.trackRepository.fetchAllIncludingDisabledForList()
        let playlists = try await self.playlistRepository.fetchAll()
        let profileTrackIds = try await self.inProfileTrackIds(profile: profile, allTracks: allTracks, playlists: playlists)
        return allTracks
            .filter { !$0.disabled }
            .filter { $0.contentHash != nil }
            .filter { $0.id.map { profileTrackIds.contains($0) } ?? false }
    }

    private func episodeEstimate(profile: SyncProfile) async throws -> (bytes: Int64, count: Int) {
        guard profile.includesPodcasts else { return (0, 0) }
        let downloaded = try await self.episodeStateRepository.fetchByDownloadState([.downloaded])
        let bytes = downloaded.reduce(Int64(0)) { $0 + ($1.downloadBytes ?? 0) }
        return (bytes: bytes, count: downloaded.count)
    }
}
