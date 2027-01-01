import Foundation
import GRDB
import Metadata
import Observability
import Persistence

// MARK: - TrackImporter batch helpers

extension TrackImporter {
    static func resolveAlbumArtistID(
        _ db: GRDB.Database,
        item: PreparedItem,
        artist: Artist,
        cache: inout [String: Artist]
    ) throws -> Int64? {
        let tags = item.request.tags
        if let explicit = item.explicitAlbumArtist {
            let albumArtist = (explicit == item.artistName)
                ? artist
                : try Self.cachedFindOrCreateArtist(
                    db,
                    cache: &cache,
                    name: explicit,
                    sortName: tags.sortAlbumArtist,
                    musicbrainzID: tags.musicbrainzAlbumArtistID
                )
            return albumArtist.id
        }
        return tags.isCompilation ? nil : artist.id
    }

    static func syncAlbumMetadata(
        _ db: GRDB.Database,
        album: inout Album,
        coverArt: (hash: String, path: String)?,
        tags: TrackTags
    ) throws {
        guard let albumID = album.id else { return }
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
    }

    static func markDirtyAlbums(
        album: Album,
        tags: TrackTags,
        into ctx: inout BatchContext
    ) {
        guard let albumID = album.id else { return }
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

    static func cachedFindOrCreateArtist(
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
            if !needsMBIDUpdate, !needsSortUpdate {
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

    /// Zero-allocation check matching `LRCParser`'s timestamp pattern directly
    /// over ASCII UTF-8 bytes; non-ASCII text falls back to `LRCParser` so the
    /// two paths cannot disagree on Unicode digits.
    static func hasLRCTimestamp(_ text: String) -> Bool {
        text.utf8.withContiguousStorageIfAvailable { buf -> Bool in
            let count = buf.count
            guard let base = buf.baseAddress else { return false }
            var i = 0
            var hasNonASCII = false
            while i < count {
                if base[i] >= 0x80 {
                    hasNonASCII = true
                } else if base[i] == 0x5B, Self.matchLRCTimestamp(base, count: count, at: i) {
                    return true
                }
                i += 1
            }
            guard hasNonASCII else { return false }
            if case .synced = LRCParser.parseDocument(text) {
                return true
            }
            return false
        } ?? {
            if case .synced = LRCParser.parseDocument(text) {
                return true
            }
            return false
        }()
    }

    private static func matchLRCTimestamp(_ base: UnsafePointer<UInt8>, count: Int, at start: Int) -> Bool {
        var j = start + 1
        var minDigits = 0
        while j < count, minDigits < 3, base[j] >= 0x30, base[j] <= 0x39 {
            j += 1
            minDigits += 1
        }
        guard minDigits >= 1, j + 5 < count, base[j] == 0x3A else { return false }
        j += 1
        guard base[j] >= 0x30, base[j] <= 0x39,
              base[j + 1] >= 0x30, base[j + 1] <= 0x39,
              base[j + 2] == 0x2E else {
            return false
        }
        j += 3
        var fracDigits = 0
        while j < count, fracDigits < 3, base[j] >= 0x30, base[j] <= 0x39 {
            j += 1
            fracDigits += 1
        }
        return fracDigits >= 2 && j < count && base[j] == 0x5D
    }

    static func formatSortKey(disc: Int, track: Int) -> String {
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
        return String(bytes: bytes, encoding: .utf8) ?? String(format: "%02d.%04d", disc, track)
    }

    struct PersistEnv {
        let capturedSidecar: [String: (hash: String, path: String)?]
        let now: Int64
        let log: AppLogger
    }

    static func persistSingleItem(
        _ db: GRDB.Database,
        item: PreparedItem,
        env: PersistEnv,
        ctx: inout BatchContext
    ) throws -> Int64 {
        let req = item.request
        let tags = req.tags
        let artist = try Self.cachedFindOrCreateArtist(
            db,
            cache: &ctx.artistCache,
            name: item.artistName,
            sortName: tags.sortArtist,
            musicbrainzID: tags.musicbrainzArtistID
        )
        let albumArtistID = try Self.resolveAlbumArtistID(db, item: item, artist: artist, cache: &ctx.artistCache)
        let (album, coverArt) = try Self.resolveAlbumAndArt(
            db,
            item: item,
            albumArtistID: albumArtistID,
            sidecar: env.capturedSidecar,
            ctx: &ctx
        )
        let existing: Track? = switch req.existing {
        case let .known(track):
            track

        case .lookup:
            try TrackRepository.fetchOne(db, fileURL: item.fileURLString)
        }
        let audioUnchanged = existing?.fileMtime == req.fileMtime
        let file = ImportedFile(url: req.url, bookmark: req.bookmark, tags: tags, fileMtime: req.fileMtime, fileSize: req.fileSize)
        if var existingTrack = existing, existingTrack.userEdited {
            Self.restorePrunedLinks(on: &existingTrack, albumID: album.id, albumArtistID: albumArtistID, artistID: artist.id)
            return try Self.refreshUserEditedTrackInTx(
                db,
                existingTrack,
                file: file,
                context: UserEditRefresh(
                    extendedTagsJSON: item.extendedTagsJSON,
                    audioUnchanged: audioUnchanged,
                    now: env.now,
                    log: env.log
                )
            )
        }
        let context = UpsertContext(
            artistID: artist.id,
            albumArtistID: albumArtistID,
            album: album,
            coverArt: coverArt,
            existing: existing,
            file: file,
            env: env
        )
        return try Self.upsertNewOrUpdatedTrack(db, item: item, context: context, ctx: &ctx)
    }

    private struct UpsertContext {
        let artistID: Int64?
        let albumArtistID: Int64?
        let album: Album
        let coverArt: (hash: String, path: String)?
        let existing: Track?
        let file: ImportedFile
        let env: PersistEnv
    }

    private static func upsertNewOrUpdatedTrack(
        _ db: GRDB.Database,
        item: PreparedItem,
        context: UpsertContext,
        ctx: inout BatchContext
    ) throws -> Int64 {
        let audioUnchanged = context.existing?.fileMtime == item.request.fileMtime
        let links = TrackLinks(
            fileURLString: item.fileURLString,
            artistID: context.artistID,
            albumArtistID: context.albumArtistID,
            albumID: context.album.id,
            sortKey: item.sortKey,
            coverArtHash: context.coverArt?.hash,
            extendedTagsJSON: item.extendedTagsJSON
        )
        var importedTrack = Self.makeTrack(file: context.file, links: links, existing: context.existing, now: context.env.now)
        Self.carryOverExistingState(
            into: &importedTrack,
            existing: context.existing,
            tags: item.request.tags,
            audioUnchanged: audioUnchanged
        )
        let id = try TrackRepository.upsert(db, importedTrack)
        Self.markDirtyAlbums(album: context.album, tags: item.request.tags, into: &ctx)
        if let lyrics = item.lyricsRecord {
            try LyricsRepository.save(db, Lyrics(trackID: id, lyricsText: lyrics.text, isSynced: lyrics.isSynced, source: "embedded"))
        }
        return id
    }

    private static func resolveAlbumAndArt(
        _ db: GRDB.Database,
        item: PreparedItem,
        albumArtistID: Int64?,
        sidecar: [String: (hash: String, path: String)?],
        ctx: inout BatchContext
    ) throws -> (Album, (hash: String, path: String)?) {
        let albumKey = AlbumKey(title: item.albumTitle, albumArtistID: albumArtistID)
        var album: Album = if let cached = ctx.albumCache[albumKey] {
            cached
        } else {
            try AlbumRepository.findOrCreate(db, title: item.albumTitle, albumArtistID: albumArtistID)
        }
        var coverArt = item.coverArt
        if coverArt == nil, album.coverArtHash == nil {
            let dir = item.request.url.deletingLastPathComponent().path
            if let maybeArt = sidecar[dir], let art = maybeArt {
                coverArt = art
            }
        }
        try Self.syncAlbumMetadata(db, album: &album, coverArt: coverArt, tags: item.request.tags)
        ctx.albumCache[albumKey] = album
        return (album, coverArt)
    }
}
