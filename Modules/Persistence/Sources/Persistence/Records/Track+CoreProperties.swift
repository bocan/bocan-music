import Foundation

/// Core identity, file, audio, and primary tag accessors for ``Track``.
public extension Track {
    // MARK: - Primary key

    /// Auto-incremented row identifier; `nil` before first insertion.
    @inline(__always)
    var id: Int64? {
        get { self.rawID == Self.nilInt64 ? nil : self.rawID }
        set { self.rawID = newValue ?? Self.nilInt64 }
    }

    // MARK: - File properties

    /// Security-scoped bookmark data for sandboxed file access.
    var fileBookmark: Data? {
        get { self.coldStorage?.fileBookmark }
        set {
            if newValue == nil, self.coldStorage == nil {
                return
            }
            self.ensureUniqueCold().fileBookmark = newValue
        }
    }

    /// Audio format identifier (e.g. `"flac"`, `"mp3"`).
    var fileFormat: String {
        get {
            if self.rawFileFormatTag != Self.customFormatTag {
                return Self.commonFormats[Int(self.rawFileFormatTag)]
            }
            return self.coldStorage?.customFileFormat ?? ""
        }
        set {
            let tag = Self.encodeFormatTag(newValue)
            self.rawFileFormatTag = tag
            if tag == Self.customFormatTag {
                self.ensureUniqueCold().customFileFormat = newValue
            } else if self.coldStorage?.customFileFormat != nil {
                self.ensureUniqueCold().customFileFormat = nil
            }
        }
    }

    // MARK: - Audio properties

    /// Sample rate in Hz.
    @inline(__always)
    var sampleRate: Int? {
        get { Self.optInt(self.rawSampleRate) }
        set { self.rawSampleRate = Self.optInt32(newValue) }
    }

    /// Bit depth.
    @inline(__always)
    var bitDepth: Int? {
        get { Self.optInt(self.rawBitDepth) }
        set { self.rawBitDepth = Self.optInt32(newValue) }
    }

    /// Bitrate in kbps.
    @inline(__always)
    var bitrate: Int? {
        get { Self.optInt(self.rawBitrate) }
        set { self.rawBitrate = Self.optInt32(newValue) }
    }

    /// Number of audio channels.
    @inline(__always)
    var channelCount: Int? {
        get { Self.optInt(self.rawChannelCount) }
        set { self.rawChannelCount = Self.optInt32(newValue) }
    }

    /// Whether the format is losslessly encoded.
    @inline(__always)
    var isLossless: Bool? {
        get { Self.decodeTriState(self.rawFlags, shift: Self.losslessShift) }
        set { Self.encodeTriState(newValue, into: &self.rawFlags, shift: Self.losslessShift) }
    }

    // MARK: - Core tags

    /// Foreign key to the performing `artists` row.
    @inline(__always)
    var artistID: Int64? {
        get { self.rawArtistID == Self.nilInt64 ? nil : self.rawArtistID }
        set { self.rawArtistID = newValue ?? Self.nilInt64 }
    }

    /// Foreign key to the album-artist `artists` row.
    @inline(__always)
    var albumArtistID: Int64? {
        get { self.rawAlbumArtistID == Self.nilInt64 ? nil : self.rawAlbumArtistID }
        set { self.rawAlbumArtistID = newValue ?? Self.nilInt64 }
    }

    /// Foreign key to the `albums` row.
    @inline(__always)
    var albumID: Int64? {
        get { self.rawAlbumID == Self.nilInt64 ? nil : self.rawAlbumID }
        set { self.rawAlbumID = newValue ?? Self.nilInt64 }
    }

    /// Track number within the disc.
    @inline(__always)
    var trackNumber: Int? {
        get { Self.optInt(self.rawTrackNumber) }
        set { self.rawTrackNumber = Self.optInt32(newValue) }
    }

    /// Total tracks on the disc (added in M002).
    @inline(__always)
    var trackTotal: Int? {
        get { Self.optInt(self.rawTrackTotal) }
        set { self.rawTrackTotal = Self.optInt32(newValue) }
    }

    /// Disc number within the album.
    @inline(__always)
    var discNumber: Int? {
        get { Self.optInt(self.rawDiscNumber) }
        set { self.rawDiscNumber = Self.optInt32(newValue) }
    }

    /// Total discs in the release (added in M002).
    @inline(__always)
    var discTotal: Int? {
        get { Self.optInt(self.rawDiscTotal) }
        set { self.rawDiscTotal = Self.optInt32(newValue) }
    }

    /// Release year.
    @inline(__always)
    var year: Int? {
        get { Self.optInt(self.rawYear) }
        set { self.rawYear = Self.optInt32(newValue) }
    }

    /// Raw year/date string from the file tag.
    var yearText: String? {
        get { self.coldStorage?.yearText }
        set {
            if newValue == nil, self.coldStorage == nil {
                return
            }
            self.ensureUniqueCold().yearText = newValue
        }
    }

    /// Composer string.
    var composer: String? {
        get { self.coldStorage?.composer }
        set {
            if newValue == nil, self.coldStorage == nil {
                return
            }
            self.ensureUniqueCold().composer = newValue
        }
    }
}
