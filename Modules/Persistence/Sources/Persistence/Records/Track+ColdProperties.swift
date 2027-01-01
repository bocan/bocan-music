import Foundation

/// Extended tag, provenance, playback state, and metadata accessors for ``Track``.
public extension Track {
    // MARK: - Extended tags

    /// Beats per minute.
    var bpm: Double? {
        get { self.coldStorage?.bpm }
        set {
            if newValue == nil, self.coldStorage == nil {
                return
            }
            self.ensureUniqueCold().bpm = newValue
        }
    }

    /// Musical key.
    var key: String? {
        get { self.coldStorage?.key }
        set {
            if newValue == nil, self.coldStorage == nil {
                return
            }
            self.ensureUniqueCold().key = newValue
        }
    }

    /// International Standard Recording Code.
    var isrc: String? {
        get { self.coldStorage?.isrc }
        set {
            if newValue == nil, self.coldStorage == nil {
                return
            }
            self.ensureUniqueCold().isrc = newValue
        }
    }

    /// MusicBrainz track identifier.
    var musicbrainzTrackID: String? {
        get { self.coldStorage?.musicbrainzTrackID }
        set {
            if newValue == nil, self.coldStorage == nil {
                return
            }
            self.ensureUniqueCold().musicbrainzTrackID = newValue
        }
    }

    /// MusicBrainz recording identifier.
    var musicbrainzRecordingID: String? {
        get { self.coldStorage?.musicbrainzRecordingID }
        set {
            if newValue == nil, self.coldStorage == nil {
                return
            }
            self.ensureUniqueCold().musicbrainzRecordingID = newValue
        }
    }

    /// Chromaprint acoustic fingerprint string (added in M009).
    var acoustidFingerprint: String? {
        get { self.coldStorage?.acoustidFingerprint }
        set {
            if newValue == nil, self.coldStorage == nil {
                return
            }
            self.ensureUniqueCold().acoustidFingerprint = newValue
        }
    }

    /// AcoustID lookup result identifier (added in M009).
    var acoustidID: String? {
        get { self.coldStorage?.acoustidID }
        set {
            if newValue == nil, self.coldStorage == nil {
                return
            }
            self.ensureUniqueCold().acoustidID = newValue
        }
    }

    /// MusicBrainz track-artist identifier (added in M043, issue #399).
    var musicbrainzArtistID: String? {
        get { self.coldStorage?.musicbrainzArtistID }
        set {
            if newValue == nil, self.coldStorage == nil {
                return
            }
            self.ensureUniqueCold().musicbrainzArtistID = newValue
        }
    }

    /// MusicBrainz album-artist identifier (added in M002).
    var musicbrainzAlbumArtistID: String? {
        get { self.coldStorage?.musicbrainzAlbumArtistID }
        set {
            if newValue == nil, self.coldStorage == nil {
                return
            }
            self.ensureUniqueCold().musicbrainzAlbumArtistID = newValue
        }
    }

    /// MusicBrainz release identifier (added in M002).
    var musicbrainzReleaseID: String? {
        get { self.coldStorage?.musicbrainzReleaseID }
        set {
            if newValue == nil, self.coldStorage == nil {
                return
            }
            self.ensureUniqueCold().musicbrainzReleaseID = newValue
        }
    }

    /// MusicBrainz release-group identifier (added in M002).
    var musicbrainzReleaseGroupID: String? {
        get { self.coldStorage?.musicbrainzReleaseGroupID }
        set {
            if newValue == nil, self.coldStorage == nil {
                return
            }
            self.ensureUniqueCold().musicbrainzReleaseGroupID = newValue
        }
    }

    /// ReplayGain track gain in dB.
    var replaygainTrackGain: Double? {
        get { self.coldStorage?.replaygainTrackGain }
        set {
            if newValue == nil, self.coldStorage == nil {
                return
            }
            self.ensureUniqueCold().replaygainTrackGain = newValue
        }
    }

    /// ReplayGain track peak level.
    var replaygainTrackPeak: Double? {
        get { self.coldStorage?.replaygainTrackPeak }
        set {
            if newValue == nil, self.coldStorage == nil {
                return
            }
            self.ensureUniqueCold().replaygainTrackPeak = newValue
        }
    }

    /// ReplayGain album gain in dB.
    var replaygainAlbumGain: Double? {
        get { self.coldStorage?.replaygainAlbumGain }
        set {
            if newValue == nil, self.coldStorage == nil {
                return
            }
            self.ensureUniqueCold().replaygainAlbumGain = newValue
        }
    }

    /// ReplayGain album peak level.
    var replaygainAlbumPeak: Double? {
        get { self.coldStorage?.replaygainAlbumPeak }
        set {
            if newValue == nil, self.coldStorage == nil {
                return
            }
            self.ensureUniqueCold().replaygainAlbumPeak = newValue
        }
    }

    // MARK: - Audio provenance (M034)

    /// Whether transcode detection flagged this track as a suspected lossy transcode.
    @inline(__always)
    var provenanceSuspected: Bool? {
        get { Self.decodeTriState(self.rawFlags, shift: Self.provenanceShift) }
        set { Self.encodeTriState(newValue, into: &self.rawFlags, shift: Self.provenanceShift) }
    }

    /// Heuristic confidence in the suspicion, 0...1.
    var provenanceConfidence: Double? {
        get { self.coldStorage?.provenanceConfidence }
        set {
            if newValue == nil, self.coldStorage == nil {
                return
            }
            self.ensureUniqueCold().provenanceConfidence = newValue
        }
    }

    /// Detected spectral-shelf edge in Hz when suspected.
    var provenanceShelfHz: Int? {
        get { self.coldStorage?.provenanceShelfHz }
        set {
            if newValue == nil, self.coldStorage == nil {
                return
            }
            self.ensureUniqueCold().provenanceShelfHz = newValue
        }
    }

    /// Unix timestamp of the provenance analysis.
    var provenanceAnalysedAt: Int64? {
        get { self.coldStorage?.provenanceAnalysedAt }
        set {
            if newValue == nil, self.coldStorage == nil {
                return
            }
            self.ensureUniqueCold().provenanceAnalysedAt = newValue
        }
    }

    // MARK: - Player state

    /// Number of complete plays.
    @inline(__always)
    var playCount: Int {
        get { Int(self.rawPlayCount) }
        set { self.rawPlayCount = Int32(clamping: newValue) }
    }

    /// Number of skips.
    @inline(__always)
    var skipCount: Int {
        get { Int(self.rawSkipCount) }
        set { self.rawSkipCount = Int32(clamping: newValue) }
    }

    /// Unix timestamp of the last play.
    @inline(__always)
    var lastPlayedAt: Int64? {
        get { self.rawLastPlayedAt == Self.nilInt64 ? nil : self.rawLastPlayedAt }
        set { self.rawLastPlayedAt = newValue ?? Self.nilInt64 }
    }

    /// User rating, 0–100.
    @inline(__always)
    var rating: Int {
        get { Int(self.rawRating) }
        set { self.rawRating = Int32(clamping: newValue) }
    }

    /// Whether the user has loved this track.
    @inline(__always)
    var loved: Bool {
        get { (self.rawFlags & Self.flagLoved) != 0 }
        set {
            if newValue {
                self.rawFlags |= Self.flagLoved
            } else {
                self.rawFlags &= ~Self.flagLoved
            }
        }
    }

    /// Whether the track is excluded from shuffle.
    @inline(__always)
    var excludedFromShuffle: Bool {
        get { (self.rawFlags & Self.flagExcludedFromShuffle) != 0 }
        set {
            if newValue {
                self.rawFlags |= Self.flagExcludedFromShuffle
            } else {
                self.rawFlags &= ~Self.flagExcludedFromShuffle
            }
        }
    }

    // MARK: - ADR-003 additions

    /// Seconds-elapsed at last skip (for smart-shuffle weighting).
    var skipAfterSeconds: Double? {
        get { self.coldStorage?.skipAfterSeconds }
        set {
            if newValue == nil, self.coldStorage == nil {
                return
            }
            self.ensureUniqueCold().skipAfterSeconds = newValue
        }
    }

    /// Human-readable file path for display (denormalised from bookmark).
    var filePathDisplay: String? {
        get { self.coldStorage?.filePathDisplay }
        set {
            if newValue == nil, self.coldStorage == nil {
                return
            }
            self.ensureUniqueCold().filePathDisplay = newValue
        }
    }

    /// Optional SHA-256 of audio frames for duplicate detection.
    var contentHash: String? {
        get { self.coldStorage?.contentHash }
        set {
            if newValue == nil, self.coldStorage == nil {
                return
            }
            self.ensureUniqueCold().contentHash = newValue
        }
    }

    /// Soft-delete flag; preserves play counts for missing files.
    @inline(__always)
    var disabled: Bool {
        get { (self.rawFlags & Self.flagDisabled) != 0 }
        set {
            if newValue {
                self.rawFlags |= Self.flagDisabled
            } else {
                self.rawFlags &= ~Self.flagDisabled
            }
        }
    }

    /// Set to `true` when the user has manually edited tags; prevents rescan from overwriting.
    @inline(__always)
    var userEdited: Bool {
        get { (self.rawFlags & Self.flagUserEdited) != 0 }
        set {
            if newValue {
                self.rawFlags |= Self.flagUserEdited
            } else {
                self.rawFlags &= ~Self.flagUserEdited
            }
        }
    }

    /// Set to `true` by the scanner when the file was modified on disk after the user last edited its tags.
    @inline(__always)
    var needsConflictReview: Bool {
        get { (self.rawFlags & Self.flagNeedsConflictReview) != 0 }
        set {
            if newValue {
                self.rawFlags |= Self.flagNeedsConflictReview
            } else {
                self.rawFlags &= ~Self.flagNeedsConflictReview
            }
        }
    }

    /// Stable sort key: `printf('%02d.%04d', disc_number, track_number)`.
    var albumTrackSortKey: String? {
        get { self.coldStorage?.albumTrackSortKey }
        set {
            if newValue == nil, self.coldStorage == nil {
                return
            }
            self.ensureUniqueCold().albumTrackSortKey = newValue
        }
    }

    /// Foreign key to the `cover_art` row.
    var coverArtHash: String? {
        get { self.coldStorage?.coverArtHash }
        set {
            if newValue == nil, self.coldStorage == nil {
                return
            }
            self.ensureUniqueCold().coverArtHash = newValue
        }
    }

    /// JSON-encoded TagLib `PropertyMap` (string → [string]).
    var extendedTags: String? {
        get { self.coldStorage?.extendedTags }
        set {
            if newValue == nil, self.coldStorage == nil {
                return
            }
            self.ensureUniqueCold().extendedTags = newValue
        }
    }
}
