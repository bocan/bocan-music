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

    private static let nilInt64: Int64 = Int64.min
    private static let nilInt32: Int32 = Int32.min

    // Bit positions inside `_flags`:
    //   bit 0: loved
    //   bit 1: excludedFromShuffle
    //   bit 2: disabled
    //   bit 3: userEdited
    //   bit 4: needsConflictReview
    //   bits 5..6: isLossless tri-state (0 = nil, 1 = false, 2 = true)
    //   bits 7..8: provenanceSuspected tri-state (0 = nil, 1 = false, 2 = true)
    private static let flagLoved: UInt16 = 1 << 0
    private static let flagExcludedFromShuffle: UInt16 = 1 << 1
    private static let flagDisabled: UInt16 = 1 << 2
    private static let flagUserEdited: UInt16 = 1 << 3
    private static let flagNeedsConflictReview: UInt16 = 1 << 4
    private static let losslessShift: UInt16 = 5
    private static let provenanceShift: UInt16 = 7

    private static let commonFormats: [String] = [
        "", "flac", "mp3", "m4a", "aac", "alac", "wav", "aiff",
        "aif", "ogg", "opus", "dsf", "dff", "wv", "ape", "FLAC",
    ]

    private static let customFormatTag: UInt8 = 0xFF

    /// Copy-on-Write storage for rarely populated / heavy optional fields.
    /// Value semantics are preserved by cloning whenever `!isKnownUniquelyReferenced`.
    private final class ColdStorage: Equatable, @unchecked Sendable {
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
            if lhs === rhs { return true }
            return lhs.fileBookmark == rhs.fileBookmark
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
    private var _id: Int64
    private var _artistID: Int64
    private var _albumArtistID: Int64
    private var _albumID: Int64
    public var fileSize: Int64
    public var fileMtime: Int64
    private var _lastPlayedAt: Int64
    public var addedAt: Int64
    public var updatedAt: Int64
    public var duration: Double
    public var playDurationTotal: Double
    public var fileURL: String
    public var title: String?
    public var genre: String?
    private var _cold: ColdStorage?
    private var _sampleRate: Int32
    private var _bitDepth: Int32
    private var _bitrate: Int32
    private var _channelCount: Int32
    private var _trackNumber: Int32
    private var _trackTotal: Int32
    private var _discNumber: Int32
    private var _discTotal: Int32
    private var _year: Int32
    private var _playCount: Int32
    private var _skipCount: Int32
    private var _rating: Int32
    private var _flags: UInt16
    private var _fileFormatTag: UInt8

    // MARK: - CoW helper

    @inline(__always)
    private mutating func ensureUniqueCold() -> ColdStorage {
        if self._cold == nil {
            let fresh = ColdStorage()
            self._cold = fresh
            return fresh
        }
        if !isKnownUniquelyReferenced(&self._cold) {
            let cloned = self._cold!.copy()
            self._cold = cloned
            return cloned
        }
        return self._cold!
    }

    @inline(__always)
    private static func encodeFormatTag(_ format: String) -> UInt8 {
        switch format {
        case "": 0
        case "flac": 1
        case "mp3": 2
        case "m4a": 3
        case "aac": 4
        case "alac": 5
        case "wav": 6
        case "aiff": 7
        case "aif": 8
        case "ogg": 9
        case "opus": 10
        case "dsf": 11
        case "dff": 12
        case "wv": 13
        case "ape": 14
        case "FLAC": 15
        default: Self.customFormatTag
        }
    }

    @inline(__always)
    private static func decodeTriState(_ flags: UInt16, shift: UInt16) -> Bool? {
        switch (flags >> shift) & 0x3 {
        case 1: false
        case 2: true
        default: nil
        }
    }

    @inline(__always)
    private static func encodeTriState(_ value: Bool?, into flags: inout UInt16, shift: UInt16) {
        flags &= ~(UInt16(0x3) << shift)
        if let value {
            flags |= UInt16(value ? 2 : 1) << shift
        }
    }

    @inline(__always)
    private static func optInt32(_ value: Int?) -> Int32 {
        value.map { Int32(clamping: $0) } ?? Self.nilInt32
    }

    @inline(__always)
    private static func optInt(_ raw: Int32) -> Int? {
        raw == Self.nilInt32 ? nil : Int(raw)
    }

    // MARK: - Primary key

    /// Auto-incremented row identifier; `nil` before first insertion.
    @inline(__always)
    public var id: Int64? {
        get { self._id == Self.nilInt64 ? nil : self._id }
        set { self._id = newValue ?? Self.nilInt64 }
    }

    // MARK: - File properties

    /// Security-scoped bookmark data for sandboxed file access.
    public var fileBookmark: Data? {
        get { self._cold?.fileBookmark }
        set {
            if newValue == nil, self._cold == nil { return }
            self.ensureUniqueCold().fileBookmark = newValue
        }
    }

    /// Audio format identifier (e.g. `"flac"`, `"mp3"`).
    public var fileFormat: String {
        get {
            if self._fileFormatTag != Self.customFormatTag {
                return Self.commonFormats[Int(self._fileFormatTag)]
            }
            return self._cold?.customFileFormat ?? ""
        }
        set {
            let tag = Self.encodeFormatTag(newValue)
            self._fileFormatTag = tag
            if tag == Self.customFormatTag {
                self.ensureUniqueCold().customFileFormat = newValue
            } else if self._cold?.customFileFormat != nil {
                self.ensureUniqueCold().customFileFormat = nil
            }
        }
    }

    // MARK: - Audio properties

    /// Sample rate in Hz.
    @inline(__always)
    public var sampleRate: Int? {
        get { Self.optInt(self._sampleRate) }
        set { self._sampleRate = Self.optInt32(newValue) }
    }

    /// Bit depth.
    @inline(__always)
    public var bitDepth: Int? {
        get { Self.optInt(self._bitDepth) }
        set { self._bitDepth = Self.optInt32(newValue) }
    }

    /// Bitrate in kbps.
    @inline(__always)
    public var bitrate: Int? {
        get { Self.optInt(self._bitrate) }
        set { self._bitrate = Self.optInt32(newValue) }
    }

    /// Number of audio channels.
    @inline(__always)
    public var channelCount: Int? {
        get { Self.optInt(self._channelCount) }
        set { self._channelCount = Self.optInt32(newValue) }
    }

    /// Whether the format is losslessly encoded.
    @inline(__always)
    public var isLossless: Bool? {
        get { Self.decodeTriState(self._flags, shift: Self.losslessShift) }
        set { Self.encodeTriState(newValue, into: &self._flags, shift: Self.losslessShift) }
    }

    // MARK: - Core tags

    /// Foreign key to the performing `artists` row.
    @inline(__always)
    public var artistID: Int64? {
        get { self._artistID == Self.nilInt64 ? nil : self._artistID }
        set { self._artistID = newValue ?? Self.nilInt64 }
    }

    /// Foreign key to the album-artist `artists` row.
    @inline(__always)
    public var albumArtistID: Int64? {
        get { self._albumArtistID == Self.nilInt64 ? nil : self._albumArtistID }
        set { self._albumArtistID = newValue ?? Self.nilInt64 }
    }

    /// Foreign key to the `albums` row.
    @inline(__always)
    public var albumID: Int64? {
        get { self._albumID == Self.nilInt64 ? nil : self._albumID }
        set { self._albumID = newValue ?? Self.nilInt64 }
    }

    /// Track number within the disc.
    @inline(__always)
    public var trackNumber: Int? {
        get { Self.optInt(self._trackNumber) }
        set { self._trackNumber = Self.optInt32(newValue) }
    }

    /// Total tracks on the disc (added in M002).
    @inline(__always)
    public var trackTotal: Int? {
        get { Self.optInt(self._trackTotal) }
        set { self._trackTotal = Self.optInt32(newValue) }
    }

    /// Disc number within the album.
    @inline(__always)
    public var discNumber: Int? {
        get { Self.optInt(self._discNumber) }
        set { self._discNumber = Self.optInt32(newValue) }
    }

    /// Total discs in the release (added in M002).
    @inline(__always)
    public var discTotal: Int? {
        get { Self.optInt(self._discTotal) }
        set { self._discTotal = Self.optInt32(newValue) }
    }

    /// Release year.
    @inline(__always)
    public var year: Int? {
        get { Self.optInt(self._year) }
        set { self._year = Self.optInt32(newValue) }
    }

    /// Raw year/date string from the file tag.
    public var yearText: String? {
        get { self._cold?.yearText }
        set {
            if newValue == nil, self._cold == nil { return }
            self.ensureUniqueCold().yearText = newValue
        }
    }

    /// Composer string.
    public var composer: String? {
        get { self._cold?.composer }
        set {
            if newValue == nil, self._cold == nil { return }
            self.ensureUniqueCold().composer = newValue
        }
    }

    // MARK: - Extended tags

    /// Beats per minute.
    public var bpm: Double? {
        get { self._cold?.bpm }
        set {
            if newValue == nil, self._cold == nil { return }
            self.ensureUniqueCold().bpm = newValue
        }
    }

    /// Musical key.
    public var key: String? {
        get { self._cold?.key }
        set {
            if newValue == nil, self._cold == nil { return }
            self.ensureUniqueCold().key = newValue
        }
    }

    /// International Standard Recording Code.
    public var isrc: String? {
        get { self._cold?.isrc }
        set {
            if newValue == nil, self._cold == nil { return }
            self.ensureUniqueCold().isrc = newValue
        }
    }

    /// MusicBrainz track identifier.
    public var musicbrainzTrackID: String? {
        get { self._cold?.musicbrainzTrackID }
        set {
            if newValue == nil, self._cold == nil { return }
            self.ensureUniqueCold().musicbrainzTrackID = newValue
        }
    }

    /// MusicBrainz recording identifier.
    public var musicbrainzRecordingID: String? {
        get { self._cold?.musicbrainzRecordingID }
        set {
            if newValue == nil, self._cold == nil { return }
            self.ensureUniqueCold().musicbrainzRecordingID = newValue
        }
    }

    /// Chromaprint acoustic fingerprint string (added in M009).
    public var acoustidFingerprint: String? {
        get { self._cold?.acoustidFingerprint }
        set {
            if newValue == nil, self._cold == nil { return }
            self.ensureUniqueCold().acoustidFingerprint = newValue
        }
    }

    /// AcoustID lookup result identifier (added in M009).
    public var acoustidID: String? {
        get { self._cold?.acoustidID }
        set {
            if newValue == nil, self._cold == nil { return }
            self.ensureUniqueCold().acoustidID = newValue
        }
    }

    /// MusicBrainz track-artist identifier (added in M043, issue #399).
    public var musicbrainzArtistID: String? {
        get { self._cold?.musicbrainzArtistID }
        set {
            if newValue == nil, self._cold == nil { return }
            self.ensureUniqueCold().musicbrainzArtistID = newValue
        }
    }

    /// MusicBrainz album-artist identifier (added in M002).
    public var musicbrainzAlbumArtistID: String? {
        get { self._cold?.musicbrainzAlbumArtistID }
        set {
            if newValue == nil, self._cold == nil { return }
            self.ensureUniqueCold().musicbrainzAlbumArtistID = newValue
        }
    }

    /// MusicBrainz release identifier (added in M002).
    public var musicbrainzReleaseID: String? {
        get { self._cold?.musicbrainzReleaseID }
        set {
            if newValue == nil, self._cold == nil { return }
            self.ensureUniqueCold().musicbrainzReleaseID = newValue
        }
    }

    /// MusicBrainz release-group identifier (added in M002).
    public var musicbrainzReleaseGroupID: String? {
        get { self._cold?.musicbrainzReleaseGroupID }
        set {
            if newValue == nil, self._cold == nil { return }
            self.ensureUniqueCold().musicbrainzReleaseGroupID = newValue
        }
    }

    /// ReplayGain track gain in dB.
    public var replaygainTrackGain: Double? {
        get { self._cold?.replaygainTrackGain }
        set {
            if newValue == nil, self._cold == nil { return }
            self.ensureUniqueCold().replaygainTrackGain = newValue
        }
    }

    /// ReplayGain track peak level.
    public var replaygainTrackPeak: Double? {
        get { self._cold?.replaygainTrackPeak }
        set {
            if newValue == nil, self._cold == nil { return }
            self.ensureUniqueCold().replaygainTrackPeak = newValue
        }
    }

    /// ReplayGain album gain in dB.
    public var replaygainAlbumGain: Double? {
        get { self._cold?.replaygainAlbumGain }
        set {
            if newValue == nil, self._cold == nil { return }
            self.ensureUniqueCold().replaygainAlbumGain = newValue
        }
    }

    /// ReplayGain album peak level.
    public var replaygainAlbumPeak: Double? {
        get { self._cold?.replaygainAlbumPeak }
        set {
            if newValue == nil, self._cold == nil { return }
            self.ensureUniqueCold().replaygainAlbumPeak = newValue
        }
    }

    // MARK: - Audio provenance (M034)

    /// Whether transcode detection flagged this track as a suspected lossy transcode.
    @inline(__always)
    public var provenanceSuspected: Bool? {
        get { Self.decodeTriState(self._flags, shift: Self.provenanceShift) }
        set { Self.encodeTriState(newValue, into: &self._flags, shift: Self.provenanceShift) }
    }

    /// Heuristic confidence in the suspicion, 0...1.
    public var provenanceConfidence: Double? {
        get { self._cold?.provenanceConfidence }
        set {
            if newValue == nil, self._cold == nil { return }
            self.ensureUniqueCold().provenanceConfidence = newValue
        }
    }

    /// Detected spectral-shelf edge in Hz when suspected.
    public var provenanceShelfHz: Int? {
        get { self._cold?.provenanceShelfHz }
        set {
            if newValue == nil, self._cold == nil { return }
            self.ensureUniqueCold().provenanceShelfHz = newValue
        }
    }

    /// Unix timestamp of the provenance analysis.
    public var provenanceAnalysedAt: Int64? {
        get { self._cold?.provenanceAnalysedAt }
        set {
            if newValue == nil, self._cold == nil { return }
            self.ensureUniqueCold().provenanceAnalysedAt = newValue
        }
    }

    // MARK: - Player state

    /// Number of complete plays.
    @inline(__always)
    public var playCount: Int {
        get { Int(self._playCount) }
        set { self._playCount = Int32(clamping: newValue) }
    }

    /// Number of skips.
    @inline(__always)
    public var skipCount: Int {
        get { Int(self._skipCount) }
        set { self._skipCount = Int32(clamping: newValue) }
    }

    /// Unix timestamp of the last play.
    @inline(__always)
    public var lastPlayedAt: Int64? {
        get { self._lastPlayedAt == Self.nilInt64 ? nil : self._lastPlayedAt }
        set { self._lastPlayedAt = newValue ?? Self.nilInt64 }
    }

    /// User rating, 0–100.
    @inline(__always)
    public var rating: Int {
        get { Int(self._rating) }
        set { self._rating = Int32(clamping: newValue) }
    }

    /// Whether the user has loved this track.
    @inline(__always)
    public var loved: Bool {
        get { (self._flags & Self.flagLoved) != 0 }
        set { if newValue { self._flags |= Self.flagLoved } else { self._flags &= ~Self.flagLoved } }
    }

    /// Whether the track is excluded from shuffle.
    @inline(__always)
    public var excludedFromShuffle: Bool {
        get { (self._flags & Self.flagExcludedFromShuffle) != 0 }
        set {
            if newValue { self._flags |= Self.flagExcludedFromShuffle } else { self._flags &= ~Self.flagExcludedFromShuffle }
        }
    }

    // MARK: - ADR-003 additions

    /// Seconds-elapsed at last skip (for smart-shuffle weighting).
    public var skipAfterSeconds: Double? {
        get { self._cold?.skipAfterSeconds }
        set {
            if newValue == nil, self._cold == nil { return }
            self.ensureUniqueCold().skipAfterSeconds = newValue
        }
    }

    /// Human-readable file path for display (denormalised from bookmark).
    public var filePathDisplay: String? {
        get { self._cold?.filePathDisplay }
        set {
            if newValue == nil, self._cold == nil { return }
            self.ensureUniqueCold().filePathDisplay = newValue
        }
    }

    /// Optional SHA-256 of audio frames for duplicate detection.
    public var contentHash: String? {
        get { self._cold?.contentHash }
        set {
            if newValue == nil, self._cold == nil { return }
            self.ensureUniqueCold().contentHash = newValue
        }
    }

    /// Soft-delete flag; preserves play counts for missing files.
    @inline(__always)
    public var disabled: Bool {
        get { (self._flags & Self.flagDisabled) != 0 }
        set { if newValue { self._flags |= Self.flagDisabled } else { self._flags &= ~Self.flagDisabled } }
    }

    /// Set to `true` when the user has manually edited tags; prevents rescan from overwriting.
    @inline(__always)
    public var userEdited: Bool {
        get { (self._flags & Self.flagUserEdited) != 0 }
        set { if newValue { self._flags |= Self.flagUserEdited } else { self._flags &= ~Self.flagUserEdited } }
    }

    /// Set to `true` by the scanner when the file was modified on disk after the user last edited its tags.
    @inline(__always)
    public var needsConflictReview: Bool {
        get { (self._flags & Self.flagNeedsConflictReview) != 0 }
        set {
            if newValue { self._flags |= Self.flagNeedsConflictReview } else { self._flags &= ~Self.flagNeedsConflictReview }
        }
    }

    /// Stable sort key: `printf('%02d.%04d', disc_number, track_number)`.
    public var albumTrackSortKey: String? {
        get { self._cold?.albumTrackSortKey }
        set {
            if newValue == nil, self._cold == nil { return }
            self.ensureUniqueCold().albumTrackSortKey = newValue
        }
    }

    /// Foreign key to the `cover_art` row.
    public var coverArtHash: String? {
        get { self._cold?.coverArtHash }
        set {
            if newValue == nil, self._cold == nil { return }
            self.ensureUniqueCold().coverArtHash = newValue
        }
    }

    /// JSON-encoded TagLib `PropertyMap` (string → [string]).
    public var extendedTags: String? {
        get { self._cold?.extendedTags }
        set {
            if newValue == nil, self._cold == nil { return }
            self.ensureUniqueCold().extendedTags = newValue
        }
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
        self._id = id ?? Self.nilInt64
        self._artistID = artistID ?? Self.nilInt64
        self._albumArtistID = albumArtistID ?? Self.nilInt64
        self._albumID = albumID ?? Self.nilInt64
        self.fileSize = fileSize
        self.fileMtime = fileMtime
        self._lastPlayedAt = lastPlayedAt ?? Self.nilInt64
        self.addedAt = addedAt
        self.updatedAt = updatedAt
        self.duration = duration
        self.playDurationTotal = playDurationTotal
        self.fileURL = fileURL
        self.title = title
        self.genre = genre
        self._sampleRate = Self.optInt32(sampleRate)
        self._bitDepth = Self.optInt32(bitDepth)
        self._bitrate = Self.optInt32(bitrate)
        self._channelCount = Self.optInt32(channelCount)
        self._trackNumber = Self.optInt32(trackNumber)
        self._trackTotal = Self.optInt32(trackTotal)
        self._discNumber = Self.optInt32(discNumber)
        self._discTotal = Self.optInt32(discTotal)
        self._year = Self.optInt32(year)
        self._playCount = Int32(clamping: playCount)
        self._skipCount = Int32(clamping: skipCount)
        self._rating = Int32(clamping: rating)

        var flags: UInt16 = 0
        if loved { flags |= Self.flagLoved }
        if excludedFromShuffle { flags |= Self.flagExcludedFromShuffle }
        if disabled { flags |= Self.flagDisabled }
        if userEdited { flags |= Self.flagUserEdited }
        if needsConflictReview { flags |= Self.flagNeedsConflictReview }
        Self.encodeTriState(isLossless, into: &flags, shift: Self.losslessShift)
        Self.encodeTriState(provenanceSuspected, into: &flags, shift: Self.provenanceShift)
        self._flags = flags

        let formatTag = Self.encodeFormatTag(fileFormat)
        self._fileFormatTag = formatTag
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
            self._cold = c
        } else {
            self._cold = nil
        }
    }

    // swiftlint:enable function_default_parameter_at_end function_body_length

    // MARK: - Equatable

    public static func == (lhs: Track, rhs: Track) -> Bool {
        guard lhs._id == rhs._id,
              lhs._artistID == rhs._artistID,
              lhs._albumArtistID == rhs._albumArtistID,
              lhs._albumID == rhs._albumID,
              lhs.fileSize == rhs.fileSize,
              lhs.fileMtime == rhs.fileMtime,
              lhs._lastPlayedAt == rhs._lastPlayedAt,
              lhs.addedAt == rhs.addedAt,
              lhs.updatedAt == rhs.updatedAt,
              lhs.duration == rhs.duration,
              lhs.playDurationTotal == rhs.playDurationTotal,
              lhs._sampleRate == rhs._sampleRate,
              lhs._bitDepth == rhs._bitDepth,
              lhs._bitrate == rhs._bitrate,
              lhs._channelCount == rhs._channelCount,
              lhs._trackNumber == rhs._trackNumber,
              lhs._trackTotal == rhs._trackTotal,
              lhs._discNumber == rhs._discNumber,
              lhs._discTotal == rhs._discTotal,
              lhs._year == rhs._year,
              lhs._playCount == rhs._playCount,
              lhs._skipCount == rhs._skipCount,
              lhs._rating == rhs._rating,
              lhs._flags == rhs._flags,
              lhs._fileFormatTag == rhs._fileFormatTag,
              lhs.fileURL == rhs.fileURL,
              lhs.title == rhs.title,
              lhs.genre == rhs.genre
        else { return false }

        switch (lhs._cold, rhs._cold) {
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

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decodeIfPresent(Int64.self, forKey: .id),
            fileURL: try c.decode(String.self, forKey: .fileURL),
            fileBookmark: try c.decodeIfPresent(Data.self, forKey: .fileBookmark),
            fileSize: try c.decode(Int64.self, forKey: .fileSize),
            fileMtime: try c.decode(Int64.self, forKey: .fileMtime),
            fileFormat: try c.decode(String.self, forKey: .fileFormat),
            duration: try c.decode(Double.self, forKey: .duration),
            sampleRate: try c.decodeIfPresent(Int.self, forKey: .sampleRate),
            bitDepth: try c.decodeIfPresent(Int.self, forKey: .bitDepth),
            bitrate: try c.decodeIfPresent(Int.self, forKey: .bitrate),
            channelCount: try c.decodeIfPresent(Int.self, forKey: .channelCount),
            isLossless: try c.decodeIfPresent(Bool.self, forKey: .isLossless),
            title: try c.decodeIfPresent(String.self, forKey: .title),
            artistID: try c.decodeIfPresent(Int64.self, forKey: .artistID),
            albumArtistID: try c.decodeIfPresent(Int64.self, forKey: .albumArtistID),
            albumID: try c.decodeIfPresent(Int64.self, forKey: .albumID),
            trackNumber: try c.decodeIfPresent(Int.self, forKey: .trackNumber),
            trackTotal: try c.decodeIfPresent(Int.self, forKey: .trackTotal),
            discNumber: try c.decodeIfPresent(Int.self, forKey: .discNumber),
            discTotal: try c.decodeIfPresent(Int.self, forKey: .discTotal),
            year: try c.decodeIfPresent(Int.self, forKey: .year),
            yearText: try c.decodeIfPresent(String.self, forKey: .yearText),
            genre: try c.decodeIfPresent(String.self, forKey: .genre),
            composer: try c.decodeIfPresent(String.self, forKey: .composer),
            bpm: try c.decodeIfPresent(Double.self, forKey: .bpm),
            key: try c.decodeIfPresent(String.self, forKey: .key),
            isrc: try c.decodeIfPresent(String.self, forKey: .isrc),
            musicbrainzTrackID: try c.decodeIfPresent(String.self, forKey: .musicbrainzTrackID),
            musicbrainzRecordingID: try c.decodeIfPresent(String.self, forKey: .musicbrainzRecordingID),
            acoustidFingerprint: try c.decodeIfPresent(String.self, forKey: .acoustidFingerprint),
            acoustidID: try c.decodeIfPresent(String.self, forKey: .acoustidID),
            musicbrainzArtistID: try c.decodeIfPresent(String.self, forKey: .musicbrainzArtistID),
            musicbrainzAlbumArtistID: try c.decodeIfPresent(String.self, forKey: .musicbrainzAlbumArtistID),
            musicbrainzReleaseID: try c.decodeIfPresent(String.self, forKey: .musicbrainzReleaseID),
            musicbrainzReleaseGroupID: try c.decodeIfPresent(String.self, forKey: .musicbrainzReleaseGroupID),
            replaygainTrackGain: try c.decodeIfPresent(Double.self, forKey: .replaygainTrackGain),
            replaygainTrackPeak: try c.decodeIfPresent(Double.self, forKey: .replaygainTrackPeak),
            replaygainAlbumGain: try c.decodeIfPresent(Double.self, forKey: .replaygainAlbumGain),
            replaygainAlbumPeak: try c.decodeIfPresent(Double.self, forKey: .replaygainAlbumPeak),
            provenanceSuspected: try c.decodeIfPresent(Bool.self, forKey: .provenanceSuspected),
            provenanceConfidence: try c.decodeIfPresent(Double.self, forKey: .provenanceConfidence),
            provenanceShelfHz: try c.decodeIfPresent(Int.self, forKey: .provenanceShelfHz),
            provenanceAnalysedAt: try c.decodeIfPresent(Int64.self, forKey: .provenanceAnalysedAt),
            playCount: try c.decode(Int.self, forKey: .playCount),
            skipCount: try c.decode(Int.self, forKey: .skipCount),
            lastPlayedAt: try c.decodeIfPresent(Int64.self, forKey: .lastPlayedAt),
            rating: try c.decode(Int.self, forKey: .rating),
            loved: try c.decode(Bool.self, forKey: .loved),
            excludedFromShuffle: try c.decode(Bool.self, forKey: .excludedFromShuffle),
            playDurationTotal: try c.decode(Double.self, forKey: .playDurationTotal),
            skipAfterSeconds: try c.decodeIfPresent(Double.self, forKey: .skipAfterSeconds),
            filePathDisplay: try c.decodeIfPresent(String.self, forKey: .filePathDisplay),
            contentHash: try c.decodeIfPresent(String.self, forKey: .contentHash),
            disabled: try c.decode(Bool.self, forKey: .disabled),
            userEdited: try c.decode(Bool.self, forKey: .userEdited),
            needsConflictReview: try c.decode(Bool.self, forKey: .needsConflictReview),
            albumTrackSortKey: try c.decodeIfPresent(String.self, forKey: .albumTrackSortKey),
            coverArtHash: try c.decodeIfPresent(String.self, forKey: .coverArtHash),
            extendedTags: try c.decodeIfPresent(String.self, forKey: .extendedTags),
            addedAt: try c.decode(Int64.self, forKey: .addedAt),
            updatedAt: try c.decode(Int64.self, forKey: .updatedAt)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(self.id, forKey: .id)
        try c.encode(self.fileURL, forKey: .fileURL)
        try c.encode(self.fileBookmark, forKey: .fileBookmark)
        try c.encode(self.fileSize, forKey: .fileSize)
        try c.encode(self.fileMtime, forKey: .fileMtime)
        try c.encode(self.fileFormat, forKey: .fileFormat)
        try c.encode(self.duration, forKey: .duration)
        try c.encode(self.sampleRate, forKey: .sampleRate)
        try c.encode(self.bitDepth, forKey: .bitDepth)
        try c.encode(self.bitrate, forKey: .bitrate)
        try c.encode(self.channelCount, forKey: .channelCount)
        try c.encode(self.isLossless, forKey: .isLossless)
        try c.encode(self.title, forKey: .title)
        try c.encode(self.artistID, forKey: .artistID)
        try c.encode(self.albumArtistID, forKey: .albumArtistID)
        try c.encode(self.albumID, forKey: .albumID)
        try c.encode(self.trackNumber, forKey: .trackNumber)
        try c.encode(self.trackTotal, forKey: .trackTotal)
        try c.encode(self.discNumber, forKey: .discNumber)
        try c.encode(self.discTotal, forKey: .discTotal)
        try c.encode(self.year, forKey: .year)
        try c.encode(self.yearText, forKey: .yearText)
        try c.encode(self.genre, forKey: .genre)
        try c.encode(self.composer, forKey: .composer)
        try c.encode(self.bpm, forKey: .bpm)
        try c.encode(self.key, forKey: .key)
        try c.encode(self.isrc, forKey: .isrc)
        try c.encode(self.musicbrainzTrackID, forKey: .musicbrainzTrackID)
        try c.encode(self.musicbrainzRecordingID, forKey: .musicbrainzRecordingID)
        try c.encode(self.acoustidFingerprint, forKey: .acoustidFingerprint)
        try c.encode(self.acoustidID, forKey: .acoustidID)
        try c.encode(self.musicbrainzArtistID, forKey: .musicbrainzArtistID)
        try c.encode(self.musicbrainzAlbumArtistID, forKey: .musicbrainzAlbumArtistID)
        try c.encode(self.musicbrainzReleaseID, forKey: .musicbrainzReleaseID)
        try c.encode(self.musicbrainzReleaseGroupID, forKey: .musicbrainzReleaseGroupID)
        try c.encode(self.replaygainTrackGain, forKey: .replaygainTrackGain)
        try c.encode(self.replaygainTrackPeak, forKey: .replaygainTrackPeak)
        try c.encode(self.replaygainAlbumGain, forKey: .replaygainAlbumGain)
        try c.encode(self.replaygainAlbumPeak, forKey: .replaygainAlbumPeak)
        try c.encode(self.provenanceSuspected, forKey: .provenanceSuspected)
        try c.encode(self.provenanceConfidence, forKey: .provenanceConfidence)
        try c.encode(self.provenanceShelfHz, forKey: .provenanceShelfHz)
        try c.encode(self.provenanceAnalysedAt, forKey: .provenanceAnalysedAt)
        try c.encode(self.playCount, forKey: .playCount)
        try c.encode(self.skipCount, forKey: .skipCount)
        try c.encode(self.lastPlayedAt, forKey: .lastPlayedAt)
        try c.encode(self.rating, forKey: .rating)
        try c.encode(self.loved, forKey: .loved)
        try c.encode(self.excludedFromShuffle, forKey: .excludedFromShuffle)
        try c.encode(self.playDurationTotal, forKey: .playDurationTotal)
        try c.encode(self.skipAfterSeconds, forKey: .skipAfterSeconds)
        try c.encode(self.filePathDisplay, forKey: .filePathDisplay)
        try c.encode(self.contentHash, forKey: .contentHash)
        try c.encode(self.disabled, forKey: .disabled)
        try c.encode(self.userEdited, forKey: .userEdited)
        try c.encode(self.needsConflictReview, forKey: .needsConflictReview)
        try c.encode(self.albumTrackSortKey, forKey: .albumTrackSortKey)
        try c.encode(self.coverArtHash, forKey: .coverArtHash)
        try c.encode(self.extendedTags, forKey: .extendedTags)
        try c.encode(self.addedAt, forKey: .addedAt)
        try c.encode(self.updatedAt, forKey: .updatedAt)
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

    private enum CodingKeys: String, CodingKey {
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
