import AudioEngine
import Crypto
import Darwin
import Foundation
import Library
import Metadata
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
        let allTracks = try await self.trackRepository.fetchAllIncludingDisabled()
        let albumTitle = try await self.albumRepository.fetchTitleAndCoverArtMap().titles
        let artistName = try await self.albumRepository.fetchArtistNameMap()
        let playlists = try await self.playlistRepository.fetchAll()
        let roots = try await self.rootRepository.fetchAll()

        // Bulk-fetch all manual playlist memberships in a single query (reused
        // by both profile membership resolution and manifest playlist output).
        let hasManualPlaylist = playlists.contains { $0.kind == .manual }
        let manualTrackIDsByPlaylist: [Int64: [Int64]] = hasManualPlaylist
            ? try await self.playlistRepository.fetchAllTrackIDsByPlaylist()
            : [:]

        let profileTrackIds = try await self.inProfileTrackIds(
            profile: profile,
            allTracks: allTracks,
            playlists: playlists,
            manualTrackIDsByPlaylist: manualTrackIDsByPlaylist
        )

        // ADR-088: under a transcode preset the manifest describes prepared
        // artifacts. One bulk ledger read; no file I/O on this path.
        var ledgerRows: [Int64: SyncTranscode] = [:]
        if let preset = transcode.preset {
            let validRows = try await self.transcodeLedger.allValid(preset: preset.rawValue)
            ledgerRows.reserveCapacity(validRows.count)
            for row in validRows {
                ledgerRows[row.trackID] = row
            }
        }

        let preparedRoots = roots.map(PreparedRoot.init)
        let builtTracks = self.buildTracksWithPaths(
            allTracks: allTracks,
            profileTrackIds: profileTrackIds,
            lookups: TrackLookups(roots: roots, artistName: artistName, albumTitle: albumTitle),
            preparedRoots: preparedRoots,
            preset: transcode.preset,
            ledger: ledgerRows
        )
        var manifestTracks = builtTracks.tracks
        let trackFilePaths = builtTracks.filePaths

        // Bulk-load all lyrics in one query instead of an N+1 per-track loop.
        // Sidecar .lrc checks are resolved via memoized per-directory listings
        // and lazily acquired per-root security scopes.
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
            filePaths: trackFilePaths,
            lyricsByTrackID: lyricsByTrackID,
            priority: priority,
            preparedRoots: preparedRoots,
            log: self.log
        )

        var includedIds = Set<Int64>(minimumCapacity: manifestTracks.count)
        for track in manifestTracks {
            includedIds.insert(track.id)
        }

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
            let fetchedEpisodes = try await self.episodeRepository.fetchForPodcast(podcastID: podcastId)
            var contentByGUID: [String: PodcastEpisode] = [:]
            contentByGUID.reserveCapacity(fetchedEpisodes.count)
            for ep in fetchedEpisodes where contentByGUID[ep.guid] == nil {
                contentByGUID[ep.guid] = ep
            }
            // `hasChapters` promises that `/v1/chapters` has a document to
            // serve, so it follows the cache, not the feed's chapters URL (#608).
            let withChapters = try await self.chaptersRepository.guidsWithCurrentChapters(podcastID: podcastId)

            var addedAny = false
            for state in states {
                guard let content = contentByGUID[state.guid] else { continue }
                guard let episode = self.makeEpisode(
                    content: content,
                    state: state,
                    podcastId: podcastId,
                    hasChapters: withChapters.contains(state.guid)
                ) else { continue }
                episodes.append(episode)
                addedAny = true
            }
            if addedAny {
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
            guard let computed = self.hashFile(fileURL) else {
                // The download is gone; without the bytes we cannot serve or hash it.
                return nil
            }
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

    /// The stored artwork hash (M033), but only when its bytes are actually
    /// servable: a nil path or a since-deleted file advertises `nil` instead,
    /// because the phone would 404 fetching a hash we cannot resolve to bytes.
    private static func servableArtworkHash(_ podcast: Podcast) -> String? {
        guard let hash = podcast.artworkHash, let path = podcast.artworkPath,
              FileManager.default.fileExists(atPath: path) else { return nil }
        return hash
    }

    /// Streams a file through SHA-256 without loading it whole into memory,
    /// or `nil` when it cannot be read.
    ///
    /// A read error part-way through returns `nil`, never the digest of the
    /// bytes read so far: the phone verifies the file it fetches against this
    /// value, and an episode with no hash is left out of the manifest rather
    /// than advertised under a wrong one (#485).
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

    // MARK: - Lyrics (bulk resolution, matching LyricsService.lyrics(for:))

    static func populateLyricsHashes(
        in tracks: inout [ManifestTrack],
        filePaths: [String],
        lyricsByTrackID: [Int64: Lyrics],
        priority: LyricsSourcePriority,
        preparedRoots: [PreparedRoot],
        log: AppLogger = AppLogger.make(.sync)
    ) {
        var dirLRCCache: [String: Set<String>?] = [:]
        var lastDirPath = ""
        var lastDirValid = false
        var lastDirResult: Set<String>?
        var lastRootIdx: Int?
        var resolvedScopes: [Int: URL?] = [:]
        var activeScopes: [URL] = []
        var lrcScratch: [UInt8] = []
        lrcScratch.reserveCapacity(1024)
        var lineIndices: [Int] = []
        lineIndices.reserveCapacity(64)
        defer {
            for url in activeScopes {
                url.stopAccessingSecurityScopedResource()
            }
        }

        for index in tracks.indices {
            let trackId = tracks[index].id
            let row = lyricsByTrackID[trackId]

            // User edits always win regardless of priority (even if text is empty -> nil).
            if let row, row.source == "user" {
                tracks[index].lyricsHash = Self.lyricsHash(for: row, scratch: &lrcScratch, lineIndices: &lineIndices)
                continue
            }

            switch priority {
            case .preferSynced:
                if let sidecarHash = Self.sidecarLyricsHash(
                    trackFilePath: filePaths[index],
                    preparedRoots: preparedRoots,
                    dirLRCCache: &dirLRCCache,
                    lastDirPath: &lastDirPath,
                    lastDirValid: &lastDirValid,
                    lastDirResult: &lastDirResult,
                    lastRootIdx: &lastRootIdx,
                    resolvedScopes: &resolvedScopes,
                    activeScopes: &activeScopes,
                    scratch: &lrcScratch,
                    lineIndices: &lineIndices,
                    log: log
                ) {
                    tracks[index].lyricsHash = sidecarHash
                } else if let row, row.source == "embedded", row.isSynced {
                    tracks[index].lyricsHash = Self.lyricsHash(for: row, scratch: &lrcScratch, lineIndices: &lineIndices)
                } else if let row, row.source == "lrclib" {
                    tracks[index].lyricsHash = Self.lyricsHash(for: row, scratch: &lrcScratch, lineIndices: &lineIndices)
                } else if let row, row.source == "embedded", !row.isSynced {
                    tracks[index].lyricsHash = Self.lyricsHash(for: row, scratch: &lrcScratch, lineIndices: &lineIndices)
                }

            case .preferEmbedded, .preferUser:
                if let row, row.source == "embedded", row.isSynced {
                    tracks[index].lyricsHash = Self.lyricsHash(for: row, scratch: &lrcScratch, lineIndices: &lineIndices)
                } else if let sidecarHash = Self.sidecarLyricsHash(
                    trackFilePath: filePaths[index],
                    preparedRoots: preparedRoots,
                    dirLRCCache: &dirLRCCache,
                    lastDirPath: &lastDirPath,
                    lastDirValid: &lastDirValid,
                    lastDirResult: &lastDirResult,
                    lastRootIdx: &lastRootIdx,
                    resolvedScopes: &resolvedScopes,
                    activeScopes: &activeScopes,
                    scratch: &lrcScratch,
                    lineIndices: &lineIndices,
                    log: log
                ) {
                    tracks[index].lyricsHash = sidecarHash
                } else if let row, row.source == "embedded", !row.isSynced {
                    tracks[index].lyricsHash = Self.lyricsHash(for: row, scratch: &lrcScratch, lineIndices: &lineIndices)
                } else if let row, row.source == "lrclib" {
                    tracks[index].lyricsHash = Self.lyricsHash(for: row, scratch: &lrcScratch, lineIndices: &lineIndices)
                }
            }
        }
    }

    private static func sidecarLyricsHash(
        trackFilePath: String,
        preparedRoots: [PreparedRoot],
        dirLRCCache: inout [String: Set<String>?],
        lastDirPath: inout String,
        lastDirValid: inout Bool,
        lastDirResult: inout Set<String>?,
        lastRootIdx: inout Int?,
        resolvedScopes: inout [Int: URL?],
        activeScopes: inout [URL],
        scratch: inout [UInt8],
        lineIndices: inout [Int],
        log: AppLogger
    ) -> String? {
        guard let slash = trackFilePath.utf8.lastIndex(of: 0x2F /* / */) else { return nil }
        let dirSlice = slash == trackFilePath.utf8.startIndex
            ? trackFilePath[trackFilePath.startIndex ... slash]
            : trackFilePath[..<slash]

        // Acquire security scope for the containing root at most once per root.
        let rootIdx: Int?
        if let last = lastRootIdx, trackFilePath.hasPrefix(preparedRoots[last].prefix) {
            rootIdx = last
        } else {
            let found = preparedRoots.firstIndex { trackFilePath.hasPrefix($0.prefix) }
            lastRootIdx = found
            rootIdx = found
        }
        if let rootIdx, resolvedScopes[rootIdx] == nil {
            var isStale = false
            do {
                let scoped = try URL(
                    resolvingBookmarkData: preparedRoots[rootIdx].root.bookmark,
                    options: .withSecurityScope,
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                )
                if scoped.startAccessingSecurityScopedResource() {
                    resolvedScopes[rootIdx] = scoped
                    activeScopes.append(scoped)
                } else {
                    resolvedScopes[rootIdx] = .some(nil)
                }
            } catch {
                log.warning("manifest.sidecar.bookmarkUnresolvable", [
                    "root": preparedRoots[rootIdx].root.path,
                    "error": String(reflecting: error),
                ])
                resolvedScopes[rootIdx] = .some(nil)
            }
        }

        // Single-entry cache avoids allocating String(dirSlice) and hashing the
        // dictionary for contiguous tracks sharing an album directory.
        let cached: Set<String>?
        if lastDirValid, dirSlice == lastDirPath[...] {
            cached = lastDirResult
        } else {
            let dirPath = String(dirSlice)
            if let entry = dirLRCCache[dirPath] {
                cached = entry
            } else {
                let scanned = Self.scanLRCFiles(inDirectory: dirPath)
                dirLRCCache[dirPath] = scanned
                cached = scanned
            }
            lastDirPath = dirPath
            lastDirValid = true
            lastDirResult = cached
        }

        // Fast reject: 99%+ of album folders contain no .lrc sidecar files at all.
        let lrcPath: String
        if let lrcNames = cached {
            guard !lrcNames.isEmpty else { return nil }
            let candidate = Self.swapExtension(trackFilePath, to: "lrc")
            guard let lrcSlash = candidate.lastIndex(of: "/") else { return nil }
            let fileNameLower = candidate[candidate.index(after: lrcSlash)...].lowercased()
            guard lrcNames.contains(fileNameLower) else { return nil }
            lrcPath = candidate
        } else {
            // Directory listing failed with an unexpected error; fall back to stat.
            let candidate = Self.swapExtension(trackFilePath, to: "lrc")
            guard FileManager.default.fileExists(atPath: candidate) else { return nil }
            lrcPath = candidate
        }

        do {
            let text = try String(contentsOfFile: lrcPath, encoding: .utf8)
            let doc = LRCParser.parseDocument(text)
            return Self.hashDocument(doc, scratch: &scratch, lineIndices: &lineIndices)
        } catch {
            log.warning("manifest.sidecar.readFailed", [
                "file": (lrcPath as NSString).lastPathComponent,
                "error": String(reflecting: error),
            ])
            return nil
        }
    }

    /// Scans a directory once via POSIX `opendir`/`readdir` and returns the
    /// lowercased names of entries ending in `.lrc`. Returns an empty set when
    /// the directory does not exist, or `nil` on unexpected read errors so the
    /// caller can fall back to `FileManager.fileExists`.
    private static func scanLRCFiles(inDirectory path: String) -> Set<String>? {
        guard let dir = path.withCString({ opendir($0) }) else {
            let err = errno
            if err == ENOENT || err == ENOTDIR {
                return []
            }
            return nil
        }
        defer { closedir(dir) }

        var lrcNames: Set<String> = []
        while let entryPtr = readdir(dir) {
            let nameLen = Int(entryPtr.pointee.d_namlen)
            guard nameLen >= 5 else { continue }
            let isLRC = withUnsafePointer(to: &entryPtr.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: UInt8.self, capacity: nameLen) { buf in
                    let dot = buf[nameLen - 4]
                    let c1 = buf[nameLen - 3] | 0x20
                    let c2 = buf[nameLen - 2] | 0x20
                    let c3 = buf[nameLen - 1] | 0x20
                    return dot == 0x2E && c1 == 0x6C && c2 == 0x72 && c3 == 0x63
                }
            }
            if isLRC {
                let name = withUnsafePointer(to: &entryPtr.pointee.d_name) { ptr in
                    ptr.withMemoryRebound(to: UInt8.self, capacity: nameLen) { buf in
                        String(decoding: UnsafeBufferPointer(start: buf, count: nameLen), as: UTF8.self).lowercased()
                    }
                }
                lrcNames.insert(name)
            }
        }
        return lrcNames
    }

    private static func lyricsHash(
        for row: Lyrics,
        scratch: inout [UInt8],
        lineIndices: inout [Int]
    ) -> String? {
        guard let text = row.lyricsText, !text.isEmpty else { return nil }
        var doc = LRCParser.parseDocument(text)
        if row.offsetMS != 0 {
            switch doc {
            case let .synced(lines, existingOffset):
                doc = .synced(lines: lines, offsetMS: existingOffset + row.offsetMS)

            case .unsynced:
                break
            }
        }
        return Self.hashDocument(doc, scratch: &scratch, lineIndices: &lineIndices)
    }

    /// Computes SHA-256 of `doc.toLRC()` directly into a reusable UTF-8 scratch
    /// buffer, avoiding per-line `String(format:)` and intermediate string copies.
    /// Exact byte-for-byte match with `LyricsDocument.toLRC()`.
    static func hashDocument(
        _ doc: LyricsDocument,
        scratch: inout [UInt8],
        lineIndices: inout [Int]
    ) -> String {
        switch doc {
        case var .unsynced(text):
            let digest = text.withUTF8 { SHA256.hash(data: $0) }
            return Self.hexString(digest)

        case let .synced(lines, offsetMS):
            scratch.removeAll(keepingCapacity: true)
            if offsetMS != 0 {
                scratch.append(contentsOf: "[offset:".utf8)
                Self.appendASCIIInt(offsetMS, to: &scratch)
                scratch.append(0x5D /* ] */)
                if !lines.isEmpty {
                    scratch.append(0x0A /* \n */)
                }
            }

            // Preserve `lines.sorted(by: { $0.start < $1.start })` order without
            // copying `LyricsLine` structs when already sorted (common case).
            var isSorted = true
            if lines.count > 1 {
                var prev = lines[0].start
                for i in 1 ..< lines.count {
                    let cur = lines[i].start
                    if cur < prev {
                        isSorted = false
                        break
                    }
                    prev = cur
                }
            }

            if isSorted {
                for i in 0 ..< lines.count {
                    if i > 0 { scratch.append(0x0A /* \n */) }
                    Self.appendLRCLine(lines[i], to: &scratch)
                }
            } else {
                lineIndices.removeAll(keepingCapacity: true)
                lineIndices.reserveCapacity(lines.count)
                for i in 0 ..< lines.count { lineIndices.append(i) }
                lineIndices.sort { lines[$0].start < lines[$1].start }
                for pos in 0 ..< lineIndices.count {
                    if pos > 0 { scratch.append(0x0A /* \n */) }
                    Self.appendLRCLine(lines[lineIndices[pos]], to: &scratch)
                }
            }

            let digest = scratch.withUnsafeBytes { SHA256.hash(data: $0) }
            return Self.hexString(digest)
        }
    }

    @inline(__always)
    private static func appendLRCLine(_ line: LyricsDocument.LyricsLine, to out: inout [UInt8]) {
        // Exact match to `LyricsDocument.formatTimestamp(_:)`.
        let total = max(0, line.start)
        let mins = Int(total) / 60
        let secs = total - Double(mins * 60)
        let secInt = Int(secs)
        let cents = Int((secs - Double(secInt)) * 100)

        out.append(0x5B /* [ */)
        if mins < 100 {
            out.append(UInt8(0x30 + mins / 10))
            out.append(UInt8(0x30 + mins % 10))
        } else {
            Self.appendASCIIInt(mins, to: &out)
        }
        out.append(0x3A /* : */)
        out.append(UInt8(0x30 + secInt / 10))
        out.append(UInt8(0x30 + secInt % 10))
        out.append(0x2E /* . */)
        out.append(UInt8(0x30 + cents / 10))
        out.append(UInt8(0x30 + cents % 10))
        out.append(0x5D /* ] */)
        out.append(contentsOf: line.text.utf8)
    }

    @inline(__always)
    private static func appendASCIIInt(_ value: Int, to out: inout [UInt8]) {
        if value == 0 {
            out.append(0x30)
            return
        }
        var v = value
        if v < 0 {
            if v == Int.min {
                out.append(contentsOf: String(value).utf8)
                return
            }
            out.append(0x2D /* - */)
            v = -v
        }
        var buf: (
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
        ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        var count = 0
        withUnsafeMutableBytes(of: &buf) { ptr in
            while v > 0 {
                let q = v / 10
                ptr[19 - count] = UInt8(0x30 + (v - q * 10))
                v = q
                count += 1
            }
            let base = ptr.baseAddress!.assumingMemoryBound(to: UInt8.self) + (20 - count)
            out.append(contentsOf: UnsafeBufferPointer(start: base, count: count))
        }
    }

    // MARK: - Hex & MIME helpers

    private static let hexDigits: (
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
    ) = (
        0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37,
        0x38, 0x39, 0x61, 0x62, 0x63, 0x64, 0x65, 0x66
    )

    static func hexString(_ digest: SHA256Digest, byteCount: Int = 32) -> String {
        let outCount = byteCount * 2
        return String(unsafeUninitializedCapacity: outCount) { dst in
            withUnsafeBytes(of: Self.hexDigits) { table in
                var i = 0
                for byte in digest {
                    guard i < outCount else { break }
                    dst[i] = table[Int(byte >> 4)]
                    dst[i + 1] = table[Int(byte & 0x0F)]
                    i += 2
                }
                return i
            }
        }
    }

    static func sha256HexPrefix32(_ string: String) -> String {
        var copy = string
        let digest = copy.withUTF8 { SHA256.hash(data: $0) }
        return Self.hexString(digest, byteCount: 16)
    }

    /// Mirrors `DownloadStore.fileExtension(forMIME:)`.
    private static func audioExtension(forMIME mime: String?) -> String {
        guard let mime else { return "mp3" }
        let key = (mime.split(separator: ";", maxSplits: 1).first.map(String.init) ?? mime)
            .trimmingCharacters(in: .whitespaces)
            .lowercased()
        return switch key {
        case "audio/mpeg", "audio/mp3": "mp3"
        case "audio/mp4", "audio/x-m4a": "m4a"
        case "audio/aac": "aac"
        case "audio/ogg": "ogg"
        case "audio/opus": "opus"
        case "audio/wav", "audio/x-wav": "wav"
        case "audio/flac": "flac"
        default: "mp3"
        }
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
                // v1: playlist artwork is a local path on the Mac, not a content
                // hash, so no artworkHash is advertised (the phone falls back).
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

    // MARK: - Formatting

    /// Zero-allocation UTC ISO-8601 formatter (`YYYY-MM-DDTHH:MM:SSZ`) matching
    /// `ISO8601DateFormatter` with `[.withInternetDateTime]`.
    /// Uses Howard Hinnant's `civilFromDays` proleptic Gregorian algorithm.
    static func iso8601String(_ date: Date) -> String {
        let rawSeconds = date.timeIntervalSince1970
        // Match ISO8601DateFormatter: floor fractional seconds, and use the
        // formatter before the Gregorian cutover (1582-10-15T00:00:00Z).
        guard rawSeconds.isFinite, rawSeconds >= -12_219_292_800 else {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            return formatter.string(from: date)
        }
        let totalSeconds = Int64(floor(rawSeconds))
        var days = totalSeconds / 86_400
        var sod = totalSeconds - days * 86_400
        if sod < 0 {
            sod += 86_400
            days -= 1
        }

        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        var year = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = Int(doy - (153 * mp + 2) / 5 + 1)
        let month = Int(mp < 10 ? mp + 3 : mp - 9)
        if month <= 2 { year += 1 }

        guard year >= 0, year <= 9999 else {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            return formatter.string(from: date)
        }

        let y = Int(year)
        let hour = Int(sod / 3_600)
        let rem = Int(sod % 3_600)
        let minute = rem / 60
        let second = rem % 60

        return String(unsafeUninitializedCapacity: 20) { dst in
            dst[0] = UInt8(0x30 + (y / 1000))
            dst[1] = UInt8(0x30 + ((y / 100) % 10))
            dst[2] = UInt8(0x30 + ((y / 10) % 10))
            dst[3] = UInt8(0x30 + (y % 10))
            dst[4] = 0x2D // '-'
            dst[5] = UInt8(0x30 + (month / 10))
            dst[6] = UInt8(0x30 + (month % 10))
            dst[7] = 0x2D // '-'
            dst[8] = UInt8(0x30 + (day / 10))
            dst[9] = UInt8(0x30 + (day % 10))
            dst[10] = 0x54 // 'T'
            dst[11] = UInt8(0x30 + (hour / 10))
            dst[12] = UInt8(0x30 + (hour % 10))
            dst[13] = 0x3A // ':'
            dst[14] = UInt8(0x30 + (minute / 10))
            dst[15] = UInt8(0x30 + (minute % 10))
            dst[16] = 0x3A // ':'
            dst[17] = UInt8(0x30 + (second / 10))
            dst[18] = UInt8(0x30 + (second % 10))
            dst[19] = 0x5A // 'Z'
            return 20
        }
    }
}

// MARK: - Size estimate

/// Size and transcode-progress figures for the sync settings pane.
public extension ManifestBuilder {
    /// The on-disk cost of a sync profile, for the Settings size estimate. Summed
    /// from the manifest the profile produces so it matches what would actually
    /// sync (including CUE clips and podcast episodes).
    struct SizeEstimate: Sendable, Equatable {
        public let bytes: Int64
        public let trackCount: Int
        public let episodeCount: Int
    }

    /// The estimate for `profile` at Original quality: the `nil`-preset entry
    /// of `sizeEstimates(for:)`.
    func sizeEstimate(for profile: SyncProfile) async throws -> SizeEstimate {
        try await self.sizeEstimates(for: profile)[nil] ?? SizeEstimate(bytes: 0, trackCount: 0, episodeCount: 0)
    }

    /// Per-rung estimates for the settings quality picker (ADR-088): one
    /// aggregate over the selection, keyed by preset (`nil` is Original).
    /// Pass-through tracks count at their real size; tracks the predicate
    /// marks for transcoding count at duration times the target bitrate
    /// (near-exact for CBR MP3, nominal for VBR Opus). Episode bytes come
    /// from the recorded download sizes and are constant across rungs.
    /// No manifest build, no hashing, no file I/O.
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

    /// The progress under `preset`: total is the selection's transcodable-track
    /// count, prepared the subset with a valid ledger row, and unservedBytes
    /// the prepared-but-unserved artifact bytes the prepare window counts, so
    /// the UI can tell a parked window from active conversion.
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

    /// The estimate's track selection: enabled, hashed, and in the profile.
    /// (The manifest additionally gates on a resolvable relPath; the estimate
    /// skips that per-file nuance by design.)
    private func estimateCandidates(profile: SyncProfile) async throws -> [Track] {
        let allTracks = try await self.trackRepository.fetchAllIncludingDisabled()
        let playlists = try await self.playlistRepository.fetchAll()
        let profileTrackIds = try await self.inProfileTrackIds(profile: profile, allTracks: allTracks, playlists: playlists)
        return allTracks
            .filter { !$0.disabled }
            .filter { $0.contentHash != nil }
            .filter { $0.id.map { profileTrackIds.contains($0) } ?? false }
    }

    /// Downloaded-episode bytes from the recorded sizes; no stat, no hash.
    private func episodeEstimate(profile: SyncProfile) async throws -> (bytes: Int64, count: Int) {
        guard profile.includesPodcasts else { return (0, 0) }
        let downloaded = try await self.episodeStateRepository.fetchByDownloadState([.downloaded])
        let bytes = downloaded.reduce(Int64(0)) { $0 + ($1.downloadBytes ?? 0) }
        return (bytes: bytes, count: downloaded.count)
    }
}
