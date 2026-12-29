import Foundation
import Persistence

/// Parses the official Last.fm listening-history export (ADR-076 slice 1).
///
/// The shape: one header row naming the columns (`uts`, `utc_time`, `artist`,
/// `artist_mbid`, `album`, `album_mbid`, `track`, `track_mbid`), then one
/// quoted CSV row per scrobble. Only `uts`, `artist`, and `track` are
/// required; `utc_time` is redundant with `uts` (UTC epoch seconds) and is
/// ignored, which also sidesteps its locale-formatted, comma-bearing dates.
/// Fields may be quoted, with embedded commas and doubled-quote escapes.
public enum LastFMExportParser {
    /// Parsed listens plus the honest count of rows that could not be read.
    public struct ParseResult: Equatable, Sendable {
        public let listens: [ImportedListen]
        public let malformedRows: Int
    }

    /// Parses the full text of an export file directly from its UTF-8 buffer
    /// using split-state byte scanning and libc `memchr` (SIMD on arm64),
    /// without materialising intermediate `[[String]]` rows or ignored columns.
    ///
    /// - Throws: `LibraryError.listenExportUnreadable` when the header is
    ///   missing the required columns (the file is some other CSV entirely).
    ///   Individually broken rows are skipped and counted, never fatal.
    public static func parse(_ text: String) throws -> ParseResult {
        try text.utf8.withContiguousStorageIfAvailable { buf in
            try Self.parseUTF8(buf)
        } ?? {
            let bytes = Array(text.utf8)
            return try bytes.withUnsafeBufferPointer { buf in
                try Self.parseUTF8(buf)
            }
        }()
    }

    // MARK: - Split-state SIMD UTF-8 helpers

    /// Scans one RFC 4180 field from `base[pos..<count]`.
    /// Returns `(fieldStart, fieldEnd, usedScratch, rowEnded)`.
    @inline(__always)
    private static func scanField(
        base: UnsafePointer<UInt8>,
        count: Int,
        pos: inout Int,
        needed: Bool,
        scratch: inout [UInt8]
    ) -> (start: Int, end: Int, usedScratch: Bool, rowEnded: Bool) {
        if pos >= count {
            return (pos, pos, false, true)
        }
        let first = base[pos]
        // Fast path: quoted field (the common case in Last.fm exports).
        if first == 0x22 {
            pos += 1
            let contentStart = pos
            // NEON-accelerated memchr jumps straight to the next '"' byte.
            guard let firstQuote = memchr(base + pos, 0x22, count - pos) else {
                pos = count
                return (contentStart, count, false, true)
            }
            let qIdx = base.distance(to: firstQuote.assumingMemoryBound(to: UInt8.self))
            // Most quoted fields contain NO doubled quotes and end immediately with ',', '\r', or '\n'.
            let afterQ = qIdx + 1
            if afterQ >= count {
                pos = count
                return (contentStart, qIdx, false, true)
            }
            let delim = base[afterQ]
            if delim == 0x2C { // ','
                pos = afterQ + 1
                return (contentStart, qIdx, false, false)
            }
            if delim == 0x0A { // '\n'
                pos = afterQ + 1
                return (contentStart, qIdx, false, true)
            }
            if delim == 0x0D { // '\r' or '\r\n'
                pos = afterQ + 1
                if pos < count && base[pos] == 0x0A { pos += 1 }
                return (contentStart, qIdx, false, true)
            }
            // Rare path: doubled quote escape (`""`) or trailing characters after closing quote.
            return Self.scanQuotedSlow(
                base: base,
                count: count,
                contentStart: contentStart,
                firstQuote: qIdx,
                pos: &pos,
                needed: needed,
                scratch: &scratch
            )
        }

        // Fast path: unquoted field.
        let contentStart = pos
        while pos < count {
            let b = base[pos]
            if b == 0x2C { // ','
                let end = pos
                pos += 1
                return (contentStart, end, false, false)
            }
            if b == 0x0A { // '\n'
                let end = pos
                pos += 1
                return (contentStart, end, false, true)
            }
            if b == 0x0D { // '\r' or '\r\n'
                let end = pos
                pos += 1
                if pos < count && base[pos] == 0x0A { pos += 1 }
                return (contentStart, end, false, true)
            }
            if b == 0x22 { // Mid-field quote (rare)
                return Self.scanMidQuoteSlow(
                    base: base,
                    count: count,
                    contentStart: contentStart,
                    quoteIdx: pos,
                    pos: &pos,
                    needed: needed,
                    scratch: &scratch
                )
            }
            pos += 1
        }
        return (contentStart, count, false, true)
    }

    private static func scanQuotedSlow(
        base: UnsafePointer<UInt8>,
        count: Int,
        contentStart: Int,
        firstQuote: Int,
        pos: inout Int,
        needed: Bool,
        scratch: inout [UInt8]
    ) -> (start: Int, end: Int, usedScratch: Bool, rowEnded: Bool) {
        if needed {
            scratch.removeAll(keepingCapacity: true)
            scratch.append(contentsOf: UnsafeBufferPointer(start: base + contentStart, count: firstQuote - contentStart))
        }
        var p = firstQuote
        var inQuotes = true
        while p < count {
            let b = base[p]
            if inQuotes {
                if b == 0x22 {
                    if p + 1 < count && base[p + 1] == 0x22 {
                        if needed { scratch.append(0x22) }
                        p += 2
                        continue
                    } else {
                        inQuotes = false
                        p += 1
                        continue
                    }
                }
                if needed { scratch.append(b) }
                p += 1
            } else {
                if b == 0x2C {
                    pos = p + 1
                    return (0, scratch.count, needed, false)
                }
                if b == 0x0A {
                    pos = p + 1
                    return (0, scratch.count, needed, true)
                }
                if b == 0x0D {
                    pos = p + 1
                    if pos < count && base[pos] == 0x0A { pos += 1 }
                    return (0, scratch.count, needed, true)
                }
                if b == 0x22 {
                    inQuotes = true
                    p += 1
                    continue
                }
                if needed { scratch.append(b) }
                p += 1
            }
        }
        pos = count
        return (0, scratch.count, needed, true)
    }

    private static func scanMidQuoteSlow(
        base: UnsafePointer<UInt8>,
        count: Int,
        contentStart: Int,
        quoteIdx: Int,
        pos: inout Int,
        needed: Bool,
        scratch: inout [UInt8]
    ) -> (start: Int, end: Int, usedScratch: Bool, rowEnded: Bool) {
        if needed {
            scratch.removeAll(keepingCapacity: true)
            scratch.append(contentsOf: UnsafeBufferPointer(start: base + contentStart, count: quoteIdx - contentStart))
        }
        var p = quoteIdx + 1
        var inQuotes = true
        while p < count {
            let b = base[p]
            if inQuotes {
                if b == 0x22 {
                    if p + 1 < count && base[p + 1] == 0x22 {
                        if needed { scratch.append(0x22) }
                        p += 2
                        continue
                    } else {
                        inQuotes = false
                        p += 1
                        continue
                    }
                }
                if needed { scratch.append(b) }
                p += 1
            } else {
                if b == 0x2C {
                    pos = p + 1
                    return (0, scratch.count, needed, false)
                }
                if b == 0x0A {
                    pos = p + 1
                    return (0, scratch.count, needed, true)
                }
                if b == 0x0D {
                    pos = p + 1
                    if pos < count && base[pos] == 0x0A { pos += 1 }
                    return (0, scratch.count, needed, true)
                }
                if b == 0x22 {
                    inQuotes = true
                    p += 1
                    continue
                }
                if needed { scratch.append(b) }
                p += 1
            }
        }
        pos = count
        return (0, scratch.count, needed, true)
    }

    @inline(__always)
    private static func decodeTrimmed(
        _ ptr: UnsafePointer<UInt8>,
        start: Int,
        end: Int
    ) -> String {
        var s = start
        var e = end
        while s < e && (ptr[s] == 0x20 || ptr[s] == 0x09) { s += 1 }
        while e > s && (ptr[e - 1] == 0x20 || ptr[e - 1] == 0x09) { e -= 1 }
        if s >= e { return "" }
        if ptr[s] >= 0x80 || ptr[e - 1] >= 0x80 {
            let raw = String(decoding: UnsafeBufferPointer(start: ptr + s, count: e - s), as: UTF8.self)
            return raw.trimmingCharacters(in: .whitespaces)
        }
        return String(decoding: UnsafeBufferPointer(start: ptr + s, count: e - s), as: UTF8.self)
    }

    @inline(__always)
    private static func parsePositiveInt64(
        _ ptr: UnsafePointer<UInt8>,
        start: Int,
        end: Int
    ) -> Int64? {
        var s = start
        var e = end
        while s < e && (ptr[s] == 0x20 || ptr[s] == 0x09) { s += 1 }
        while e > s && (ptr[e - 1] == 0x20 || ptr[e - 1] == 0x09) { e -= 1 }
        if s >= e { return nil }
        if ptr[s] >= 0x80 || ptr[e - 1] >= 0x80 {
            let str = String(decoding: UnsafeBufferPointer(start: ptr + s, count: e - s), as: UTF8.self)
                .trimmingCharacters(in: .whitespaces)
            guard let v = Int64(str), v > 0 else { return nil }
            return v
        }
        if ptr[s] == 0x2B { s += 1 }
        if s >= e { return nil }
        var value: Int64 = 0
        var i = s
        while i < e {
            let b = ptr[i]
            guard b >= 0x30 && b <= 0x39 else { return nil }
            let (mul, o1) = value.multipliedReportingOverflow(by: 10)
            if o1 { return nil }
            let (sum, o2) = mul.addingReportingOverflow(Int64(b - 0x30))
            if o2 { return nil }
            value = sum
            i += 1
        }
        return value > 0 ? value : nil
    }

    // MARK: - Fused parser

    private static func parseUTF8(_ buf: UnsafeBufferPointer<UInt8>) throws -> ParseResult {
        let count = buf.count
        guard count > 0, let base = buf.baseAddress else {
            throw LibraryError.listenExportUnreadable(reason: "empty file")
        }

        var pos = 0
        var scratch: [UInt8] = []
        scratch.reserveCapacity(128)

        while pos < count && (base[pos] == 0x0A || base[pos] == 0x0D) { pos += 1 }
        guard pos < count else {
            throw LibraryError.listenExportUnreadable(reason: "empty file")
        }

        // Header row
        var columns: [String: Int] = [:]
        var headerIdx = 0
        var headerDone = false
        while !headerDone {
            let f = Self.scanField(base: base, count: count, pos: &pos, needed: true, scratch: &scratch)
            let name: String = f.usedScratch
                ? scratch.withUnsafeBufferPointer { sb in
                    guard let p = sb.baseAddress else { return "" }
                    return Self.decodeTrimmed(p, start: 0, end: sb.count)
                }
                : Self.decodeTrimmed(base, start: f.start, end: f.end)
            let key = name.lowercased()
            if columns[key] == nil {
                columns[key] = headerIdx
            }
            headerIdx += 1
            headerDone = f.rowEnded
        }

        guard
            let utsIndex = columns["uts"],
            let artistIndex = columns["artist"],
            let trackIndex = columns["track"] else {
            throw LibraryError.listenExportUnreadable(reason: "header lacks uts/artist/track columns")
        }
        let albumIndex = columns["album"] ?? -1
        let mbidIndex = columns["track_mbid"] ?? -1
        let minRequiredCols = max(utsIndex, max(artistIndex, trackIndex)) + 1

        var listens: [ImportedListen] = []
        listens.reserveCapacity(max(64, count / 100))
        var malformed = 0

        @inline(__always)
        func decodeField(_ f: (start: Int, end: Int, usedScratch: Bool, rowEnded: Bool)) -> String {
            if f.usedScratch {
                return scratch.withUnsafeBufferPointer { sb in
                    guard let p = sb.baseAddress else { return "" }
                    return Self.decodeTrimmed(p, start: 0, end: sb.count)
                }
            }
            return Self.decodeTrimmed(base, start: f.start, end: f.end)
        }

        while pos < count {
            let b0 = base[pos]
            if b0 == 0x0A || b0 == 0x0D {
                pos += 1
                continue
            }

            var colIdx = 0
            var uts: Int64?
            var artist = ""
            var title = ""
            var album: String?
            var mbid: String?
            var rowDone = false

            while !rowDone {
                let needed = (colIdx == utsIndex || colIdx == artistIndex || colIdx == trackIndex || colIdx == albumIndex || colIdx == mbidIndex)
                let f = Self.scanField(base: base, count: count, pos: &pos, needed: needed, scratch: &scratch)
                if needed {
                    if colIdx == utsIndex {
                        uts = f.usedScratch
                            ? scratch.withUnsafeBufferPointer { sb in
                                guard let p = sb.baseAddress else { return nil }
                                return Self.parsePositiveInt64(p, start: 0, end: sb.count)
                            }
                            : Self.parsePositiveInt64(base, start: f.start, end: f.end)
                    } else if colIdx == artistIndex {
                        artist = decodeField(f)
                    } else if colIdx == trackIndex {
                        title = decodeField(f)
                    } else if colIdx == albumIndex {
                        let s = decodeField(f)
                        album = s.isEmpty ? nil : s
                    } else if colIdx == mbidIndex {
                        let s = decodeField(f)
                        mbid = s.isEmpty ? nil : s
                    }
                }
                colIdx += 1
                rowDone = f.rowEnded
            }

            guard colIdx >= minRequiredCols, let validUTS = uts, !artist.isEmpty, !title.isEmpty else {
                malformed += 1
                continue
            }
            listens.append(ImportedListen(
                playedAt: validUTS,
                artist: artist,
                title: title,
                album: album,
                trackMbid: mbid
            ))
        }

        return ParseResult(listens: listens, malformedRows: malformed)
    }

    // MARK: - CSV

    /// Minimal RFC 4180 tokenizer using split-state UTF-8 byte scanning and
    /// libc `memchr`: quoted fields, doubled-quote escapes, LF / CRLF / CR
    /// row endings. Blank lines are skipped.
    static func csvRows(_ text: String) -> [[String]] {
        text.utf8.withContiguousStorageIfAvailable { buf in
            Self.csvRowsUTF8(buf)
        } ?? {
            let bytes = Array(text.utf8)
            return bytes.withUnsafeBufferPointer { buf in
                Self.csvRowsUTF8(buf)
            }
        }()
    }

    private static func csvRowsUTF8(_ buf: UnsafeBufferPointer<UInt8>) -> [[String]] {
        let count = buf.count
        guard count > 0, let base = buf.baseAddress else { return [] }

        var rows: [[String]] = []
        rows.reserveCapacity(max(16, count / 100))
        var expectedCols = 8
        var scratch: [UInt8] = []
        scratch.reserveCapacity(128)
        var pos = 0

        while pos < count {
            if base[pos] == 0x0A || base[pos] == 0x0D {
                pos += 1
                continue
            }
            var row: [String] = []
            row.reserveCapacity(expectedCols)
            var rowDone = false
            while !rowDone {
                let f = Self.scanField(base: base, count: count, pos: &pos, needed: true, scratch: &scratch)
                let field = f.usedScratch
                    ? String(decoding: scratch, as: UTF8.self)
                    : String(decoding: UnsafeBufferPointer(start: base + f.start, count: f.end - f.start), as: UTF8.self)
                row.append(field)
                rowDone = f.rowEnded
            }
            if rows.isEmpty {
                expectedCols = max(1, row.count)
            }
            rows.append(row)
        }
        return rows
    }
}
