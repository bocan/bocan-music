import Foundation
import GRDB
import SQLite3

// MARK: - LibraryAudioQualityReport

/// Audio-quality and provenance figures for the Library Summary window
/// (#373): what the library is made of, and the tracks worth a second look.
/// Structured data only; user-facing prose is the UI layer's job.
public struct LibraryAudioQualityReport: Equatable, Sendable {
    /// One codec's share of the library.
    public struct FormatSlice: Equatable, Sendable, Identifiable {
        public var id: String {
            self.format
        }

        /// Lowercased container/codec name as scanned (`flac`, `mp3`, ...).
        public let format: String
        public let count: Int
        public let bytes: Int64
    }

    /// One discrete value's share (a sample rate, bit depth, or bitrate).
    public struct ValueSlice: Equatable, Sendable, Identifiable {
        public var id: Int {
            self.value
        }

        public let value: Int
        public let count: Int
    }

    /// An album whose enabled tracks span more than one file format.
    public struct MixedFormatAlbum: Equatable, Sendable, Identifiable {
        public let id: Int64
        public let albumTitle: String
        public let albumArtistName: String?
        /// Distinct lowercased formats present, alphabetical.
        public let formats: [String]
    }

    /// A lossless-claiming track whose spectrum was flagged as a suspected
    /// lossy transcode (ADR-075). Suspected, never accused: the confidence
    /// and shelf edge explain the reading, the UI copy carries the caveats.
    public struct SuspectedTranscodeTrack: Equatable, Sendable, Identifiable {
        public let id: Int64
        public let trackTitle: String
        /// Navigation target for the offender row, when the track has one.
        public let albumID: Int64?
        public let albumTitle: String?
        /// Heuristic confidence in the suspicion, 0...1.
        public let confidence: Double
        /// Detected spectral-shelf edge in Hz, when recorded.
        public let shelfFrequencyHz: Int?
    }

    /// A track whose stored EBU R128 true peak exceeds full scale.
    public struct TruePeakOverTrack: Equatable, Sendable, Identifiable {
        public let id: Int64
        public let trackTitle: String
        /// Navigation target for the offender row, when the track has one.
        public let albumID: Int64?
        public let albumTitle: String?
        /// Linear true peak (1.0 == 0 dBTP), always greater than 1 here.
        public let truePeakLinear: Double
    }

    public let losslessCount: Int
    public let lossyCount: Int
    /// Tracks the sniffer could not classify (`is_lossless` NULL).
    public let unknownCount: Int
    public let losslessBytes: Int64
    public let lossyBytes: Int64
    public let unknownBytes: Int64

    /// Every format present, largest count first.
    public let formats: [FormatSlice]
    /// Sample rates in Hz, largest count first.
    public let sampleRates: [ValueSlice]
    /// Bit depths, largest count first.
    public let bitDepths: [ValueSlice]
    /// Bitrates in kbps across lossy tracks only, largest count first,
    /// capped at ``LibraryHygieneReport/maxExamples``.
    public let lossyBitrates: [ValueSlice]

    public let mixedFormatAlbumCount: Int
    public let mixedFormatAlbums: [MixedFormatAlbum]

    public let truePeakOverCount: Int
    public let truePeakOvers: [TruePeakOverTrack]
    /// Enabled tracks with no stored ReplayGain true peak: the honest
    /// denominator gap for the overs figure.
    public let unanalysedTrackCount: Int

    /// Lossless tracks holding a transcode-detection verdict; the Suspected
    /// Transcodes section stays hidden until this is non-zero (24-4).
    public let provenanceAnalysedCount: Int
    /// Lossless tracks not yet analysed: the honest coverage gap for the
    /// suspected-transcode figures.
    public let provenanceUnanalysedCount: Int
    public let suspectedTranscodeCount: Int
    /// Highest-confidence suspects first, capped at
    /// ``LibraryHygieneReport/maxExamples``.
    public let suspectedTranscodes: [SuspectedTranscodeTrack]
}

// MARK: - Audio quality queries

/// The Audio Quality detectors (#373), split from the summary counts so each
/// file stays focused.
public extension LibraryStatsRepository {
    /// Runs every audio-quality query in one read transaction using a single
    /// `sqlite3_step` scan over `tracks`.
    func fetchAudioQuality() async throws -> LibraryAudioQualityReport {
        try await self.database.read { db in
            try Self.computeAudioQuality(db)
        }
    }
}

extension LibraryStatsRepository {
    struct AlbumFormatTracker {
        var mask: UInt64 = 0
        var overflow: Set<Int>?

        @inline(__always)
        mutating func add(_ fmtID: Int) {
            if fmtID < 64 {
                self.mask |= 1 << fmtID
            } else {
                if self.overflow == nil {
                    self.overflow = []
                }
                self.overflow?.insert(fmtID)
            }
        }

        @inline(__always)
        var distinctCount: Int {
            self.mask.nonzeroBitCount + (self.overflow?.count ?? 0)
        }

        func formatIDs() -> [Int] {
            var out: [Int] = []
            var remainingMask = self.mask
            while remainingMask != 0 {
                let bit = remainingMask.trailingZeroBitCount
                out.append(bit)
                remainingMask &= remainingMask &- 1
            }
            if let overflow {
                out.append(contentsOf: overflow)
            }
            return out
        }
    }

    struct PeakCandidate {
        let id: Int64
        let peak: Double
    }

    struct SuspectCandidate {
        let id: Int64
        let confidence: Double? // nil sorts last in DESC, matching SQLite
    }

    private struct AudioQualityState {
        let denseAlbumLimit: Int
        let topLimit = LibraryHygieneReport.maxExamples
        var albumFormatsDense: [AlbumFormatTracker]
        var albumFormatsOverflow: [Int64: AlbumFormatTracker] = [:]
        var interner = ASCIILowerInterner(initialBuckets: 32)
        var formatCounts = Array(repeating: 0, count: 64)
        var formatBytes = Array(repeating: Int64(0), count: 64)
        var sampleRates: [Int: Int] = [:]
        var sr44 = 0, sr48 = 0, sr88 = 0, sr96 = 0, sr192 = 0
        var bitDepths: [Int: Int] = [:]
        var bd16 = 0, bd24 = 0, bd32 = 0
        var lossyBitrates: [Int: Int] = [:]
        var fastBitrates = Array(repeating: 0, count: 513)
        var losslessCount = 0, lossyCount = 0, unknownCount = 0
        var losslessBytes: Int64 = 0, lossyBytes: Int64 = 0, unknownBytes: Int64 = 0
        var truePeakOverCount = 0
        var peakTop: [PeakCandidate] = []
        var minPeakInTop = -Double.infinity
        var unanalysedTrackCount = 0
        var provenanceAnalysed = 0
        var provenanceUnanalysed = 0
        var suspectedTranscodeCount = 0
        var suspectCandidates: [SuspectCandidate] = []
    }

    static func computeAudioQuality(_ db: GRDB.Database) throws -> LibraryAudioQualityReport {
        let maxAlbumHint = try Self.maxRowID(db, table: "albums")
        let denseLimit = min(max(maxAlbumHint + 1, 64), 500_001)
        var state = AudioQualityState(
            denseAlbumLimit: denseLimit,
            albumFormatsDense: Array(repeating: AlbumFormatTracker(), count: denseLimit)
        )
        state.sampleRates.reserveCapacity(16)
        state.bitDepths.reserveCapacity(8)
        state.lossyBitrates.reserveCapacity(32)
        state.peakTop.reserveCapacity(state.topLimit + 1)

        try Self.forEachRow(
            db,
            sql: """
            SELECT id, is_lossless, file_size, file_format, sample_rate, bit_depth,
                   bitrate, album_id, replaygain_track_peak, provenance_analysed_at,
                   provenance_suspected, provenance_confidence
            FROM tracks WHERE disabled = 0
            """
        ) { stmt in
            Self.ingestAudioQualityRow(stmt, into: &state)
        }
        Self.mergeFastBuckets(into: &state)
        return try Self.finalizeAudioQuality(db, state: state)
    }

    private static func finalizeAudioQuality(
        _ db: GRDB.Database,
        state: AudioQualityState
    ) throws -> LibraryAudioQualityReport {
        var formats = (0 ..< state.interner.count).compactMap { fmtID -> LibraryAudioQualityReport.FormatSlice? in
            state.formatCounts[fmtID] > 0
                ? .init(format: state.interner.strings[fmtID], count: state.formatCounts[fmtID], bytes: state.formatBytes[fmtID])
                : nil
        }
        formats.sort { $0.count != $1.count ? $0.count > $1.count : Self.binaryPrecedes($0.format, $1.format) }
        let mixed = try Self.resolveMixedFormatAlbums(
            db,
            dense: state.albumFormatsDense,
            overflow: state.albumFormatsOverflow,
            interner: state.interner
        )
        let overs = try Self.resolveTruePeakOvers(db, candidates: state.peakTop)
        let suspects = try Self.resolveSuspectedTranscodes(db, candidates: state.suspectCandidates)
        return LibraryAudioQualityReport(
            losslessCount: state.losslessCount,
            lossyCount: state.lossyCount,
            unknownCount: state.unknownCount,
            losslessBytes: state.losslessBytes,
            lossyBytes: state.lossyBytes,
            unknownBytes: state.unknownBytes,
            formats: formats,
            sampleRates: Self.sortedValueSlices(state.sampleRates),
            bitDepths: Self.sortedValueSlices(state.bitDepths),
            lossyBitrates: Self.sortedValueSlices(state.lossyBitrates),
            mixedFormatAlbumCount: mixed.total,
            mixedFormatAlbums: mixed.examples,
            truePeakOverCount: state.truePeakOverCount,
            truePeakOvers: overs,
            unanalysedTrackCount: state.unanalysedTrackCount,
            provenanceAnalysedCount: state.provenanceAnalysed,
            provenanceUnanalysedCount: state.provenanceUnanalysed,
            suspectedTranscodeCount: state.suspectedTranscodeCount,
            suspectedTranscodes: suspects
        )
    }

    private static func ingestAudioQualityRow(_ stmt: OpaquePointer, into state: inout AudioQualityState) {
        let id = sqlite3_column_int64(stmt, 0)
        let fileSize = sqlite3_column_type(stmt, 2) != SQLITE_NULL ? sqlite3_column_int64(stmt, 2) : 0
        let isLosslessFlag = Self.recordLosslessFlag(stmt, fileSize: fileSize, into: &state)
        let fmtID = Self.recordFormat(stmt, fileSize: fileSize, into: &state)
        Self.recordAudioSpecs(stmt, isLosslessFlag: isLosslessFlag, into: &state)

        if fmtID >= 0, sqlite3_column_type(stmt, 7) != SQLITE_NULL {
            let albumID = sqlite3_column_int64(stmt, 7)
            if albumID >= 0, albumID < Int64(state.denseAlbumLimit) {
                state.albumFormatsDense[Int(albumID)].add(fmtID)
            } else {
                state.albumFormatsOverflow[albumID, default: AlbumFormatTracker()].add(fmtID)
            }
        }
        Self.recordPeak(stmt, id: id, into: &state)
        Self.recordProvenance(stmt, id: id, isLosslessFlag: isLosslessFlag, into: &state)
    }

    private static func recordLosslessFlag(_ stmt: OpaquePointer, fileSize: Int64, into state: inout AudioQualityState) -> Int {
        guard sqlite3_column_type(stmt, 1) != SQLITE_NULL else {
            state.unknownCount &+= 1
            state.unknownBytes &+= fileSize
            return -1
        }
        let flag = sqlite3_column_int64(stmt, 1)
        if flag == 1 {
            state.losslessCount &+= 1
            state.losslessBytes &+= fileSize
            return 1
        }
        if flag == 0 {
            state.lossyCount &+= 1
            state.lossyBytes &+= fileSize
            return 0
        }
        return -2
    }

    private static func recordFormat(_ stmt: OpaquePointer, fileSize: Int64, into state: inout AudioQualityState) -> Int {
        guard sqlite3_column_type(stmt, 3) != SQLITE_NULL else { return -1 }
        let len = Int(sqlite3_column_bytes(stmt, 3))
        let fmtID = state.interner.intern(UnsafeBufferPointer(start: sqlite3_column_text(stmt, 3), count: len))
        if fmtID >= state.formatCounts.count {
            state.formatCounts.append(contentsOf: repeatElement(0, count: fmtID - state.formatCounts.count + 16))
            state.formatBytes.append(contentsOf: repeatElement(0, count: fmtID - state.formatBytes.count + 16))
        }
        if len > 0 {
            state.formatCounts[fmtID] &+= 1
            state.formatBytes[fmtID] &+= fileSize
        }
        return fmtID
    }

    private static func recordAudioSpecs(_ stmt: OpaquePointer, isLosslessFlag: Int, into state: inout AudioQualityState) {
        if sqlite3_column_type(stmt, 4) != SQLITE_NULL {
            let sr = Int(sqlite3_column_int64(stmt, 4))
            switch sr {
            case 44100:
                state.sr44 &+= 1

            case 48000:
                state.sr48 &+= 1

            case 88200:
                state.sr88 &+= 1

            case 96000:
                state.sr96 &+= 1

            case 192_000:
                state.sr192 &+= 1

            default:
                state.sampleRates[sr, default: 0] &+= 1
            }
        }
        if sqlite3_column_type(stmt, 5) != SQLITE_NULL {
            let bd = Int(sqlite3_column_int64(stmt, 5))
            switch bd {
            case 16:
                state.bd16 &+= 1

            case 24:
                state.bd24 &+= 1

            case 32:
                state.bd32 &+= 1

            default:
                state.bitDepths[bd, default: 0] &+= 1
            }
        }
        if isLosslessFlag == 0, sqlite3_column_type(stmt, 6) != SQLITE_NULL {
            let br = Int(sqlite3_column_int64(stmt, 6))
            if br >= 0, br <= 512 {
                state.fastBitrates[br] &+= 1
            } else {
                state.lossyBitrates[br, default: 0] &+= 1
            }
        }
    }

    private static func recordPeak(_ stmt: OpaquePointer, id: Int64, into state: inout AudioQualityState) {
        guard sqlite3_column_type(stmt, 8) != SQLITE_NULL else {
            state.unanalysedTrackCount &+= 1
            return
        }
        let peak = sqlite3_column_double(stmt, 8)
        guard peak > 1.0 else { return }
        state.truePeakOverCount &+= 1
        guard state.peakTop.count < state.topLimit || peak > state.minPeakInTop else { return }
        var insertAt = state.peakTop.count
        while insertAt > 0, peak > state.peakTop[insertAt - 1].peak {
            insertAt &-= 1
        }
        state.peakTop.insert(PeakCandidate(id: id, peak: peak), at: insertAt)
        if state.peakTop.count > state.topLimit {
            state.peakTop.removeLast()
        }
        if state.peakTop.count == state.topLimit {
            state.minPeakInTop = state.peakTop[state.topLimit - 1].peak
        }
    }

    private static func recordProvenance(_ stmt: OpaquePointer, id: Int64, isLosslessFlag: Int, into state: inout AudioQualityState) {
        let suspected = sqlite3_column_type(stmt, 10) != SQLITE_NULL && sqlite3_column_int64(stmt, 10) == 1
        if isLosslessFlag == 1 {
            if sqlite3_column_type(stmt, 9) != SQLITE_NULL {
                state.provenanceAnalysed &+= 1
            } else {
                state.provenanceUnanalysed &+= 1
            }
            if suspected {
                state.suspectedTranscodeCount &+= 1
            }
        }
        if suspected {
            state.suspectCandidates.append(SuspectCandidate(id: id, confidence: Self.columnOptionalDouble(stmt, 11)))
        }
    }

    private static func mergeFastBuckets(into state: inout AudioQualityState) {
        if state.sr44 > 0 {
            state.sampleRates[44100, default: 0] &+= state.sr44
        }
        if state.sr48 > 0 {
            state.sampleRates[48000, default: 0] &+= state.sr48
        }
        if state.sr88 > 0 {
            state.sampleRates[88200, default: 0] &+= state.sr88
        }
        if state.sr96 > 0 {
            state.sampleRates[96000, default: 0] &+= state.sr96
        }
        if state.sr192 > 0 {
            state.sampleRates[192_000, default: 0] &+= state.sr192
        }
        if state.bd16 > 0 {
            state.bitDepths[16, default: 0] &+= state.bd16
        }
        if state.bd24 > 0 {
            state.bitDepths[24, default: 0] &+= state.bd24
        }
        if state.bd32 > 0 {
            state.bitDepths[32, default: 0] &+= state.bd32
        }
        for br in 0 ... 512 where state.fastBitrates[br] > 0 {
            state.lossyBitrates[br, default: 0] &+= state.fastBitrates[br]
        }
    }
}
