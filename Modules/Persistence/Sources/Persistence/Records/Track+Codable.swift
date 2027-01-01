import Foundation
import GRDB

extension Track {
    // MARK: - Equatable

    /// Compares two tracks including normalized copy-on-write cold storage.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.rawID == rhs.rawID,
              lhs.rawArtistID == rhs.rawArtistID,
              lhs.rawAlbumArtistID == rhs.rawAlbumArtistID,
              lhs.rawAlbumID == rhs.rawAlbumID,
              lhs.fileSize == rhs.fileSize,
              lhs.fileMtime == rhs.fileMtime,
              lhs.rawLastPlayedAt == rhs.rawLastPlayedAt,
              lhs.addedAt == rhs.addedAt,
              lhs.updatedAt == rhs.updatedAt,
              lhs.duration == rhs.duration,
              lhs.playDurationTotal == rhs.playDurationTotal,
              lhs.rawSampleRate == rhs.rawSampleRate,
              lhs.rawBitDepth == rhs.rawBitDepth,
              lhs.rawBitrate == rhs.rawBitrate,
              lhs.rawChannelCount == rhs.rawChannelCount,
              lhs.rawTrackNumber == rhs.rawTrackNumber,
              lhs.rawTrackTotal == rhs.rawTrackTotal,
              lhs.rawDiscNumber == rhs.rawDiscNumber,
              lhs.rawDiscTotal == rhs.rawDiscTotal,
              lhs.rawYear == rhs.rawYear,
              lhs.rawPlayCount == rhs.rawPlayCount,
              lhs.rawSkipCount == rhs.rawSkipCount,
              lhs.rawRating == rhs.rawRating,
              lhs.rawFlags == rhs.rawFlags,
              lhs.rawFileFormatTag == rhs.rawFileFormatTag,
              lhs.fileURL == rhs.fileURL,
              lhs.title == rhs.title,
              lhs.genre == rhs.genre else { return false }

        switch (lhs.coldStorage, rhs.coldStorage) {
        case (nil, nil):
            return true

        case let (l?, nil):
            return l.isEmpty

        case let (nil, r?):
            return r.isEmpty

        case let (l?, r?):
            return l == r
        }
    }

    // MARK: - Codable

    /// Decodes a track from its column-keyed representation.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self = try Self.decodeCore(from: c)
        try Self.decodeMetadata(from: c, into: &self)
        try Self.decodeAnalytics(from: c, into: &self)
    }

    private static func decodeCore(from c: KeyedDecodingContainer<CodingKeys>) throws -> Self {
        try Self(
            id: c.decodeIfPresent(Int64.self, forKey: .id),
            fileURL: c.decode(String.self, forKey: .fileURL),
            fileBookmark: c.decodeIfPresent(Data.self, forKey: .fileBookmark),
            fileSize: c.decode(Int64.self, forKey: .fileSize),
            fileMtime: c.decode(Int64.self, forKey: .fileMtime),
            fileFormat: c.decode(String.self, forKey: .fileFormat),
            duration: c.decode(Double.self, forKey: .duration),
            sampleRate: c.decodeIfPresent(Int.self, forKey: .sampleRate),
            bitDepth: c.decodeIfPresent(Int.self, forKey: .bitDepth),
            bitrate: c.decodeIfPresent(Int.self, forKey: .bitrate),
            channelCount: c.decodeIfPresent(Int.self, forKey: .channelCount),
            isLossless: c.decodeIfPresent(Bool.self, forKey: .isLossless),
            title: c.decodeIfPresent(String.self, forKey: .title),
            artistID: c.decodeIfPresent(Int64.self, forKey: .artistID),
            albumArtistID: c.decodeIfPresent(Int64.self, forKey: .albumArtistID),
            albumID: c.decodeIfPresent(Int64.self, forKey: .albumID),
            trackNumber: c.decodeIfPresent(Int.self, forKey: .trackNumber),
            trackTotal: c.decodeIfPresent(Int.self, forKey: .trackTotal),
            discNumber: c.decodeIfPresent(Int.self, forKey: .discNumber),
            discTotal: c.decodeIfPresent(Int.self, forKey: .discTotal),
            year: c.decodeIfPresent(Int.self, forKey: .year),
            genre: c.decodeIfPresent(String.self, forKey: .genre),
            playCount: c.decode(Int.self, forKey: .playCount),
            skipCount: c.decode(Int.self, forKey: .skipCount),
            lastPlayedAt: c.decodeIfPresent(Int64.self, forKey: .lastPlayedAt),
            rating: c.decode(Int.self, forKey: .rating),
            loved: c.decode(Bool.self, forKey: .loved),
            excludedFromShuffle: c.decode(Bool.self, forKey: .excludedFromShuffle),
            playDurationTotal: c.decode(Double.self, forKey: .playDurationTotal),
            disabled: c.decode(Bool.self, forKey: .disabled),
            userEdited: c.decode(Bool.self, forKey: .userEdited),
            needsConflictReview: c.decode(Bool.self, forKey: .needsConflictReview),
            addedAt: c.decode(Int64.self, forKey: .addedAt),
            updatedAt: c.decode(Int64.self, forKey: .updatedAt)
        )
    }

    private static func decodeMetadata(from c: KeyedDecodingContainer<CodingKeys>, into track: inout Self) throws {
        track.yearText = try c.decodeIfPresent(String.self, forKey: .yearText)
        track.composer = try c.decodeIfPresent(String.self, forKey: .composer)
        track.bpm = try c.decodeIfPresent(Double.self, forKey: .bpm)
        track.key = try c.decodeIfPresent(String.self, forKey: .key)
        track.isrc = try c.decodeIfPresent(String.self, forKey: .isrc)
        track.musicbrainzTrackID = try c.decodeIfPresent(String.self, forKey: .musicbrainzTrackID)
        track.musicbrainzRecordingID = try c.decodeIfPresent(String.self, forKey: .musicbrainzRecordingID)
        track.acoustidFingerprint = try c.decodeIfPresent(String.self, forKey: .acoustidFingerprint)
        track.acoustidID = try c.decodeIfPresent(String.self, forKey: .acoustidID)
        track.musicbrainzArtistID = try c.decodeIfPresent(String.self, forKey: .musicbrainzArtistID)
        track.musicbrainzAlbumArtistID = try c.decodeIfPresent(String.self, forKey: .musicbrainzAlbumArtistID)
        track.musicbrainzReleaseID = try c.decodeIfPresent(String.self, forKey: .musicbrainzReleaseID)
        track.musicbrainzReleaseGroupID = try c.decodeIfPresent(String.self, forKey: .musicbrainzReleaseGroupID)
        track.skipAfterSeconds = try c.decodeIfPresent(Double.self, forKey: .skipAfterSeconds)
        track.filePathDisplay = try c.decodeIfPresent(String.self, forKey: .filePathDisplay)
        track.contentHash = try c.decodeIfPresent(String.self, forKey: .contentHash)
        track.albumTrackSortKey = try c.decodeIfPresent(String.self, forKey: .albumTrackSortKey)
        track.coverArtHash = try c.decodeIfPresent(String.self, forKey: .coverArtHash)
        track.extendedTags = try c.decodeIfPresent(String.self, forKey: .extendedTags)
    }

    private static func decodeAnalytics(from c: KeyedDecodingContainer<CodingKeys>, into track: inout Self) throws {
        track.replaygainTrackGain = try c.decodeIfPresent(Double.self, forKey: .replaygainTrackGain)
        track.replaygainTrackPeak = try c.decodeIfPresent(Double.self, forKey: .replaygainTrackPeak)
        track.replaygainAlbumGain = try c.decodeIfPresent(Double.self, forKey: .replaygainAlbumGain)
        track.replaygainAlbumPeak = try c.decodeIfPresent(Double.self, forKey: .replaygainAlbumPeak)
        track.provenanceSuspected = try c.decodeIfPresent(Bool.self, forKey: .provenanceSuspected)
        track.provenanceConfidence = try c.decodeIfPresent(Double.self, forKey: .provenanceConfidence)
        track.provenanceShelfHz = try c.decodeIfPresent(Int.self, forKey: .provenanceShelfHz)
        track.provenanceAnalysedAt = try c.decodeIfPresent(Int64.self, forKey: .provenanceAnalysedAt)
    }

    /// Encodes a track into its column-keyed representation.
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try self.encodeCore(into: &c)
        try self.encodeMetadata(into: &c)
        try self.encodeAnalytics(into: &c)
    }

    private func encodeCore(into c: inout KeyedEncodingContainer<CodingKeys>) throws {
        try c.encodeIfPresent(self.id, forKey: .id)
        try c.encode(self.fileURL, forKey: .fileURL)
        try c.encodeIfPresent(self.fileBookmark, forKey: .fileBookmark)
        try c.encode(self.fileSize, forKey: .fileSize)
        try c.encode(self.fileMtime, forKey: .fileMtime)
        try c.encode(self.fileFormat, forKey: .fileFormat)
        try c.encode(self.duration, forKey: .duration)
        try c.encodeIfPresent(self.sampleRate, forKey: .sampleRate)
        try c.encodeIfPresent(self.bitDepth, forKey: .bitDepth)
        try c.encodeIfPresent(self.bitrate, forKey: .bitrate)
        try c.encodeIfPresent(self.channelCount, forKey: .channelCount)
        try c.encodeIfPresent(self.isLossless, forKey: .isLossless)
        try c.encodeIfPresent(self.title, forKey: .title)
        try c.encodeIfPresent(self.artistID, forKey: .artistID)
        try c.encodeIfPresent(self.albumArtistID, forKey: .albumArtistID)
        try c.encodeIfPresent(self.albumID, forKey: .albumID)
        try c.encodeIfPresent(self.trackNumber, forKey: .trackNumber)
        try c.encodeIfPresent(self.trackTotal, forKey: .trackTotal)
        try c.encodeIfPresent(self.discNumber, forKey: .discNumber)
        try c.encodeIfPresent(self.discTotal, forKey: .discTotal)
        try c.encodeIfPresent(self.year, forKey: .year)
        try c.encodeIfPresent(self.genre, forKey: .genre)
        try c.encode(self.playCount, forKey: .playCount)
        try c.encode(self.skipCount, forKey: .skipCount)
        try c.encodeIfPresent(self.lastPlayedAt, forKey: .lastPlayedAt)
        try c.encode(self.rating, forKey: .rating)
        try c.encode(self.loved, forKey: .loved)
        try c.encode(self.excludedFromShuffle, forKey: .excludedFromShuffle)
        try c.encode(self.playDurationTotal, forKey: .playDurationTotal)
        try c.encode(self.disabled, forKey: .disabled)
        try c.encode(self.userEdited, forKey: .userEdited)
        try c.encode(self.needsConflictReview, forKey: .needsConflictReview)
        try c.encode(self.addedAt, forKey: .addedAt)
        try c.encode(self.updatedAt, forKey: .updatedAt)
    }

    private func encodeMetadata(into c: inout KeyedEncodingContainer<CodingKeys>) throws {
        try c.encodeIfPresent(self.yearText, forKey: .yearText)
        try c.encodeIfPresent(self.composer, forKey: .composer)
        try c.encodeIfPresent(self.bpm, forKey: .bpm)
        try c.encodeIfPresent(self.key, forKey: .key)
        try c.encodeIfPresent(self.isrc, forKey: .isrc)
        try c.encodeIfPresent(self.musicbrainzTrackID, forKey: .musicbrainzTrackID)
        try c.encodeIfPresent(self.musicbrainzRecordingID, forKey: .musicbrainzRecordingID)
        try c.encodeIfPresent(self.acoustidFingerprint, forKey: .acoustidFingerprint)
        try c.encodeIfPresent(self.acoustidID, forKey: .acoustidID)
        try c.encodeIfPresent(self.musicbrainzArtistID, forKey: .musicbrainzArtistID)
        try c.encodeIfPresent(self.musicbrainzAlbumArtistID, forKey: .musicbrainzAlbumArtistID)
        try c.encodeIfPresent(self.musicbrainzReleaseID, forKey: .musicbrainzReleaseID)
        try c.encodeIfPresent(self.musicbrainzReleaseGroupID, forKey: .musicbrainzReleaseGroupID)
        try c.encodeIfPresent(self.skipAfterSeconds, forKey: .skipAfterSeconds)
        try c.encodeIfPresent(self.filePathDisplay, forKey: .filePathDisplay)
        try c.encodeIfPresent(self.contentHash, forKey: .contentHash)
        try c.encodeIfPresent(self.albumTrackSortKey, forKey: .albumTrackSortKey)
        try c.encodeIfPresent(self.coverArtHash, forKey: .coverArtHash)
        try c.encodeIfPresent(self.extendedTags, forKey: .extendedTags)
    }

    private func encodeAnalytics(into c: inout KeyedEncodingContainer<CodingKeys>) throws {
        try c.encodeIfPresent(self.replaygainTrackGain, forKey: .replaygainTrackGain)
        try c.encodeIfPresent(self.replaygainTrackPeak, forKey: .replaygainTrackPeak)
        try c.encodeIfPresent(self.replaygainAlbumGain, forKey: .replaygainAlbumGain)
        try c.encodeIfPresent(self.replaygainAlbumPeak, forKey: .replaygainAlbumPeak)
        try c.encodeIfPresent(self.provenanceSuspected, forKey: .provenanceSuspected)
        try c.encodeIfPresent(self.provenanceConfidence, forKey: .provenanceConfidence)
        try c.encodeIfPresent(self.provenanceShelfHz, forKey: .provenanceShelfHz)
        try c.encodeIfPresent(self.provenanceAnalysedAt, forKey: .provenanceAnalysedAt)
    }

    // MARK: - GRDB

    /// Captures the auto-incremented row ID after insertion.
    public mutating func didInsert(_ inserted: InsertionSuccess) {
        self.id = inserted.rowID
    }

    // MARK: - Provenance

    /// Nulls all four provenance columns (ADR-075). The scanner calls this
    /// whenever the file's bytes changed, so a replaced file is never judged
    /// by its predecessor's spectrum.
    public mutating func clearProvenance() {
        self.provenanceSuspected = nil
        self.provenanceConfidence = nil
        self.provenanceShelfHz = nil
        self.provenanceAnalysedAt = nil
    }

    /// Copies the provenance verdict from `other`. The scanner calls this
    /// when re-importing a file whose `file_mtime` is unchanged, so a benign
    /// rescan never discards an expensive analysis.
    public mutating func carryProvenance(from other: Self) {
        self.provenanceSuspected = other.provenanceSuspected
        self.provenanceConfidence = other.provenanceConfidence
        self.provenanceShelfHz = other.provenanceShelfHz
        self.provenanceAnalysedAt = other.provenanceAnalysedAt
    }

    // MARK: - CodingKeys (column name mapping)

    enum CodingKeys: String, CodingKey {
        case id
        case fileURL = "file_url"
        case fileBookmark = "file_bookmark"
        case fileSize = "file_size"
        case fileMtime = "file_mtime"
        case fileFormat = "file_format"
        case duration
        case sampleRate = "sample_rate"
        case bitDepth = "bit_depth"
        case bitrate
        case channelCount = "channel_count"
        case isLossless = "is_lossless"
        case title
        case artistID = "artist_id"
        case albumArtistID = "album_artist_id"
        case albumID = "album_id"
        case trackNumber = "track_number"
        case trackTotal = "track_total"
        case discNumber = "disc_number"
        case discTotal = "disc_total"
        case year
        case yearText = "year_text"
        case genre
        case composer
        case bpm
        case key
        case isrc
        case musicbrainzTrackID = "musicbrainz_track_id"
        case musicbrainzRecordingID = "musicbrainz_recording_id"
        case acoustidFingerprint = "acoustid_fingerprint"
        case acoustidID = "acoustid_id"
        case musicbrainzArtistID = "musicbrainz_artist_id"
        case musicbrainzAlbumArtistID = "musicbrainz_album_artist_id"
        case musicbrainzReleaseID = "musicbrainz_release_id"
        case musicbrainzReleaseGroupID = "musicbrainz_release_group_id"
        case replaygainTrackGain = "replaygain_track_gain"
        case replaygainTrackPeak = "replaygain_track_peak"
        case replaygainAlbumGain = "replaygain_album_gain"
        case replaygainAlbumPeak = "replaygain_album_peak"
        case provenanceSuspected = "provenance_suspected"
        case provenanceConfidence = "provenance_confidence"
        case provenanceShelfHz = "provenance_shelf_hz"
        case provenanceAnalysedAt = "provenance_analysed_at"
        case playCount = "play_count"
        case skipCount = "skip_count"
        case lastPlayedAt = "last_played_at"
        case rating
        case loved
        case excludedFromShuffle = "excluded_from_shuffle"
        case playDurationTotal = "play_duration_total"
        case skipAfterSeconds = "skip_after_seconds"
        case filePathDisplay = "file_path_display"
        case contentHash = "content_hash"
        case disabled
        case userEdited = "user_edited"
        case needsConflictReview = "needs_conflict_review"
        case albumTrackSortKey = "album_track_sort_key"
        case coverArtHash = "cover_art_hash"
        case extendedTags = "extended_tags"
        case addedAt = "added_at"
        case updatedAt = "updated_at"
    }
}

// MARK: - TrackSearchHit

/// A search result that combines a `Track` with the denormalised artist name
/// and album cover-art path obtained via a JOIN, so search result rows can
/// display artist info and artwork without additional round-trips.
public struct TrackSearchHit: FetchableRecord, Sendable {
    public let track: Track
    /// Performing-artist name, or `nil` if the track has no artist link.
    public let artistName: String?
    /// Absolute path to the album cover art, or `nil` if none is stored.
    public let coverArtPath: String?

    public init(row: Row) throws {
        self.track = try Track(row: row)
        // Aliased columns from the JOIN (prefix `srch_` avoids column-name clashes).
        self.artistName = row["srch_artist_name"]
        self.coverArtPath = row["srch_cover_art_path"]
    }
}
