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

    private struct AlbumKey: Hashable {
        let title: String
        let albumArtistID: Int64?
    }

    /// Pre-transaction work prepared outside the SQLite write lock.
    private struct PreparedItem {
        let request: ImportRequest
        let fileURLString: String
        let sortKey: String
        let extendedTagsJSON: String?
        let artistName: String
        let explicitAlbumArtist: String?
        let albumTitle: String
        let coverArt: (hash: String, path: String)?
        let lyricsRecord: (text: String, isSynced: Bool)?
        let shouldCheckSidecar: Bool
    }

    private struct BatchContext {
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
        var preparedItems: [PreparedItem] = []
        preparedItems.reserveCapacity(requests.count)

        // Step 1: Prepare cover art files, JSON encoding, sort keys, and lyrics
        // OUTSIDE the SQLite write lock.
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

            let artistValues = tags.extendedTags["ARTIST"] ?? []
            let artistName = artistValues.first ?? tags.artist ?? "Unknown Artist"
            let albumArtistValues = tags.extendedTags["ALBUMARTIST"] ?? []
            let explicitAlbumArtist = (albumArtistValues.first ?? tags.albumArtist)
                .flatMap { $0.isEmpty ? nil : $0 }
            let albumTitle = tags.album ?? "Unknown Album"

            let rawURL = req.url.absoluteString
            let fileURLString = rawURL.utf8.allSatisfy({ $0 < 0x80 })
                ? rawURL
                : rawURL.precomposedStringWithCanonicalMapping

            let sortKey = Self.formatSortKey(disc: tags.discNumber ?? 0, track: tags.trackNumber ?? 0)
            let extendedTagsJSON = self.encodeExtendedTags(tags.extendedTags)

            let lyricsRecord: (text: String, isSynced: Bool)?
            if let lyricsText = tags.lyrics, !lyricsText.isEmpty {
                lyricsRecord = (text: lyricsText, isSynced: Self.hasLRCTimestamp(lyricsText))
            } else {
                lyricsRecord = nil
            }

            preparedItems.append(PreparedItem(
                request: req,
                fileURLString: fileURLString,
                sortKey: sortKey,
                extendedTagsJSON: extendedTagsJSON,
                artistName: artistName,
                explicitAlbumArtist: explicitAlbumArtist,
                albumTitle: albumTitle,
                coverArt: coverArt,
                lyricsRecord: lyricsRecord,
                shouldCheckSidecar: coverArt == nil
            ))
        }

        // Handle sidecar art fallback outside the write transaction only for
        // items with no embedded art.
        let now = Int64(Date.now.timeIntervalSince1970)
        var sidecarCheckedDirs: Set<String> = []
        var sidecarByDir: [String: (hash: String, path: String)?] = [:]
        for idx in preparedItems.indices where preparedItems[idx].shouldCheckSidecar {
            let url = preparedItems[idx].request.url
            let dir = url.deletingLastPathComponent().path
            // Defer actual sidecar disk check until we know if the album lacks art.
            // To avoid reading DB before the tx for single-file imports, we check
            // sidecar only for folders with a sidecar image file; usually fast.
            if !sidecarCheckedDirs.contains(dir) {
                sidecarCheckedDirs.insert(dir)
                let artURL = SidecarArt.findURL(inDirectory: url.deletingLastPathComponent())
                if let artURL {
                    let persisted = await self.prepareSidecarArt(at: artURL)
                    if let p = persisted {
                        sidecarByDir[dir] = p.first
                        for item in p.pending where pendingArtByHash[item.hash] == nil {
                            pendingArtByHash[item.hash] = item
                        }
                    } else {
                        sidecarByDir[dir] = nil
                    }
                } else {
                    sidecarByDir[dir] = nil
                }
            }
        }

        let pendingArtList = Array(pendingArtByHash.values)
        let capturedSidecar = sidecarByDir
        let capturedItems = preparedItems
        let logger = self.log

        // Step 2: Execute ALL database work in ONE single write transaction.
        let ids: [Int64] = try await self.database.write { db in
            // Persist new cover_art rows first to satisfy FK constraints.
            for art in pendingArtList {
                if let record = art.record {
                    try CoverArtRepository.save(db, record)
                }
            }

            var ctx = BatchContext()
            ctx.artistCache.reserveCapacity(capturedItems.count)
            ctx.albumCache.reserveCapacity(capturedItems.count)

            var outIDs: [Int64] = []
            outIDs.reserveCapacity(capturedItems.count)

            for item in capturedItems {
                let req = item.request
                let tags = req.tags

                // Artist lookup (deduped in-memory per batch).
                let artist = try Self.cachedFindOrCreateArtist(
                    db,
                    cache: &ctx.artistCache,
                    name: item.artistName,
                    sortName: tags.sortArtist,
                    musicbrainzID: tags.musicbrainzArtistID
                )

                // Album artist resolution.
                let albumArtistID: Int64?
                if let explicit = item.explicitAlbumArtist {
                    let albumArtist = (explicit == item.artistName)
                        ? artist
                        : try Self.cachedFindOrCreateArtist(
                            db,
                            cache: &ctx.artistCache,
                            name: explicit,
                            sortName: tags.sortAlbumArtist,
                            musicbrainzID: tags.musicbrainzAlbumArtistID
                        )
                    albumArtistID = albumArtist.id
                } else if tags.isCompilation {
                    albumArtistID = nil // Various Artists
                } else {
                    albumArtistID = artist.id
                }

                // Album lookup (deduped in-memory per batch).
                let albumKey = AlbumKey(title: item.albumTitle, albumArtistID: albumArtistID)
                var album: Album
                if let cached = ctx.albumCache[albumKey] {
                    album = cached
                } else {
                    album = try AlbumRepository.findOrCreate(db, title: item.albumTitle, albumArtistID: albumArtistID)
                    ctx.albumCache[albumKey] = album
                }

                // Cover art: embedded always wins; otherwise use sidecar if the album has none yet.
                var coverArt = item.coverArt
                if coverArt == nil, album.coverArtHash == nil {
                    let dir = req.url.deletingLastPathComponent().path
                    if let maybeArt = capturedSidecar[dir], let art = maybeArt {
                        coverArt = art
                    }
                }

                // Sync album-level metadata only when changed.
                if let albumID = album.id {
                    if let art = coverArt, album.coverArtHash != art.hash || album.coverArtPath == nil {
                        try AlbumRepository.setCoverArt(db, albumID: albumID, hash: art.hash, path: art.path)
                        album.coverArtHash = art.hash
                        album.coverArtPath = art.path
                    }
                    if let trackYear = tags.year, album.year != trackYear {
                        try AlbumRepository.setYear(db, albumID: albumID, year: trackYear)
                        album.year = trackYear
                    }
                    if let kind = tags.releaseType, !kind.isEmpty, album.releaseType != kind {
                        try AlbumRepository.setReleaseType(db, albumID: albumID, releaseType: kind)
                        album.releaseType = kind
                    }
                    ctx.albumCache[albumKey] = album
                }

                // Reuse already-fetched existingTrack when caller supplied it.
                let existing: Track?
                switch req.existing {
                case let .known(track):
                    existing = track
                case .lookup:
                    existing = try TrackRepository.fetchOne(db, fileURL: item.fileURLString)
                }

                let audioUnchanged = existing?.fileMtime == req.fileMtime
                let file = ImportedFile(
                    url: req.url,
                    bookmark: req.bookmark,
                    tags: tags,
                    fileMtime: req.fileMtime,
                    fileSize: req.fileSize
                )

                // User-edited track: refresh file-level fields only.
                if var ex = existing, ex.userEdited {
                    Self.restorePrunedLinks(on: &ex, albumID: album.id, albumArtistID: albumArtistID, artistID: artist.id)
                    let id = try Self.refreshUserEditedTrackInTx(
                        db,
                        ex,
                        file: file,
                        extendedTagsJSON: item.extendedTagsJSON,
                        audioUnchanged: audioUnchanged,
                        now: now,
                        log: logger
                    )
                    outIDs.append(id)
                    continue
                }

                let links = TrackLinks(
                    fileURLString: item.fileURLString,
                    artistID: artist.id,
                    albumArtistID: albumArtistID,
                    albumID: album.id,
                    sortKey: item.sortKey,
                    coverArtHash: coverArt?.hash,
                    extendedTagsJSON: item.extendedTagsJSON
                )
                var importedTrack = Self.makeTrack(file: file, links: links, existing: existing, now: now)
                Self.carryOverExistingState(into: &importedTrack, existing: existing, tags: tags, audioUnchanged: audioUnchanged)

                let id = try TrackRepository.upsert(db, importedTrack)
                outIDs.append(id)

                if let albumID = album.id {
                    if tags.trackTotal != nil || tags.discTotal != nil,
                       album.totalTracks != tags.trackTotal || album.totalDiscs != tags.discTotal {
                        ctx.dirtyTotalsAlbums.insert(albumID)
                    }
                    if tags.musicbrainzReleaseID != nil || tags.musicbrainzReleaseGroupID != nil,
                       album.musicbrainzReleaseID != tags.musicbrainzReleaseID
                       || album.musicbrainzReleaseGroupID != tags.musicbrainzReleaseGroupID {
                        ctx.dirtyMBIDAlbums.insert(albumID)
                    }
                }

                if let lyrics = item.lyricsRecord {
                    let record = Lyrics(
                        trackID: id,
                        lyricsText: lyrics.text,
                        isSynced: lyrics.isSynced,
                        source: "embedded"
                    )
                    try LyricsRepository.save(db, record)
                }
            }

            // Roll up totals and MusicBrainz IDs ONCE per affected album per batch.
            for albumID in ctx.dirtyTotalsAlbums {
                try AlbumRepository.recomputeTotals(db, albumID: albumID)
            }
            for albumID in ctx.dirtyMBIDAlbums {
                try AlbumRepository.recomputeMusicBrainzIDs(db, albumID: albumID)
            }

            return outIDs
        }

        // Step 3: Update cover art cache only after the DB transaction commits.
        if !pendingArtList.isEmpty {
            await self.coverArtCache.recordPersisted(pendingArtList)
        }
        return ids
    }

    // MARK: - Transaction helpers

    private static func cachedFindOrCreateArtist(
        _ db: GRDB.Database,
        cache: inout [String: Artist],
        name: String,
        sortName: String?,
        musicbrainzID: String?
    ) throws -> Artist {
        if let existing = cache[name] {
            let taggedSort = sortName.flatMap { $0.isEmpty ? nil : $0 }
            let taggedMBID = musicbrainzID.flatMap { $0.isEmpty ? nil : $0 }
            let needsMBIDUpdate = taggedMBID != nil && (
                existing.musicbrainzArtistID == nil
                || existing.musicbrainzIDSource != Artist.MBIDSource.tag.rawValue
            ) && (
                existing.musicbrainzArtistID != taggedMBID
                || existing.musicbrainzIDSource != Artist.MBIDSource.tag.rawValue
            )
            let needsSortUpdate = (taggedSort != nil && existing.sortName != taggedSort)
            if !needsMBIDUpdate && !needsSortUpdate {
                return existing
            }
        }
        let artist = try ArtistRepository.findOrCreate(
            db,
            name: name,
            sortName: sortName,
            musicbrainzID: musicbrainzID
        )
        cache[name] = artist
        return artist
    }

    /// Zero-allocation check matching `LRCParser`'s `\[(\d{1,3}):(\d{2})\.(\d{2,3})\]`
    /// timestamp pattern directly over UTF-8 bytes.
    private static func hasLRCTimestamp(_ text: String) -> Bool {
        text.utf8.withContiguousStorageIfAvailable { buf -> Bool in
            let count = buf.count
            guard let base = buf.baseAddress else { return false }
            var i = 0
            while i < count {
                if base[i] == 0x5B { // '['
                    var j = i + 1
                    var minDigits = 0
                    while j < count && minDigits < 3 && base[j] >= 0x30 && base[j] <= 0x39 {
                        j += 1
                        minDigits += 1
                    }
                    if minDigits >= 1 && j + 5 < count && base[j] == 0x3A { // ':'
                        j += 1
                        if base[j] >= 0x30 && base[j] <= 0x39
                            && base[j + 1] >= 0x30 && base[j + 1] <= 0x39
                            && base[j + 2] == 0x2E { // '.'
                            j += 3
                            var fracDigits = 0
                            while j < count && fracDigits < 3 && base[j] >= 0x30 && base[j] <= 0x39 {
                                j += 1
                                fracDigits += 1
                            }
                            if fracDigits >= 2 && j < count && base[j] == 0x5D { // ']'
                                return true
                            }
                        }
                    }
                }
                i += 1
            }
            return false
        } ?? {
            if case .synced = LRCParser.parseDocument(text) {
                return true
            }
            return false
        }()
    }

    private static func formatSortKey(disc: Int, track: Int) -> String {
        guard disc >= 0, disc <= 99, track >= 0, track <= 9999 else {
            return String(format: "%02d.%04d", disc, track)
        }
        let bytes: [UInt8] = [
            0x30 + UInt8(disc / 10),
            0x30 + UInt8(disc % 10),
            0x2E, // '.'
            0x30 + UInt8((track / 1000) % 10),
            0x30 + UInt8((track / 100) % 10),
            0x30 + UInt8((track / 10) % 10),
            0x30 + UInt8(track % 10),
        ]
        return String(decoding: bytes, as: UTF8.self)
    }

    // MARK: - Import steps

    /// The file-level inputs of one import, grouped so the helpers below take
    /// one value in place of five.
    private struct ImportedFile {
        let url: URL
        let bookmark: Data?
        let tags: TrackTags
        let fileMtime: Int64
        let fileSize: Int64
    }

    /// The values `importTrack` resolved before it builds the track row.
    private struct TrackLinks {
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
    private static func restorePrunedLinks(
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

    /// Updates the file-level fields of a track whose tags the user edited
    /// inside an open transaction, leaving tag-owned columns alone.
    private static func refreshUserEditedTrackInTx(
        _ db: GRDB.Database,
        _ ex: Track,
        file: ImportedFile,
        extendedTagsJSON: String?,
        audioUnchanged: Bool,
        now: Int64,
        log: AppLogger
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
        if let json = extendedTagsJSON {
            updated.extendedTags = json
        }
        updated.updatedAt = now
        updated.disabled = false
        if !audioUnchanged {
            updated.clearProvenance()
        }
        try TrackRepository.update(db, updated)
        log.debug("track.user_edited_skip", ["url": file.url.lastPathComponent])
        return ex.id ?? 0
    }

    /// Builds the track row from the file and its tags. The play statistics
    /// and the other preserved state are set by `carryOverExistingState`.
    private static func makeTrack(file: ImportedFile, links: TrackLinks, existing: Track?, now: Int64) -> Track {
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
    private static func carryOverExistingState(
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
