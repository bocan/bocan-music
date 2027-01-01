import Foundation
import GRDB

/// A music track row in the `tracks` table.
///
/// All timestamp columns (`added_at`, `updated_at`, `last_played_at`) are stored as
/// Unix epoch seconds (`Int64`).  `rating` is 0–100 for future half-star UI support.
/// `file_url` is stored as a Unicode-normalised (`precomposedStringWithCanonicalMapping`)
/// string to avoid phantom duplicates on APFS.
///
/// ## Memory layout
///
/// Hot fields displayed in tables, sorting, and playback queues are tightly packed
/// inline using `Int32` scalars, sentinel-encoded optionals, a 16-bit `flags`
/// bitfield, and a 1-byte `fileFormat` tag (`MemoryLayout<Track>.stride` = 200 B,
/// down from ~768 B). Rarely populated or blob fields (`fileBookmark`, `extendedTags`,
/// `acoustidFingerprint`, MBIDs, ReplayGain, provenance, etc.) live in a Copy-on-Write
/// `ColdStorage?` box that stays `nil` (0 B heap) whenever those fields are absent.
public struct Track: Codable, Equatable, FetchableRecord, MutablePersistableRecord, Sendable {
    // MARK: - Table

    /// The database table name.
    public static let databaseTableName = "tracks"

    // MARK: - Internal compact storage

    // Scalar fields are compactly stored as Int32 and clamped on write.
    // Optional Int fields use Int32.min as nil; optional Int64 fields use
    // Int64.min as nil. Values outside those ranges are not lossless.
    static let nilInt64 = Int64.min
    static let nilInt32 = Int32.min

    // Bit positions inside `rawFlags`:
    //   bit 0: loved
    //   bit 1: excludedFromShuffle
    //   bit 2: disabled
    //   bit 3: userEdited
    //   bit 4: needsConflictReview
    //   bits 5..6: isLossless tri-state (0 = nil, 1 = false, 2 = true)
    //   bits 7..8: provenanceSuspected tri-state (0 = nil, 1 = false, 2 = true)
    static let flagLoved: UInt16 = 1 << 0
    static let flagExcludedFromShuffle: UInt16 = 1 << 1
    static let flagDisabled: UInt16 = 1 << 2
    static let flagUserEdited: UInt16 = 1 << 3
    static let flagNeedsConflictReview: UInt16 = 1 << 4
    static let losslessShift: UInt16 = 5
    static let provenanceShift: UInt16 = 7

    static let commonFormats: [String] = [
        "", "flac", "mp3", "m4a", "aac", "alac", "wav", "aiff",
        "aif", "ogg", "opus", "dsf", "dff", "wv", "ape", "FLAC",
    ]

    static let customFormatTag: UInt8 = 0xFF

    /// Copy-on-Write storage for rarely populated / heavy optional fields.
    /// Value semantics are preserved by cloning whenever `!isKnownUniquelyReferenced`.
    final class ColdStorage: Equatable, @unchecked Sendable {
        var fileBookmark: Data?
        var customFileFormat: String?
        var yearText: String?
        var composer: String?
        var bpm: Double?
        var key: String?
        var isrc: String?
        var musicbrainzTrackID: String?
        var musicbrainzRecordingID: String?
        var acoustidFingerprint: String?
        var acoustidID: String?
        var musicbrainzArtistID: String?
        var musicbrainzAlbumArtistID: String?
        var musicbrainzReleaseID: String?
        var musicbrainzReleaseGroupID: String?
        var replaygainTrackGain: Double?
        var replaygainTrackPeak: Double?
        var replaygainAlbumGain: Double?
        var replaygainAlbumPeak: Double?
        var provenanceConfidence: Double?
        var provenanceShelfHz: Int?
        var provenanceAnalysedAt: Int64?
        var skipAfterSeconds: Double?
        var filePathDisplay: String?
        var contentHash: String?
        var albumTrackSortKey: String?
        var coverArtHash: String?
        var extendedTags: String?

        init() {}

        func copy() -> ColdStorage {
            let c = ColdStorage()
            c.fileBookmark = self.fileBookmark
            c.customFileFormat = self.customFileFormat
            c.yearText = self.yearText
            c.composer = self.composer
            c.bpm = self.bpm
            c.key = self.key
            c.isrc = self.isrc
            c.musicbrainzTrackID = self.musicbrainzTrackID
            c.musicbrainzRecordingID = self.musicbrainzRecordingID
            c.acoustidFingerprint = self.acoustidFingerprint
            c.acoustidID = self.acoustidID
            c.musicbrainzArtistID = self.musicbrainzArtistID
            c.musicbrainzAlbumArtistID = self.musicbrainzAlbumArtistID
            c.musicbrainzReleaseID = self.musicbrainzReleaseID
            c.musicbrainzReleaseGroupID = self.musicbrainzReleaseGroupID
            c.replaygainTrackGain = self.replaygainTrackGain
            c.replaygainTrackPeak = self.replaygainTrackPeak
            c.replaygainAlbumGain = self.replaygainAlbumGain
            c.replaygainAlbumPeak = self.replaygainAlbumPeak
            c.provenanceConfidence = self.provenanceConfidence
            c.provenanceShelfHz = self.provenanceShelfHz
            c.provenanceAnalysedAt = self.provenanceAnalysedAt
            c.skipAfterSeconds = self.skipAfterSeconds
            c.filePathDisplay = self.filePathDisplay
            c.contentHash = self.contentHash
            c.albumTrackSortKey = self.albumTrackSortKey
            c.coverArtHash = self.coverArtHash
            c.extendedTags = self.extendedTags
            return c
        }

        var isEmpty: Bool {
            self.fileBookmark == nil
                && self.customFileFormat == nil
                && self.yearText == nil
                && self.composer == nil
                && self.bpm == nil
                && self.key == nil
                && self.isrc == nil
                && self.musicbrainzTrackID == nil
                && self.musicbrainzRecordingID == nil
                && self.acoustidFingerprint == nil
                && self.acoustidID == nil
                && self.musicbrainzArtistID == nil
                && self.musicbrainzAlbumArtistID == nil
                && self.musicbrainzReleaseID == nil
                && self.musicbrainzReleaseGroupID == nil
                && self.replaygainTrackGain == nil
                && self.replaygainTrackPeak == nil
                && self.replaygainAlbumGain == nil
                && self.replaygainAlbumPeak == nil
                && self.provenanceConfidence == nil
                && self.provenanceShelfHz == nil
                && self.provenanceAnalysedAt == nil
                && self.skipAfterSeconds == nil
                && self.filePathDisplay == nil
                && self.contentHash == nil
                && self.albumTrackSortKey == nil
                && self.coverArtHash == nil
                && self.extendedTags == nil
        }

        static func == (lhs: ColdStorage, rhs: ColdStorage) -> Bool {
            lhs.fileBookmark == rhs.fileBookmark
                && lhs.customFileFormat == rhs.customFileFormat
                && lhs.yearText == rhs.yearText
                && lhs.composer == rhs.composer
                && lhs.bpm == rhs.bpm
                && lhs.key == rhs.key
                && lhs.isrc == rhs.isrc
                && lhs.musicbrainzTrackID == rhs.musicbrainzTrackID
                && lhs.musicbrainzRecordingID == rhs.musicbrainzRecordingID
                && lhs.acoustidFingerprint == rhs.acoustidFingerprint
                && lhs.acoustidID == rhs.acoustidID
                && lhs.musicbrainzArtistID == rhs.musicbrainzArtistID
                && lhs.musicbrainzAlbumArtistID == rhs.musicbrainzAlbumArtistID
                && lhs.musicbrainzReleaseID == rhs.musicbrainzReleaseID
                && lhs.musicbrainzReleaseGroupID == rhs.musicbrainzReleaseGroupID
                && lhs.replaygainTrackGain == rhs.replaygainTrackGain
                && lhs.replaygainTrackPeak == rhs.replaygainTrackPeak
                && lhs.replaygainAlbumGain == rhs.replaygainAlbumGain
                && lhs.replaygainAlbumPeak == rhs.replaygainAlbumPeak
                && lhs.provenanceConfidence == rhs.provenanceConfidence
                && lhs.provenanceShelfHz == rhs.provenanceShelfHz
                && lhs.provenanceAnalysedAt == rhs.provenanceAnalysedAt
                && lhs.skipAfterSeconds == rhs.skipAfterSeconds
                && lhs.filePathDisplay == rhs.filePathDisplay
                && lhs.contentHash == rhs.contentHash
                && lhs.albumTrackSortKey == rhs.albumTrackSortKey
                && lhs.coverArtHash == rhs.coverArtHash
                && lhs.extendedTags == rhs.extendedTags
        }
    }

    // Tightly packed inline fields (ordered 8B -> 4B -> 2B -> 1B to eliminate padding).
    var rawID: Int64
    var rawArtistID: Int64
    var rawAlbumArtistID: Int64
    var rawAlbumID: Int64
    public var fileSize: Int64
    public var fileMtime: Int64
    var rawLastPlayedAt: Int64
    public var addedAt: Int64
    public var updatedAt: Int64
    public var duration: Double
    public var playDurationTotal: Double
    public var fileURL: String
    public var title: String?
    public var genre: String?
    var coldStorage: ColdStorage?
    var rawSampleRate: Int32
    var rawBitDepth: Int32
    var rawBitrate: Int32
    var rawChannelCount: Int32
    var rawTrackNumber: Int32
    var rawTrackTotal: Int32
    var rawDiscNumber: Int32
    var rawDiscTotal: Int32
    var rawYear: Int32
    var rawPlayCount: Int32
    var rawSkipCount: Int32
    var rawRating: Int32
    var rawFlags: UInt16
    var rawFileFormatTag: UInt8

    // MARK: - CoW helper

    @inline(__always)
    mutating func ensureUniqueCold() -> ColdStorage {
        if self.coldStorage == nil {
            self.coldStorage = ColdStorage()
        }
        if !isKnownUniquelyReferenced(&self.coldStorage),
           let current = self.coldStorage {
            let cloned = current.copy()
            self.coldStorage = cloned
            return cloned
        }
        guard let current = self.coldStorage else { return ColdStorage() }
        return current
    }

    @inline(__always)
    static func encodeFormatTag(_ format: String) -> UInt8 {
        self.commonFormats.firstIndex(of: format).map { UInt8($0) } ?? self.customFormatTag
    }

    @inline(__always)
    static func decodeTriState(_ flags: UInt16, shift: UInt16) -> Bool? {
        switch (flags >> shift) & 0x3 {
        case 1:
            false

        case 2:
            true

        default:
            nil
        }
    }

    @inline(__always)
    static func encodeTriState(_ value: Bool?, into flags: inout UInt16, shift: UInt16) {
        flags &= ~(UInt16(0x3) << shift)
        if let value {
            flags |= UInt16(value ? 2 : 1) << shift
        }
    }

    @inline(__always)
    static func optInt32(_ value: Int?) -> Int32 {
        value.map { Int32(clamping: $0) } ?? self.nilInt32
    }

    @inline(__always)
    static func optInt(_ raw: Int32) -> Int? {
        raw == self.nilInt32 ? nil : Int(raw)
    }

    // MARK: - Init

    // swiftlint:disable function_default_parameter_at_end function_body_length
    public init(
        id: Int64? = nil,
        fileURL: String,
        fileBookmark: Data? = nil,
        fileSize: Int64 = 0,
        fileMtime: Int64 = 0,
        fileFormat: String = "",
        duration: Double = 0,
        sampleRate: Int? = nil,
        bitDepth: Int? = nil,
        bitrate: Int? = nil,
        channelCount: Int? = nil,
        isLossless: Bool? = nil,
        title: String? = nil,
        artistID: Int64? = nil,
        albumArtistID: Int64? = nil,
        albumID: Int64? = nil,
        trackNumber: Int? = nil,
        trackTotal: Int? = nil,
        discNumber: Int? = nil,
        discTotal: Int? = nil,
        year: Int? = nil,
        yearText: String? = nil,
        genre: String? = nil,
        composer: String? = nil,
        bpm: Double? = nil,
        key: String? = nil,
        isrc: String? = nil,
        musicbrainzTrackID: String? = nil,
        musicbrainzRecordingID: String? = nil,
        acoustidFingerprint: String? = nil,
        acoustidID: String? = nil,
        musicbrainzArtistID: String? = nil,
        musicbrainzAlbumArtistID: String? = nil,
        musicbrainzReleaseID: String? = nil,
        musicbrainzReleaseGroupID: String? = nil,
        replaygainTrackGain: Double? = nil,
        replaygainTrackPeak: Double? = nil,
        replaygainAlbumGain: Double? = nil,
        replaygainAlbumPeak: Double? = nil,
        provenanceSuspected: Bool? = nil,
        provenanceConfidence: Double? = nil,
        provenanceShelfHz: Int? = nil,
        provenanceAnalysedAt: Int64? = nil,
        playCount: Int = 0,
        skipCount: Int = 0,
        lastPlayedAt: Int64? = nil,
        rating: Int = 0,
        loved: Bool = false,
        excludedFromShuffle: Bool = false,
        playDurationTotal: Double = 0,
        skipAfterSeconds: Double? = nil,
        filePathDisplay: String? = nil,
        contentHash: String? = nil,
        disabled: Bool = false,
        userEdited: Bool = false,
        needsConflictReview: Bool = false,
        albumTrackSortKey: String? = nil,
        coverArtHash: String? = nil,
        extendedTags: String? = nil,
        addedAt: Int64,
        updatedAt: Int64
    ) {
        self.rawID = id ?? Self.nilInt64
        self.rawArtistID = artistID ?? Self.nilInt64
        self.rawAlbumArtistID = albumArtistID ?? Self.nilInt64
        self.rawAlbumID = albumID ?? Self.nilInt64
        self.fileSize = fileSize
        self.fileMtime = fileMtime
        self.rawLastPlayedAt = lastPlayedAt ?? Self.nilInt64
        self.addedAt = addedAt
        self.updatedAt = updatedAt
        self.duration = duration
        self.playDurationTotal = playDurationTotal
        self.fileURL = fileURL
        self.title = title
        self.genre = genre
        self.rawSampleRate = Self.optInt32(sampleRate)
        self.rawBitDepth = Self.optInt32(bitDepth)
        self.rawBitrate = Self.optInt32(bitrate)
        self.rawChannelCount = Self.optInt32(channelCount)
        self.rawTrackNumber = Self.optInt32(trackNumber)
        self.rawTrackTotal = Self.optInt32(trackTotal)
        self.rawDiscNumber = Self.optInt32(discNumber)
        self.rawDiscTotal = Self.optInt32(discTotal)
        self.rawYear = Self.optInt32(year)
        self.rawPlayCount = Int32(clamping: playCount)
        self.rawSkipCount = Int32(clamping: skipCount)
        self.rawRating = Int32(clamping: rating)

        var flags: UInt16 = 0
        if loved {
            flags |= Self.flagLoved
        }
        if excludedFromShuffle {
            flags |= Self.flagExcludedFromShuffle
        }
        if disabled {
            flags |= Self.flagDisabled
        }
        if userEdited {
            flags |= Self.flagUserEdited
        }
        if needsConflictReview {
            flags |= Self.flagNeedsConflictReview
        }
        Self.encodeTriState(isLossless, into: &flags, shift: Self.losslessShift)
        Self.encodeTriState(provenanceSuspected, into: &flags, shift: Self.provenanceShift)
        self.rawFlags = flags

        let formatTag = Self.encodeFormatTag(fileFormat)
        self.rawFileFormatTag = formatTag
        let customFormat: String? = formatTag == Self.customFormatTag ? fileFormat : nil

        let needsCold = fileBookmark != nil
            || customFormat != nil
            || yearText != nil
            || composer != nil
            || bpm != nil
            || key != nil
            || isrc != nil
            || musicbrainzTrackID != nil
            || musicbrainzRecordingID != nil
            || acoustidFingerprint != nil
            || acoustidID != nil
            || musicbrainzArtistID != nil
            || musicbrainzAlbumArtistID != nil
            || musicbrainzReleaseID != nil
            || musicbrainzReleaseGroupID != nil
            || replaygainTrackGain != nil
            || replaygainTrackPeak != nil
            || replaygainAlbumGain != nil
            || replaygainAlbumPeak != nil
            || provenanceConfidence != nil
            || provenanceShelfHz != nil
            || provenanceAnalysedAt != nil
            || skipAfterSeconds != nil
            || filePathDisplay != nil
            || contentHash != nil
            || albumTrackSortKey != nil
            || coverArtHash != nil
            || extendedTags != nil

        if needsCold {
            let c = ColdStorage()
            c.fileBookmark = fileBookmark
            c.customFileFormat = customFormat
            c.yearText = yearText
            c.composer = composer
            c.bpm = bpm
            c.key = key
            c.isrc = isrc
            c.musicbrainzTrackID = musicbrainzTrackID
            c.musicbrainzRecordingID = musicbrainzRecordingID
            c.acoustidFingerprint = acoustidFingerprint
            c.acoustidID = acoustidID
            c.musicbrainzArtistID = musicbrainzArtistID
            c.musicbrainzAlbumArtistID = musicbrainzAlbumArtistID
            c.musicbrainzReleaseID = musicbrainzReleaseID
            c.musicbrainzReleaseGroupID = musicbrainzReleaseGroupID
            c.replaygainTrackGain = replaygainTrackGain
            c.replaygainTrackPeak = replaygainTrackPeak
            c.replaygainAlbumGain = replaygainAlbumGain
            c.replaygainAlbumPeak = replaygainAlbumPeak
            c.provenanceConfidence = provenanceConfidence
            c.provenanceShelfHz = provenanceShelfHz
            c.provenanceAnalysedAt = provenanceAnalysedAt
            c.skipAfterSeconds = skipAfterSeconds
            c.filePathDisplay = filePathDisplay
            c.contentHash = contentHash
            c.albumTrackSortKey = albumTrackSortKey
            c.coverArtHash = coverArtHash
            c.extendedTags = extendedTags
            self.coldStorage = c
        } else {
            self.coldStorage = nil
        }
    }

    // swiftlint:enable function_default_parameter_at_end function_body_length
}
