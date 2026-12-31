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

    struct FieldSpan {
        let start: Int
        let end: Int
        let usedScratch: Bool
        let rowEnded: Bool
    }

    struct ColumnMap {
        let uts: Int
        let artist: Int
        let track: Int
        let album: Int
        let mbid: Int

        var minRequired: Int {
            max(self.uts, max(self.artist, self.track)) + 1
        }

        func needs(column colIdx: Int) -> Bool {
            colIdx == self.uts || colIdx == self.artist || colIdx == self.track || colIdx == self.album || colIdx == self.mbid
        }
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

    // MARK: - Fused parser

    private static func parseUTF8(_ buf: UnsafeBufferPointer<UInt8>) throws -> ParseResult {
        let count = buf.count
        guard count > 0, let base = buf.baseAddress else {
            throw LibraryError.listenExportUnreadable(reason: "empty file")
        }

        var cursor = CSVCursor(base: base, count: count)
        cursor.skipLineBreaks()
        guard cursor.pos < count else {
            throw LibraryError.listenExportUnreadable(reason: "empty file")
        }

        let map = try Self.parseHeader(&cursor)
        var listens: [ImportedListen] = []
        listens.reserveCapacity(max(64, count / 100))
        var malformed = 0

        while cursor.pos < count {
            let b0 = base[cursor.pos]
            if b0 == 0x0A || b0 == 0x0D {
                cursor.pos += 1
                continue
            }
            switch Self.parseRow(&cursor, map: map) {
            case let .listen(listen):
                listens.append(listen)

            case .malformed:
                malformed += 1

            case .blank:
                break
            }
        }

        return ParseResult(listens: listens, malformedRows: malformed)
    }

    private static func parseHeader(_ cursor: inout CSVCursor) throws -> ColumnMap {
        var columns: [String: Int] = [:]
        var headerIdx = 0
        var headerDone = false
        while !headerDone {
            let field = cursor.scanField(needed: true)
            let key = cursor.decodeField(field).lowercased()
            if columns[key] == nil {
                columns[key] = headerIdx
            }
            headerIdx += 1
            headerDone = field.rowEnded
        }
        guard let utsIndex = columns["uts"],
              let artistIndex = columns["artist"],
              let trackIndex = columns["track"] else {
            throw LibraryError.listenExportUnreadable(reason: "header lacks uts/artist/track columns")
        }
        return ColumnMap(
            uts: utsIndex,
            artist: artistIndex,
            track: trackIndex,
            album: columns["album"] ?? -1,
            mbid: columns["track_mbid"] ?? -1
        )
    }

    private enum RowParseResult {
        case listen(ImportedListen)
        case malformed
        case blank
    }

    private static func parseRow(_ cursor: inout CSVCursor, map: ColumnMap) -> RowParseResult {
        var colIdx = 0
        var acc = RowAccumulator()
        var rowDone = false
        var firstFieldEmpty = false

        while !rowDone {
            let needed = map.needs(column: colIdx)
            let field = cursor.scanField(needed: needed)
            if colIdx == 0 {
                firstFieldEmpty = field.usedScratch ? cursor.scratch.isEmpty : field.start == field.end
            }
            if needed {
                Self.assignColumn(colIdx, field: field, cursor: cursor, map: map, into: &acc)
            }
            colIdx += 1
            rowDone = field.rowEnded
        }

        if colIdx == 1, firstFieldEmpty {
            return .blank
        }
        guard colIdx >= map.minRequired, let validUTS = acc.uts, !acc.artist.isEmpty, !acc.title.isEmpty else {
            return .malformed
        }
        return .listen(ImportedListen(
            playedAt: validUTS,
            artist: acc.artist,
            title: acc.title,
            album: acc.album,
            trackMbid: acc.mbid
        ))
    }

    private struct RowAccumulator {
        var uts: Int64?
        var artist = ""
        var title = ""
        var album: String?
        var mbid: String?
    }

    private static func assignColumn(
        _ colIdx: Int,
        field: FieldSpan,
        cursor: CSVCursor,
        map: ColumnMap,
        into acc: inout RowAccumulator
    ) {
        if colIdx == map.uts {
            acc.uts = cursor.parsePositiveInt64(field)
        } else if colIdx == map.artist {
            acc.artist = cursor.decodeField(field)
        } else if colIdx == map.track {
            acc.title = cursor.decodeField(field)
        } else if colIdx == map.album {
            let value = cursor.decodeField(field)
            acc.album = value.isEmpty ? nil : value
        } else if colIdx == map.mbid {
            let value = cursor.decodeField(field)
            acc.mbid = value.isEmpty ? nil : value
        }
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
        var cursor = CSVCursor(base: base, count: count)

        while cursor.pos < count {
            if base[cursor.pos] == 0x0A || base[cursor.pos] == 0x0D {
                cursor.pos += 1
                continue
            }
            var row: [String] = []
            row.reserveCapacity(expectedCols)
            var rowDone = false
            while !rowDone {
                let field = cursor.scanField(needed: true)
                row.append(cursor.decodeRawField(field))
                rowDone = field.rowEnded
            }
            if row.count == 1, row[0].isEmpty {
                continue
            }
            if rows.isEmpty {
                expectedCols = max(1, row.count)
            }
            rows.append(row)
        }
        return rows
    }
}
