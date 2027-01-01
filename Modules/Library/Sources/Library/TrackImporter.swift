import Foundation
import GRDB
import Metadata
import Observability
import Persistence

/// Converts ``TrackTags`` into the Persistence layer's artist/album/track records.
///
/// Single imports run inside ONE SQLite write transaction; batch imports
/// (`importBatch`) fold up to a full scan batch into ONE transaction with
/// in-memory artist/album deduplication and once-per-album rollups.
actor TrackImporter {
    // MARK: - Types

    /// Whether the caller already looked up `existingTrack` for a file.
    enum ExistingLookup: Sendable {
        case lookup
        case known(Track?)
    }

    /// One file ready to be persisted by ``importBatch(_:)``.
    struct ImportRequest: Sendable {
        let url: URL
        let bookmark: Data?
        let tags: TrackTags
        let fileMtime: Int64
        let fileSize: Int64
        let existing: ExistingLookup

        init(
            url: URL,
            bookmark: Data?,
            tags: TrackTags,
            fileMtime: Int64,
            fileSize: Int64,
            existing: ExistingLookup = .lookup
        ) {
            self.url = url
            self.bookmark = bookmark
            self.tags = tags
            self.fileMtime = fileMtime
            self.fileSize = fileSize
            self.existing = existing
        }
    }

    struct AlbumKey: Hashable {
        let title: String
        let albumArtistID: Int64?
    }

    /// Album identity before the artist row ID is resolved.
    struct AlbumIdentity: Hashable {
        let title: String
        let albumArtistName: String?
    }

    /// Pre-transaction work prepared outside the SQLite write lock.
    struct PreparedItem {
        let request: ImportRequest
        let fileURLString: String
        let sortKey: String
        let extendedTagsJSON: String?
        let artistName: String
        let explicitAlbumArtist: String?
        let albumTitle: String
        let albumIdentity: AlbumIdentity
        let coverArt: (hash: String, path: String)?
        let lyricsRecord: (text: String, isSynced: Bool)?
        let shouldCheckSidecar: Bool
    }

    struct BatchContext {
        var artistCache: [String: Artist] = [:]
        var albumCache: [AlbumKey: Album] = [:]
        var sidecarCheckedDirs: Set<String> = []
        var dirtyTotalsAlbums: Set<Int64> = []
        var dirtyMBIDAlbums: Set<Int64> = []
    }

    // MARK: - Dependencies

    private let database: Persistence.Database
    private let artistRepo: ArtistRepository
    private let albumRepo: AlbumRepository
    private let trackRepo: TrackRepository
    private let lyricsRepo: LyricsRepository
    private let coverArtCache: CoverArtCache
    private let log = AppLogger.make(.library)

    // MARK: - Init

    init(
        artistRepo: ArtistRepository,
        albumRepo: AlbumRepository,
        trackRepo: TrackRepository,
        lyricsRepo: LyricsRepository,
        coverArtCache: CoverArtCache
    ) {
        self.database = trackRepo.database
        self.artistRepo = artistRepo
        self.albumRepo = albumRepo
        self.trackRepo = trackRepo
        self.lyricsRepo = lyricsRepo
        self.coverArtCache = coverArtCache
    }

    // MARK: - Import

    /// Inserts or updates a single track from `tags` at `url` in ONE
    /// SQLite write transaction.
    ///
    /// - Returns: The database row ID of the upserted track.
    @discardableResult
    func importTrack(
        url: URL,
        bookmark: Data?,
        tags: TrackTags,
        fileMtime: Int64,
        fileSize: Int64
    ) async throws -> Int64 {
        let request = ImportRequest(
            url: url,
            bookmark: bookmark,
            tags: tags,
            fileMtime: fileMtime,
            fileSize: fileSize,
            existing: .lookup
        )
        let ids = try await self.importBatch([request])
        let id = ids[0]
        self.log.debug("track.import", ["url": url.lastPathComponent, "id": id])
        return id
    }

    /// Inserts or updates a batch of tracks inside ONE SQLite write transaction,
    /// deduplicating artists, albums, cover art rows, and album rollups across
    /// the entire batch.
    ///
    /// - Returns: Row IDs aligned 1:1 with `requests`.
    @discardableResult
    func importBatch(_ requests: [ImportRequest]) async throws -> [Int64] {
        guard !requests.isEmpty else { return [] }

        var pendingArtByHash: [String: CoverArtCache.PreparedArt] = [:]
        let preparedItems = try await self.prepareBatchItems(requests, pendingArtByHash: &pendingArtByHash)
        let capturedSidecar = try await self.prepareSidecars(
            for: preparedItems,
            pendingArtByHash: &pendingArtByHash
        )
        let pendingArtList = Array(pendingArtByHash.values)
        let now = Int64(Date.now.timeIntervalSince1970)
        let logger = self.log

        let ids: [Int64] = try await self.database.write { db in
            for art in pendingArtList {
                if let record = art.record {
                    try CoverArtRepository.save(db, record)
                }
            }
            var ctx = BatchContext()
            ctx.artistCache.reserveCapacity(preparedItems.count)
            ctx.albumCache.reserveCapacity(preparedItems.count)
            var outIDs: [Int64] = []
            outIDs.reserveCapacity(preparedItems.count)
            let env = PersistEnv(capturedSidecar: capturedSidecar, now: now, log: logger)
            for item in preparedItems {
                let id = try Self.persistSingleItem(db, item: item, env: env, ctx: &ctx)
                outIDs.append(id)
            }
            for albumID in ctx.dirtyTotalsAlbums {
                try AlbumRepository.recomputeTotals(db, albumID: albumID)
            }
            for albumID in ctx.dirtyMBIDAlbums {
                try AlbumRepository.recomputeMusicBrainzIDs(db, albumID: albumID)
            }
            return outIDs
        }

        if !pendingArtList.isEmpty {
            await self.coverArtCache.recordPersisted(pendingArtList)
        }
        await self.coverArtCache.sweepIfNeeded()
        return ids
    }

    private func prepareBatchItems(
        _ requests: [ImportRequest],
        pendingArtByHash: inout [String: CoverArtCache.PreparedArt]
    ) async throws -> [PreparedItem] {
        var preparedItems: [PreparedItem] = []
        preparedItems.reserveCapacity(requests.count)
        for req in requests {
            let tags = req.tags
            var coverArt: (hash: String, path: String)?
            if !tags.coverArt.isEmpty,
               let result = try await self.coverArtCache.prepare(tags.coverArt, source: "embedded") {
                coverArt = result.first
                for item in result.pending where pendingArtByHash[item.hash] == nil {
                    pendingArtByHash[item.hash] = item
                }
            }
            let artistName = (tags.extendedTags["ARTIST"] ?? []).first ?? tags.artist ?? "Unknown Artist"
            let explicitAlbumArtist = ((tags.extendedTags["ALBUMARTIST"] ?? []).first ?? tags.albumArtist)
                .flatMap { $0.isEmpty ? nil : $0 }
            let albumTitle = tags.album ?? "Unknown Album"
            let albumArtistName = explicitAlbumArtist ?? (tags.isCompilation ? nil : artistName)
            let rawURL = req.url.absoluteString
            let fileURLString = rawURL.utf8.allSatisfy { $0 < 0x80 }
                ? rawURL
                : rawURL.precomposedStringWithCanonicalMapping
            let lyricsRecord: (text: String, isSynced: Bool)? = if let text = tags.lyrics, !text.isEmpty {
                (text: text, isSynced: Self.hasLRCTimestamp(text))
            } else {
                nil
            }
            preparedItems.append(PreparedItem(
                request: req,
                fileURLString: fileURLString,
                sortKey: Self.formatSortKey(disc: tags.discNumber ?? 0, track: tags.trackNumber ?? 0),
                extendedTagsJSON: self.encodeExtendedTags(tags.extendedTags),
                artistName: artistName,
                explicitAlbumArtist: explicitAlbumArtist,
                albumTitle: albumTitle,
                albumIdentity: AlbumIdentity(title: albumTitle, albumArtistName: albumArtistName),
                coverArt: coverArt,
                lyricsRecord: lyricsRecord,
                shouldCheckSidecar: coverArt == nil
            ))
        }
        return preparedItems
    }

    private func prepareSidecars(
        for preparedItems: [PreparedItem],
        pendingArtByHash: inout [String: CoverArtCache.PreparedArt]
    ) async throws -> [String: (hash: String, path: String)?] {
        var coveredAlbums = try await self.albumIdentitiesWithCoverArt()
        for item in preparedItems where item.coverArt != nil {
            coveredAlbums.insert(item.albumIdentity)
        }
        var sidecarCheckedDirs: Set<String> = []
        var sidecarByDir: [String: (hash: String, path: String)?] = [:]
        for item in preparedItems where item.shouldCheckSidecar && !coveredAlbums.contains(item.albumIdentity) {
            let url = item.request.url
            let dir = url.deletingLastPathComponent().path
            guard sidecarCheckedDirs.insert(dir).inserted else { continue }
            guard let artURL = SidecarArt.findURL(inDirectory: url.deletingLastPathComponent()),
                  let persisted = await self.prepareSidecarArt(at: artURL) else {
                sidecarByDir[dir] = nil
                continue
            }
            sidecarByDir[dir] = persisted.first
            for pending in persisted.pending where pendingArtByHash[pending.hash] == nil {
                pendingArtByHash[pending.hash] = pending
            }
        }
        return sidecarByDir
    }

    // MARK: - Import steps

    /// The file-level inputs of one import, grouped so the helpers below take
    /// one value in place of five.
    struct ImportedFile {
        let url: URL
        let bookmark: Data?
        let tags: TrackTags
        let fileMtime: Int64
        let fileSize: Int64
    }

    /// The values `importTrack` resolved before it builds the track row.
    struct TrackLinks {
        let fileURLString: String
        let artistID: Int64?
        let albumArtistID: Int64?
        let albumID: Int64?
        let sortKey: String
        let coverArtHash: String?
        let extendedTagsJSON: String?
    }

    /// Links a user-edited row to an album again when it has none.
    ///
    /// The album of a hidden track is pruned when nothing visible uses it,
    /// which clears the link on the row. Such a row comes back under the
    /// album and artist the file's tags name: the edited names went with the
    /// pruned rows.
    static func restorePrunedLinks(
        on track: inout Track,
        albumID: Int64?,
        albumArtistID: Int64?,
        artistID: Int64?
    ) {
        guard track.albumID == nil else { return }
        track.albumID = albumID
        track.albumArtistID = albumArtistID
        track.artistID = track.artistID ?? artistID
    }

    struct UserEditRefresh {
        let extendedTagsJSON: String?
        let audioUnchanged: Bool
        let now: Int64
        let log: AppLogger
    }

    /// Updates the file-level fields of a track whose tags the user edited
    /// inside an open transaction, leaving tag-owned columns alone.
    static func refreshUserEditedTrackInTx(
        _ db: GRDB.Database,
        _ ex: Track,
        file: ImportedFile,
        context: UserEditRefresh
    ) throws -> Int64 {
        var updated = ex
        updated.fileSize = file.fileSize
        updated.fileMtime = file.fileMtime
        updated.fileBookmark = file.bookmark
        updated.duration = file.tags.duration
        updated.sampleRate = file.tags.sampleRate
        updated.bitDepth = file.tags.bitDepth
        updated.bitrate = file.tags.bitrate
        updated.channelCount = file.tags.channels
        if let json = context.extendedTagsJSON {
            updated.extendedTags = json
        }
        updated.updatedAt = context.now
        updated.disabled = false
        if !context.audioUnchanged {
            updated.clearProvenance()
        }
        try TrackRepository.update(db, updated)
        context.log.debug("track.user_edited_skip", ["url": file.url.lastPathComponent])
        return ex.id ?? 0
    }

    /// Builds the track row from the file and its tags. The play statistics
    /// and the other preserved state are set by `carryOverExistingState`.
    static func makeTrack(file: ImportedFile, links: TrackLinks, existing: Track?, now: Int64) -> Track {
        let url = file.url
        let tags = file.tags
        let format = url.pathExtension.lowercased()
        return Track(
            id: existing?.id,
            fileURL: links.fileURLString,
            fileBookmark: file.bookmark,
            fileSize: file.fileSize,
            fileMtime: file.fileMtime,
            fileFormat: format,
            duration: tags.duration,
            sampleRate: tags.sampleRate,
            bitDepth: tags.bitDepth,
            bitrate: tags.bitrate,
            channelCount: tags.channels,
            isLossless: Self.isLossless(format: format),
            title: tags.title,
            artistID: links.artistID,
            albumArtistID: links.albumArtistID,
            albumID: links.albumID,
            trackNumber: tags.trackNumber,
            trackTotal: tags.trackTotal,
            discNumber: tags.discNumber,
            discTotal: tags.discTotal,
            year: tags.year,
            yearText: tags.dateText,
            genre: tags.genre,
            composer: tags.composer,
            bpm: tags.bpm,
            key: tags.key,
            isrc: tags.isrc,
            musicbrainzTrackID: tags.musicbrainzTrackID,
            musicbrainzRecordingID: tags.musicbrainzRecordingID,
            musicbrainzArtistID: tags.musicbrainzArtistID,
            musicbrainzAlbumArtistID: tags.musicbrainzAlbumArtistID,
            musicbrainzReleaseID: tags.musicbrainzReleaseID,
            musicbrainzReleaseGroupID: tags.musicbrainzReleaseGroupID,
            replaygainTrackGain: tags.replayGain.trackGain,
            replaygainTrackPeak: tags.replayGain.trackPeak,
            replaygainAlbumGain: tags.replayGain.albumGain,
            replaygainAlbumPeak: tags.replayGain.albumPeak,
            filePathDisplay: url.path,
            disabled: false,
            userEdited: false,
            albumTrackSortKey: links.sortKey,
            coverArtHash: links.coverArtHash,
            extendedTags: links.extendedTagsJSON,
            addedAt: existing?.addedAt ?? now,
            updatedAt: now
        )
    }

    /// Copies the state a rescan must keep from the existing row onto the
    /// freshly built one.
    static func carryOverExistingState(
        into importedTrack: inout Track,
        existing: Track?,
        tags: TrackTags,
        audioUnchanged: Bool
    ) {
        importedTrack.playCount = existing?.playCount ?? 0
        importedTrack.skipCount = existing?.skipCount ?? 0
        importedTrack.lastPlayedAt = existing?.lastPlayedAt
        importedTrack.rating = existing?.rating ?? 0
        importedTrack.loved = existing?.loved ?? false
        importedTrack.excludedFromShuffle = existing?.excludedFromShuffle ?? false
        importedTrack.playDurationTotal = existing?.playDurationTotal ?? 0

        if let existing {
            importedTrack.acoustidFingerprint = existing.acoustidFingerprint
            importedTrack.acoustidID = existing.acoustidID
            importedTrack.skipAfterSeconds = existing.skipAfterSeconds
            importedTrack.replaygainTrackGain = tags.replayGain.trackGain ?? existing.replaygainTrackGain
            importedTrack.replaygainTrackPeak = tags.replayGain.trackPeak ?? existing.replaygainTrackPeak
            importedTrack.replaygainAlbumGain = tags.replayGain.albumGain ?? existing.replaygainAlbumGain
            importedTrack.replaygainAlbumPeak = tags.replayGain.albumPeak ?? existing.replaygainAlbumPeak
        }
        if audioUnchanged, let existing {
            importedTrack.carryProvenance(from: existing)
            importedTrack.contentHash = existing.contentHash
        }
    }

    // MARK: - Helpers

    /// Prepares a sidecar cover image from `artURL` for persistence inside the
    /// importer's write transaction. Never throws: broken sidecars log and return nil.
    private func prepareSidecarArt(at artURL: URL) async -> (first: (hash: String, path: String), pending: [CoverArtCache.PreparedArt])? {
        do {
            let data = try Data(contentsOf: artURL)
            let art = ExtractedCoverArt(
                data: data,
                mimeType: SidecarArt.mimeType(forExtension: artURL.pathExtension),
                pictureType: 3 // front cover
            )
            let prepared = try await self.coverArtCache.prepare([art], source: "sidecar")
            if prepared != nil {
                self.log.debug("cover_art.sidecar", ["file": artURL.lastPathComponent])
            }
            return prepared
        } catch {
            self.log.warning("cover_art.sidecar_failed", [
                "file": artURL.lastPathComponent,
                "error": String(reflecting: error),
            ])
            return nil
        }
    }

    private static func isLossless(format: String) -> Bool {
        ["flac", "wav", "aiff", "aif", "alac", "wv", "ape", "dsf", "dff"].contains(format)
    }

    /// Encodes the multi-valued tag dictionary through `ExtendedTagsJSON`,
    /// logging and returning `nil` (column stays NULL) if that fails.
    private func encodeExtendedTags(_ map: [String: [String]]) -> String? {
        do {
            return try ExtendedTagsJSON.encode(map)
        } catch {
            self.log.warning("track.extended_tags.encode_failed", [
                "error": String(reflecting: error),
            ])
            return nil
        }
    }
}

private extension TrackImporter {
    /// Album identities that already have cover art in the database, so a
    /// rescan does not prepare and persist an unused folder sidecar.
    func albumIdentitiesWithCoverArt() async throws -> Set<AlbumIdentity> {
        try await self.database.read { db in
            let rows = try Row.fetchCursor(db, sql: """
            SELECT albums.title, artists.name
            FROM albums
            LEFT JOIN artists ON artists.id = albums.album_artist_id
            WHERE albums.cover_art_hash IS NOT NULL
            """)
            var covered: Set<AlbumIdentity> = []
            while let row = try rows.next() {
                let title: String = row[0]
                let artistName: String? = row[1]
                covered.insert(AlbumIdentity(title: title, albumArtistName: artistName))
            }
            return covered
        }
    }
}
