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

private extension LibraryStatsRepository {
    struct AlbumFormatTracker {
        var mask: UInt64 = 0
        var overflow: Set<Int>?

        @inline(__always)
        mutating func add(_ fmtID: Int) {
            if fmtID < 64 {
                self.mask |= 1 << fmtID
            } else {
                if self.overflow == nil { self.overflow = [] }
                self.overflow?.insert(fmtID)
            }
        }

        @inline(__always)
        var distinctCount: Int {
            self.mask.nonzeroBitCount + (self.overflow?.count ?? 0)
        }

        func formatIDs() -> [Int] {
            var out: [Int] = []
            var m = self.mask
            while m != 0 {
                let bit = m.trailingZeroBitCount
                out.append(bit)
                m &= m &- 1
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

    // swiftlint:disable function_body_length
    static func computeAudioQuality(_ db: GRDB.Database) throws -> LibraryAudioQualityReport {
        let maxAlbumHint = try Self.maxRowID(db, table: "albums")
        let denseAlbumLimit = min(max(maxAlbumHint + 1, 64), 500_001)
        var albumTrackFormatsDense = Array(repeating: AlbumFormatTracker(), count: denseAlbumLimit)
        var albumTrackFormatsOverflow: [Int64: AlbumFormatTracker] = [:]

        var interner = ASCIILowerInterner(initialBuckets: 32)
        var formatCounts = Array(repeating: 0, count: 64)
        var formatBytes = Array(repeating: Int64(0), count: 64)

        var sampleRates: [Int: Int] = [:]
        sampleRates.reserveCapacity(16)
        var sr44 = 0, sr48 = 0, sr88 = 0, sr96 = 0, sr192 = 0
        var bitDepths: [Int: Int] = [:]
        bitDepths.reserveCapacity(8)
        var bd16 = 0, bd24 = 0, bd32 = 0
        var lossyBitrates: [Int: Int] = [:]
        lossyBitrates.reserveCapacity(32)
        var fastBitrates = Array(repeating: 0, count: 513)

        var losslessCount = 0
        var lossyCount = 0
        var unknownCount = 0
        var losslessBytes: Int64 = 0
        var lossyBytes: Int64 = 0
        var unknownBytes: Int64 = 0

        let topLimit = LibraryHygieneReport.maxExamples
        var truePeakOverCount = 0
        var peakTop: [PeakCandidate] = []
        peakTop.reserveCapacity(topLimit + 1)
        var minPeakInTop = -Double.infinity
        var unanalysedTrackCount = 0

        var provenanceAnalysed = 0
        var provenanceUnanalysed = 0
        var suspectedTranscodeCount = 0
        var suspectCandidates: [SuspectCandidate] = []

        try Self.forEachRow(
            db,
            sql: """
            SELECT id, is_lossless, file_size, file_format, sample_rate, bit_depth,
                   bitrate, album_id, replaygain_track_peak, provenance_analysed_at,
                   provenance_suspected, provenance_confidence
            FROM tracks WHERE disabled = 0
            """
        ) { stmt in
            let id = sqlite3_column_int64(stmt, 0)
            let fileSize = sqlite3_column_type(stmt, 2) != SQLITE_NULL ? sqlite3_column_int64(stmt, 2) : 0

            let losslessType = sqlite3_column_type(stmt, 1)
            let isLosslessFlag: Int
            if losslessType == SQLITE_NULL {
                unknownCount &+= 1
                unknownBytes &+= fileSize
                isLosslessFlag = -1
            } else {
                let v = sqlite3_column_int64(stmt, 1)
                if v == 1 {
                    losslessCount &+= 1
                    losslessBytes &+= fileSize
                    isLosslessFlag = 1
                } else if v == 0 {
                    lossyCount &+= 1
                    lossyBytes &+= fileSize
                    isLosslessFlag = 0
                } else {
                    isLosslessFlag = -2
                }
            }

            let fmtType = sqlite3_column_type(stmt, 3)
            let fmtID: Int
            if fmtType != SQLITE_NULL {
                let ptr = sqlite3_column_text(stmt, 3)
                let len = Int(sqlite3_column_bytes(stmt, 3))
                let buf = UnsafeBufferPointer(start: ptr, count: len)
                fmtID = interner.intern(buf)
                if fmtID >= formatCounts.count {
                    formatCounts.append(contentsOf: repeatElement(0, count: fmtID - formatCounts.count + 16))
                    formatBytes.append(contentsOf: repeatElement(0, count: fmtID - formatBytes.count + 16))
                }
                if len > 0 {
                    formatCounts[fmtID] &+= 1
                    formatBytes[fmtID] &+= fileSize
                }
            } else {
                fmtID = -1
            }

            if sqlite3_column_type(stmt, 4) != SQLITE_NULL {
                let sr = Int(sqlite3_column_int64(stmt, 4))
                switch sr {
                case 44_100: sr44 &+= 1
                case 48_000: sr48 &+= 1
                case 88_200: sr88 &+= 1
                case 96_000: sr96 &+= 1
                case 192_000: sr192 &+= 1
                default: sampleRates[sr, default: 0] &+= 1
                }
            }
            if sqlite3_column_type(stmt, 5) != SQLITE_NULL {
                let bd = Int(sqlite3_column_int64(stmt, 5))
                switch bd {
                case 16: bd16 &+= 1
                case 24: bd24 &+= 1
                case 32: bd32 &+= 1
                default: bitDepths[bd, default: 0] &+= 1
                }
            }
            if isLosslessFlag == 0, sqlite3_column_type(stmt, 6) != SQLITE_NULL {
                let br = Int(sqlite3_column_int64(stmt, 6))
                if br >= 0, br <= 512 {
                    fastBitrates[br] &+= 1
                } else {
                    lossyBitrates[br, default: 0] &+= 1
                }
            }

            if fmtID >= 0, sqlite3_column_type(stmt, 7) != SQLITE_NULL {
                let albumID = sqlite3_column_int64(stmt, 7)
                if albumID >= 0, albumID < Int64(denseAlbumLimit) {
                    albumTrackFormatsDense[Int(albumID)].add(fmtID)
                } else {
                    albumTrackFormatsOverflow[albumID, default: AlbumFormatTracker()].add(fmtID)
                }
            }

            if sqlite3_column_type(stmt, 8) == SQLITE_NULL {
                unanalysedTrackCount &+= 1
            } else {
                let peak = sqlite3_column_double(stmt, 8)
                if peak > 1.0 {
                    truePeakOverCount &+= 1
                    if peakTop.count < topLimit || peak > minPeakInTop {
                        var insertAt = peakTop.count
                        while insertAt > 0, peak > peakTop[insertAt - 1].peak {
                            insertAt &-= 1
                        }
                        peakTop.insert(PeakCandidate(id: id, peak: peak), at: insertAt)
                        if peakTop.count > topLimit {
                            peakTop.removeLast()
                        }
                        if peakTop.count == topLimit {
                            minPeakInTop = peakTop[topLimit - 1].peak
                        }
                    }
                }
            }

            let suspected = sqlite3_column_type(stmt, 10) != SQLITE_NULL && sqlite3_column_int64(stmt, 10) == 1
            if isLosslessFlag == 1 {
                if sqlite3_column_type(stmt, 9) != SQLITE_NULL {
                    provenanceAnalysed &+= 1
                } else {
                    provenanceUnanalysed &+= 1
                }
                if suspected {
                    suspectedTranscodeCount &+= 1
                }
            }
            if suspected {
                let conf = Self.columnOptionalDouble(stmt, 11)
                suspectCandidates.append(SuspectCandidate(id: id, confidence: conf))
            }
        }

        if sr44 > 0 { sampleRates[44_100, default: 0] &+= sr44 }
        if sr48 > 0 { sampleRates[48_000, default: 0] &+= sr48 }
        if sr88 > 0 { sampleRates[88_200, default: 0] &+= sr88 }
        if sr96 > 0 { sampleRates[96_000, default: 0] &+= sr96 }
        if sr192 > 0 { sampleRates[192_000, default: 0] &+= sr192 }
        if bd16 > 0 { bitDepths[16, default: 0] &+= bd16 }
        if bd24 > 0 { bitDepths[24, default: 0] &+= bd24 }
        if bd32 > 0 { bitDepths[32, default: 0] &+= bd32 }
        for br in 0 ... 512 where fastBitrates[br] > 0 {
            lossyBitrates[br, default: 0] &+= fastBitrates[br]
        }

        // Format slices
        var formats: [LibraryAudioQualityReport.FormatSlice] = []
        formats.reserveCapacity(interner.count)
        for fmtID in 0 ..< interner.count where formatCounts[fmtID] > 0 {
            formats.append(.init(
                format: interner.strings[fmtID],
                count: formatCounts[fmtID],
                bytes: formatBytes[fmtID]
            ))
        }
        formats.sort {
            if $0.count != $1.count { return $0.count > $1.count }
            return Self.binaryPrecedes($0.format, $1.format)
        }

        // Mixed-format albums (only albums existing in `albums` table).
        let mixed = try Self.resolveMixedFormatAlbums(
            db,
            dense: albumTrackFormatsDense,
            overflow: albumTrackFormatsOverflow,
            interner: interner
        )

        // True peak overs top-50
        let overs = try Self.resolveTruePeakOvers(db, candidates: peakTop)

        // Suspected transcodes top-50
        let suspects = try Self.resolveSuspectedTranscodes(db, candidates: suspectCandidates)

        return LibraryAudioQualityReport(
            losslessCount: losslessCount,
            lossyCount: lossyCount,
            unknownCount: unknownCount,
            losslessBytes: losslessBytes,
            lossyBytes: lossyBytes,
            unknownBytes: unknownBytes,
            formats: formats,
            sampleRates: Self.sortedValueSlices(sampleRates),
            bitDepths: Self.sortedValueSlices(bitDepths),
            lossyBitrates: Self.sortedValueSlices(lossyBitrates),
            mixedFormatAlbumCount: mixed.total,
            mixedFormatAlbums: mixed.examples,
            truePeakOverCount: truePeakOverCount,
            truePeakOvers: overs,
            unanalysedTrackCount: unanalysedTrackCount,
            provenanceAnalysedCount: provenanceAnalysed,
            provenanceUnanalysedCount: provenanceUnanalysed,
            suspectedTranscodeCount: suspectedTranscodeCount,
            suspectedTranscodes: suspects
        )
    }

    // swiftlint:enable function_body_length

    static func sortedValueSlices(_ counts: [Int: Int]) -> [LibraryAudioQualityReport.ValueSlice] {
        var slices = counts.map { LibraryAudioQualityReport.ValueSlice(value: $0.key, count: $0.value) }
        slices.sort {
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.value > $1.value
        }
        if slices.count > LibraryHygieneReport.maxExamples {
            slices.removeSubrange(LibraryHygieneReport.maxExamples...)
        }
        return slices
    }

    static func resolveMixedFormatAlbums(
        _ db: GRDB.Database,
        dense: [AlbumFormatTracker],
        overflow: [Int64: AlbumFormatTracker],
        interner: ASCIILowerInterner
    ) throws -> (total: Int, examples: [LibraryAudioQualityReport.MixedFormatAlbum]) {
        var candidateCount = 0
        for idx in 0 ..< dense.count where dense[idx].distinctCount > 1 {
            candidateCount &+= 1
        }
        for (_, tracker) in overflow where tracker.distinctCount > 1 {
            candidateCount &+= 1
        }
        guard candidateCount > 0 else { return (0, []) }

        struct MixedMeta {
            let id: Int64
            let title: String
            let artistName: String?
            let fmtCount: Int
            let tracker: AlbumFormatTracker
        }

        var matched: [MixedMeta] = []
        matched.reserveCapacity(candidateCount)
        try Self.forEachRow(
            db,
            sql: """
            SELECT albums.id, albums.title, artists.name
            FROM albums
            LEFT JOIN artists ON artists.id = albums.album_artist_id
            """
        ) { stmt in
            let id = sqlite3_column_int64(stmt, 0)
            let tracker: AlbumFormatTracker?
            if id >= 0, id < Int64(dense.count) {
                tracker = dense[Int(id)].distinctCount > 1 ? dense[Int(id)] : nil
            } else if let ov = overflow[id], ov.distinctCount > 1 {
                tracker = ov
            } else {
                tracker = nil
            }
            if let tracker {
                matched.append(MixedMeta(
                    id: id,
                    title: Self.columnString(stmt, 1),
                    artistName: Self.columnOptionalString(stmt, 2),
                    fmtCount: tracker.distinctCount,
                    tracker: tracker
                ))
            }
        }

        matched.sort {
            if $0.fmtCount != $1.fmtCount { return $0.fmtCount > $1.fmtCount }
            return Self.binaryPrecedes($0.title, $1.title)
        }

        let examples: [LibraryAudioQualityReport.MixedFormatAlbum] = matched
            .prefix(LibraryHygieneReport.maxExamples)
            .map { meta in
                // Match original SQLite GROUP_CONCAT(DISTINCT LOWER(file_format))
                // followed by Swift `.split(separator: ",").map(String.init).sorted()`.
                var parts: [String] = []
                for fmtID in meta.tracker.formatIDs() {
                    let s = interner.strings[fmtID]
                    if !s.isEmpty {
                        if s.contains(",") {
                            parts.append(contentsOf: s.split(separator: ",").map(String.init))
                        } else {
                            parts.append(s)
                        }
                    }
                }
                parts.sort()
                return LibraryAudioQualityReport.MixedFormatAlbum(
                    id: meta.id,
                    albumTitle: meta.title,
                    albumArtistName: meta.artistName,
                    formats: parts
                )
            }
        return (matched.count, examples)
    }

    static func resolveTruePeakOvers(
        _ db: GRDB.Database,
        candidates: [PeakCandidate]
    ) throws -> [LibraryAudioQualityReport.TruePeakOverTrack] {
        guard !candidates.isEmpty else { return [] }
        let limit = LibraryHygieneReport.maxExamples
        var sorted = candidates
        sorted.sort { $0.peak > $1.peak }
        if sorted.count > limit {
            sorted.removeSubrange(limit...)
        }
        let ids = sorted.map(\.id)
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        var byID: [Int64: LibraryAudioQualityReport.TruePeakOverTrack] = [:]
        byID.reserveCapacity(ids.count)
        try Self.forEachRow(
            db,
            sql: """
            SELECT tracks.id, tracks.title, tracks.album_id, albums.title, tracks.replaygain_track_peak
            FROM tracks
            LEFT JOIN albums ON albums.id = tracks.album_id
            WHERE tracks.id IN (\(placeholders))
            """,
            bind: { stmt in
                for (i, id) in ids.enumerated() {
                    sqlite3_bind_int64(stmt, Int32(i + 1), id)
                }
            }
        ) { stmt in
            let id = sqlite3_column_int64(stmt, 0)
            guard sqlite3_column_type(stmt, 4) != SQLITE_NULL else { return }
            byID[id] = LibraryAudioQualityReport.TruePeakOverTrack(
                id: id,
                trackTitle: Self.columnString(stmt, 1),
                albumID: Self.columnOptionalInt64(stmt, 2),
                albumTitle: Self.columnOptionalString(stmt, 3),
                truePeakLinear: sqlite3_column_double(stmt, 4)
            )
        }
        return sorted.compactMap { byID[$0.id] }
    }

    static func resolveSuspectedTranscodes(
        _ db: GRDB.Database,
        candidates: [SuspectCandidate]
    ) throws -> [LibraryAudioQualityReport.SuspectedTranscodeTrack] {
        guard !candidates.isEmpty else { return [] }
        let limit = LibraryHygieneReport.maxExamples
        let finalists: [SuspectCandidate]
        if candidates.count <= limit {
            finalists = candidates
        } else {
            var sorted = candidates
            sorted.sort {
                switch ($0.confidence, $1.confidence) {
                case let (a?, b?): a > b
                case (_?, nil): true
                case (nil, _?): false
                case (nil, nil): $0.id < $1.id
                }
            }
            let cutoff = sorted[limit - 1].confidence
            if let cutoff {
                finalists = sorted.filter { ($0.confidence ?? -Double.infinity) >= cutoff }
            } else {
                finalists = sorted
            }
        }
        let ids = finalists.map(\.id)
        var rows: [(row: LibraryAudioQualityReport.SuspectedTranscodeTrack, confIsNil: Bool)] = []
        rows.reserveCapacity(ids.count)
        try Self.forEachIDChunk(
            db,
            ids: ids,
            sqlBuilder: { placeholders in
                """
                SELECT tracks.id, tracks.title, tracks.album_id, albums.title,
                       tracks.provenance_confidence, tracks.provenance_shelf_hz
                FROM tracks
                LEFT JOIN albums ON albums.id = tracks.album_id
                WHERE tracks.id IN (\(placeholders))
                """
            }
        ) { stmt in
            let conf = Self.columnOptionalDouble(stmt, 4)
            rows.append((
                row: LibraryAudioQualityReport.SuspectedTranscodeTrack(
                    id: sqlite3_column_int64(stmt, 0),
                    trackTitle: Self.columnString(stmt, 1),
                    albumID: Self.columnOptionalInt64(stmt, 2),
                    albumTitle: Self.columnOptionalString(stmt, 3),
                    confidence: conf ?? 0,
                    shelfFrequencyHz: Self.columnOptionalInt(stmt, 5)
                ),
                confIsNil: conf == nil
            ))
        }
        rows.sort {
            switch ($0.confIsNil, $1.confIsNil) {
            case (false, false):
                if $0.row.confidence != $1.row.confidence {
                    return $0.row.confidence > $1.row.confidence
                }
            case (false, true): return true
            case (true, false): return false
            case (true, true): break
            }
            return Self.binaryPrecedes($0.row.trackTitle, $1.row.trackTitle)
        }
        return rows.prefix(limit).map(\.row)
    }
}
