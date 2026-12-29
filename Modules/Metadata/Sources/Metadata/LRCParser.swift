import Foundation

// MARK: - LyricLine (legacy)

/// A single lyric line with optional start timestamp.
///
/// > Note: This type is kept for callers that predate `LyricsDocument`.
/// > Prefer ``LyricsDocument`` and ``LRCParser/parseDocument(_:trackDuration:)`` in new code.
public struct LyricLine: Sendable, Equatable {
    /// Start time in seconds, or `nil` for unsynced lines.
    public let timestamp: Double?

    /// Lyric text.
    public let text: String

    public init(text: String, timestamp: Double? = nil) {
        self.timestamp = timestamp
        self.text = text
    }
}

// MARK: - LRCParser

/// Parses LRC-format lyrics into ``LyricsDocument`` or the legacy ``LyricLine`` array.
///
/// Supports:
/// - Standard `[mm:ss.xx]` (centiseconds) and `[mm:ss.xxx]` (milliseconds) timestamps.
/// - Multi-timestamp lines: `[00:10.00][00:20.00]Same line sung thrice`.
/// - Metadata tags: `[ti:]`, `[ar:]`, `[al:]`, `[by:]`, `[offset:±N]`.
/// - Enhanced / word-level `<mm:ss.xx>` within a line (stored but not used by v1 UI).
/// - Malformed lines preserved as unsynced text mixed into the timeline.
public enum LRCParser {
    // MARK: - Public API

    /// Parses `raw` into a ``LyricsDocument``.
    ///
    /// - Parameters:
    ///   - raw: Raw LRC or plain-text lyrics string.
    ///   - trackDuration: When provided, the last synced line's `end` is set to this value.
    /// - Returns: `.synced` when LRC timestamps are detected; `.unsynced` otherwise.
    public static func parseDocument(_ raw: String, trackDuration: TimeInterval? = nil) -> LyricsDocument {
        raw.utf8.withContiguousStorageIfAvailable { buf in
            Self.parseDocumentUTF8(buf, trackDuration: trackDuration)
        } ?? {
            let bytes = Array(raw.utf8)
            return bytes.withUnsafeBufferPointer { buf in
                Self.parseDocumentUTF8(buf, trackDuration: trackDuration)
            }
        }()
    }

    /// Parses `raw` lyrics string into ``LyricLine`` values (legacy API).
    ///
    /// - Returns: Unsynced lines when no LRC timestamps are detected.
    public static func parse(_ raw: String) -> [LyricLine] {
        raw.utf8.withContiguousStorageIfAvailable { buf in
            Self.parseLegacyUTF8(buf)
        } ?? {
            let bytes = Array(raw.utf8)
            return bytes.withUnsafeBufferPointer { buf in
                Self.parseLegacyUTF8(buf)
            }
        }()
    }

    // MARK: - Core UTF-8 parsers

    private static func parseDocumentUTF8(
        _ buf: UnsafeBufferPointer<UInt8>,
        trackDuration: TimeInterval?
    ) -> LyricsDocument {
        var startIdx = 0
        // Strip a leading UTF-8 BOM (U+FEFF = EF BB BF).
        if buf.count >= 3, buf[0] == 0xEF, buf[1] == 0xBB, buf[2] == 0xBF {
            startIdx = 3
        }

        let n = buf.count
        var offsetMS = 0
        var sawTimestamp = false
        var result: [LyricsDocument.LyricsLine] = []
        // Buffer lines seen before the first timestamp so we only decide synced
        // vs unsynced in a single pass over the input bytes.
        var preSyncLines: [(Int, Int)] = []
        var timestamps: [Double] = []
        timestamps.reserveCapacity(4)
        var cleanBytes: [UInt8] = []
        cleanBytes.reserveCapacity(256)

        var pos = startIdx
        while pos < n {
            let (lineEnd, nextPos) = Self.scanLine(buf, from: pos)
            let (tStart, tEnd) = Self.trimASCIIWhitespace(buf, start: pos, end: lineEnd)
            pos = nextPos

            guard tStart < tEnd else { continue }

            if !sawTimestamp {
                if Self.containsTimestamp(buf, start: tStart, end: tEnd) {
                    sawTimestamp = true
                    // Estimate capacity from line count assuming typical LRC density.
                    result.reserveCapacity(max(16, (n - startIdx) / 40))
                    // Replay earlier non-empty trimmed lines under synced rules.
                    for (ps, pe) in preSyncLines {
                        if let parsedOffset = Self.findOffset(buf, start: ps, end: pe) {
                            offsetMS = parsedOffset
                            continue
                        }
                        if Self.isMetaTag(buf, start: ps, end: pe) {
                            continue
                        }
                        Self.appendDocumentLines(
                            buf,
                            start: ps,
                            end: pe,
                            timestamps: &timestamps,
                            cleanBytes: &cleanBytes,
                            to: &result
                        )
                    }
                    preSyncLines.removeAll(keepingCapacity: false)
                } else {
                    preSyncLines.append((tStart, tEnd))
                    continue
                }
            }

            if let parsedOffset = Self.findOffset(buf, start: tStart, end: tEnd) {
                offsetMS = parsedOffset
                continue
            }
            if Self.isMetaTag(buf, start: tStart, end: tEnd) {
                continue
            }
            Self.appendDocumentLines(
                buf,
                start: tStart,
                end: tEnd,
                timestamps: &timestamps,
                cleanBytes: &cleanBytes,
                to: &result
            )
        }

        if !sawTimestamp {
            if preSyncLines.isEmpty {
                return .unsynced("")
            }
            // Join trimmed non-empty lines with '\n' in a single allocation.
            var totalBytes = preSyncLines.count - 1
            for (s, e) in preSyncLines {
                totalBytes += (e - s)
            }
            let joined = String(unsafeUninitializedCapacity: totalBytes) { dst in
                var w = 0
                for (i, pair) in preSyncLines.enumerated() {
                    if i > 0 {
                        dst[w] = 0x0A
                        w += 1
                    }
                    let len = pair.1 - pair.0
                    if let base = buf.baseAddress, let outBase = dst.baseAddress {
                        (outBase + w).initialize(from: base + pair.0, count: len)
                    }
                    w += len
                }
                return w
            }
            return .unsynced(joined)
        }

        result.sort { $0.start < $1.start }
        Self.deriveEndTimes(in: &result, trackDuration: trackDuration)
        return .synced(lines: result, offsetMS: offsetMS)
    }

    private static func parseLegacyUTF8(_ buf: UnsafeBufferPointer<UInt8>) -> [LyricLine] {
        var startIdx = 0
        if buf.count >= 3, buf[0] == 0xEF, buf[1] == 0xBB, buf[2] == 0xBF {
            startIdx = 3
        }

        let n = buf.count
        var sawTimestamp = false
        var result: [LyricLine] = []
        var preSyncLines: [(Int, Int)] = []
        var timestamps: [Double] = []
        timestamps.reserveCapacity(4)

        var pos = startIdx
        while pos < n {
            let (lineEnd, nextPos) = Self.scanLine(buf, from: pos)
            let (tStart, tEnd) = Self.trimASCIIWhitespace(buf, start: pos, end: lineEnd)
            pos = nextPos

            guard tStart < tEnd else { continue }

            if !sawTimestamp {
                if Self.containsTimestamp(buf, start: tStart, end: tEnd) {
                    sawTimestamp = true
                    result.reserveCapacity(max(16, (n - startIdx) / 40))
                    for (ps, pe) in preSyncLines {
                        if Self.isMetaTag(buf, start: ps, end: pe) { continue }
                        if Self.findOffset(buf, start: ps, end: pe) != nil { continue }
                        Self.appendLegacyLines(
                            buf,
                            start: ps,
                            end: pe,
                            timestamps: &timestamps,
                            to: &result
                        )
                    }
                    preSyncLines.removeAll(keepingCapacity: false)
                } else {
                    preSyncLines.append((tStart, tEnd))
                    continue
                }
            }

            if Self.isMetaTag(buf, start: tStart, end: tEnd) { continue }
            if Self.findOffset(buf, start: tStart, end: tEnd) != nil { continue }
            Self.appendLegacyLines(
                buf,
                start: tStart,
                end: tEnd,
                timestamps: &timestamps,
                to: &result
            )
        }

        if !sawTimestamp {
            return preSyncLines.map { LyricLine(text: Self.makeString(buf, start: $0.0, end: $0.1)) }
        }

        result.sort { ($0.timestamp ?? 0) < ($1.timestamp ?? 0) }
        return result
    }

    // MARK: - Line appending

    private static func appendDocumentLines(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int,
        timestamps: inout [Double],
        cleanBytes: inout [UInt8],
        to result: inout [LyricsDocument.LyricsLine]
    ) {
        timestamps.removeAll(keepingCapacity: true)
        var cursor = start
        while cursor < end, buf[cursor] == 0x5B /* [ */ {
            guard let (ts, next) = Self.parseTimestamp(buf, at: cursor, end: end, open: 0x5B, close: 0x5D) else {
                break
            }
            timestamps.append(ts)
            cursor = next
        }

        let (textStart, textEnd) = Self.trimASCIIWhitespace(buf, start: cursor, end: end)
        let textRawIsEmpty = textStart >= textEnd

        if !Self.containsByte(buf, byte: 0x3C /* < */, start: textStart, end: textEnd) {
            if timestamps.isEmpty {
                if !textRawIsEmpty {
                    result.append(LyricsDocument.LyricsLine(
                        start: 0,
                        text: Self.makeString(buf, start: textStart, end: textEnd),
                        words: nil,
                        malformed: true
                    ))
                }
            } else {
                let text = textRawIsEmpty ? "" : Self.makeString(buf, start: textStart, end: textEnd)
                for ts in timestamps {
                    result.append(LyricsDocument.LyricsLine(start: ts, text: text, words: nil))
                }
            }
            return
        }

        let (cleanText, wordTimes) = Self.extractWordTimings(buf, start: textStart, end: textEnd, cleanBytes: &cleanBytes)
        let wordsOrNil = wordTimes.isEmpty ? nil : wordTimes

        if timestamps.isEmpty {
            if !textRawIsEmpty {
                let text = cleanText.isEmpty ? Self.makeString(buf, start: textStart, end: textEnd) : cleanText
                result.append(LyricsDocument.LyricsLine(
                    start: 0,
                    text: text,
                    words: wordsOrNil,
                    malformed: true
                ))
            }
        } else {
            let text = cleanText.isEmpty ? Self.makeString(buf, start: textStart, end: textEnd) : cleanText
            for ts in timestamps {
                result.append(LyricsDocument.LyricsLine(start: ts, text: text, words: wordsOrNil))
            }
        }
    }

    private static func appendLegacyLines(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int,
        timestamps: inout [Double],
        to result: inout [LyricLine]
    ) {
        timestamps.removeAll(keepingCapacity: true)
        var cursor = start
        while cursor < end, buf[cursor] == 0x5B /* [ */ {
            guard let (ts, next) = Self.parseTimestamp(buf, at: cursor, end: end, open: 0x5B, close: 0x5D) else {
                break
            }
            timestamps.append(ts)
            cursor = next
        }

        let (textStart, textEnd) = Self.trimASCIIWhitespace(buf, start: cursor, end: end)
        if timestamps.isEmpty {
            if textStart < textEnd {
                result.append(LyricLine(text: Self.makeString(buf, start: textStart, end: textEnd)))
            }
        } else {
            let text = textStart < textEnd ? Self.makeString(buf, start: textStart, end: textEnd) : ""
            for ts in timestamps {
                result.append(LyricLine(text: text, timestamp: ts))
            }
        }
    }

    // MARK: - Word timing extraction

    /// Strips enhanced `<mm:ss.xx>` markers from `buf[start..<end]`, returning
    /// clean display text and an array of ``LyricsDocument/WordTime`` values.
    private static func extractWordTimings(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int,
        cleanBytes: inout [UInt8]
    ) -> (cleanText: String, words: [LyricsDocument.WordTime]) {
        var words: [LyricsDocument.WordTime] = []
        cleanBytes.removeAll(keepingCapacity: true)
        var pendingTS: Double?
        var prefixStart = -1
        var prefixEnd = -1
        var segStart = start
        var i = start
        var sawMarker = false

        while i < end {
            if buf[i] == 0x3C /* < */,
               let (ts, next) = Self.parseTimestamp(buf, at: i, end: end, open: 0x3C, close: 0x3E) {
                if !sawMarker {
                    sawMarker = true
                    words.reserveCapacity(8)
                }
                if i > segStart || (pendingTS != nil && prefixStart >= 0) {
                    if let prev = pendingTS {
                        let word: String
                        if prefixStart >= 0, let base = buf.baseAddress {
                            var tmp: [UInt8] = []
                            tmp.reserveCapacity((prefixEnd - prefixStart) + (i - segStart))
                            tmp.append(contentsOf: UnsafeBufferPointer(start: base + prefixStart, count: prefixEnd - prefixStart))
                            if i > segStart {
                                tmp.append(contentsOf: UnsafeBufferPointer(start: base + segStart, count: i - segStart))
                            }
                            cleanBytes.append(contentsOf: tmp)
                            word = String(decoding: tmp, as: UTF8.self)
                            prefixStart = -1
                        } else {
                            if let base = buf.baseAddress {
                                cleanBytes.append(contentsOf: UnsafeBufferPointer(start: base + segStart, count: i - segStart))
                            }
                            word = Self.makeString(buf, start: segStart, end: i)
                        }
                        words.append(LyricsDocument.WordTime(start: prev, word: word))
                    } else {
                        // Text before the first marker stays attached to the first timed word,
                        // matching the legacy scanner.
                        prefixStart = segStart
                        prefixEnd = i
                    }
                }
                pendingTS = ts
                i = next
                segStart = next
            } else {
                i += 1
            }
        }

        if !sawMarker {
            return (Self.makeString(buf, start: start, end: end), [])
        }

        if end > segStart || prefixStart >= 0 {
            if let prev = pendingTS {
                if prefixStart >= 0, let base = buf.baseAddress {
                    var tmp: [UInt8] = []
                    tmp.reserveCapacity((prefixEnd - prefixStart) + (end - segStart))
                    tmp.append(contentsOf: UnsafeBufferPointer(start: base + prefixStart, count: prefixEnd - prefixStart))
                    if end > segStart {
                        tmp.append(contentsOf: UnsafeBufferPointer(start: base + segStart, count: end - segStart))
                    }
                    cleanBytes.append(contentsOf: tmp)
                    words.append(LyricsDocument.WordTime(start: prev, word: String(decoding: tmp, as: UTF8.self)))
                } else {
                    if let base = buf.baseAddress {
                        cleanBytes.append(contentsOf: UnsafeBufferPointer(start: base + segStart, count: end - segStart))
                    }
                    words.append(LyricsDocument.WordTime(
                        start: prev,
                        word: Self.makeString(buf, start: segStart, end: end)
                    ))
                }
            } else if end > segStart, let base = buf.baseAddress {
                cleanBytes.append(contentsOf: UnsafeBufferPointer(start: base + segStart, count: end - segStart))
            }
        }

        let trimmed = cleanBytes.withUnsafeBufferPointer { cbuf in
            let (ts, te) = Self.trimASCIIWhitespace(cbuf, start: 0, end: cbuf.count)
            return Self.makeString(cbuf, start: ts, end: te)
        }
        return (trimmed, words)
    }

    // MARK: - Derive end times

    /// Derives `end` times from the next line's `start` (minus a 50ms gap).
    /// The last line ends at `trackDuration` when one is given.
    private static func deriveEndTimes(
        in sorted: inout [LyricsDocument.LyricsLine],
        trackDuration: TimeInterval?
    ) {
        let count = sorted.count
        guard count > 0 else { return }
        for idx in 0 ..< count - 1 {
            sorted[idx].end = sorted[idx + 1].start - 0.05
        }
        if let dur = trackDuration {
            sorted[count - 1].end = dur
        }
    }

    // MARK: - Fast UTF-8 / ASCII primitives

    /// Scans one line starting at `from`, handling `\n`, `\r\n`, `\r`, and
    /// Unicode line separators (`U+0085`, `U+2028`, `U+2029`).
    @inline(__always)
    private static func scanLine(
        _ buf: UnsafeBufferPointer<UInt8>,
        from start: Int
    ) -> (lineEnd: Int, nextPos: Int) {
        let n = buf.count
        var i = start
        while i < n {
            let b = buf[i]
            if b == 0x0A /* \n */ {
                return (i, i + 1)
            }
            if b == 0x0D /* \r */ {
                if i + 1 < n, buf[i + 1] == 0x0A {
                    return (i, i + 2)
                }
                return (i, i + 1)
            }
            if b == 0x0B || b == 0x0C {
                return (i, i + 1)
            }
            if b == 0xC2, i + 1 < n, buf[i + 1] == 0x85 {
                return (i, i + 2)
            }
            if b == 0xE2, i + 2 < n, buf[i + 1] == 0x80, (buf[i + 2] == 0xA8 || buf[i + 2] == 0xA9) {
                return (i, i + 3)
            }
            i += 1
        }
        return (n, n)
    }

    @inline(__always)
    private static func isASCIIWhitespace(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09
    }

    @inline(__always)
    private static func trimASCIIWhitespace(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int
    ) -> (Int, Int) {
        var s = start
        var e = end
        while s < e, Self.isASCIIWhitespace(buf[s]) { s += 1 }
        while e > s, Self.isASCIIWhitespace(buf[e - 1]) { e -= 1 }
        return (s, e)
    }

    @inline(__always)
    private static func isDigit(_ b: UInt8) -> Bool {
        b >= 0x30 && b <= 0x39
    }

    @inline(__always)
    private static func containsByte(
        _ buf: UnsafeBufferPointer<UInt8>,
        byte: UInt8,
        start: Int,
        end: Int
    ) -> Bool {
        var i = start
        while i < end {
            if buf[i] == byte { return true }
            i += 1
        }
        return false
    }

    /// Parses `[(\d{1,3}):(\d{2})\.(\d{2,3})]` (or `<...>` with `open`/`close`)
    /// starting exactly at `at`.
    @inline(__always)
    private static func parseTimestamp(
        _ buf: UnsafeBufferPointer<UInt8>,
        at start: Int,
        end: Int,
        open: UInt8,
        close: UInt8
    ) -> (Double, Int)? {
        // Shortest valid timestamp is `[0:00.00]` = 9 bytes.
        guard start + 9 <= end, buf[start] == open else { return nil }
        var i = start + 1

        // Minutes: 1 to 3 digits.
        var minutes = 0
        var mmCount = 0
        while i < end, mmCount < 3, Self.isDigit(buf[i]) {
            minutes = minutes * 10 + Int(buf[i] - 0x30)
            mmCount += 1
            i += 1
        }
        guard mmCount >= 1, i + 6 <= end, buf[i] == 0x3A /* : */ else { return nil }
        i += 1

        // Seconds: exactly 2 digits.
        let s1 = buf[i]
        let s2 = buf[i + 1]
        guard Self.isDigit(s1), Self.isDigit(s2), buf[i + 2] == 0x2E /* . */ else { return nil }
        let seconds = Int(s1 - 0x30) * 10 + Int(s2 - 0x30)
        i += 3

        // Sub-second: 2 or 3 digits.
        let f1 = buf[i]
        let f2 = buf[i + 1]
        guard Self.isDigit(f1), Self.isDigit(f2) else { return nil }
        var sub = Int(f1 - 0x30) * 10 + Int(f2 - 0x30)
        i += 2

        let subVal: Double
        if i < end, Self.isDigit(buf[i]) {
            sub = sub * 10 + Int(buf[i] - 0x30)
            i += 1
            subVal = Double(sub) / 1000.0
        } else {
            subVal = Double(sub) / 100.0
        }

        guard i < end, buf[i] == close else { return nil }
        return (Double(minutes * 60 + seconds) + subVal, i + 1)
    }

    @inline(__always)
    private static func containsTimestamp(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int
    ) -> Bool {
        var i = start
        while i + 9 <= end {
            if buf[i] == 0x5B /* [ */ {
                if Self.parseTimestamp(buf, at: i, end: end, open: 0x5B, close: 0x5D) != nil {
                    return true
                }
            }
            i += 1
        }
        return false
    }

    /// Matches `#/^\[(?:ti|ar|al|by|length|re|ve):/#` at `start`.
    @inline(__always)
    private static func isMetaTag(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int
    ) -> Bool {
        let len = end - start
        guard len >= 4, buf[start] == 0x5B /* [ */ else { return false }
        if buf[start + 3] == 0x3A /* : */ {
            let b1 = buf[start + 1]
            let b2 = buf[start + 2]
            return (b1 == 0x74 && b2 == 0x69) || // ti
                (b1 == 0x61 && b2 == 0x72) ||    // ar
                (b1 == 0x61 && b2 == 0x6C) ||    // al
                (b1 == 0x62 && b2 == 0x79) ||    // by
                (b1 == 0x72 && b2 == 0x65) ||    // re
                (b1 == 0x76 && b2 == 0x65)       // ve
        }
        if len >= 8, buf[start + 7] == 0x3A /* : */ {
            return buf[start + 1] == 0x6C && // l
                buf[start + 2] == 0x65 &&    // e
                buf[start + 3] == 0x6E &&    // n
                buf[start + 4] == 0x67 &&    // g
                buf[start + 5] == 0x74 &&    // t
                buf[start + 6] == 0x68       // h
        }
        return false
    }

    /// Matches `#/\[offset:\s*([+-]?\d+)\s*\]/#` anywhere in `buf[start..<end]`.
    private static func findOffset(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int
    ) -> Int? {
        // Shortest valid: `[offset:0]` = 10 bytes.
        guard end - start >= 10 else { return nil }
        var i = start
        let limit = end - 10
        while i <= limit {
            if buf[i] == 0x5B, // [
               buf[i + 1] == 0x6F, // o
               buf[i + 2] == 0x66, // f
               buf[i + 3] == 0x66, // f
               buf[i + 4] == 0x73, // s
               buf[i + 5] == 0x65, // e
               buf[i + 6] == 0x74, // t
               buf[i + 7] == 0x3A  // :
            {
                var j = i + 8
                while j < end, Self.isASCIIWhitespace(buf[j]) { j += 1 }
                var negative = false
                if j < end {
                    if buf[j] == 0x2D /* - */ {
                        negative = true
                        j += 1
                    } else if buf[j] == 0x2B /* + */ {
                        j += 1
                    }
                }
                let digitsStart = j
                var val = 0
                while j < end, Self.isDigit(buf[j]) {
                    let digit = Int(buf[j] - 0x30)
                    let (mul, overflow1) = val.multipliedReportingOverflow(by: 10)
                    let (add, overflow2) = mul.addingReportingOverflow(digit)
                    if overflow1 || overflow2 {
                        val = 0
                        while j < end, Self.isDigit(buf[j]) { j += 1 }
                        while j < end, Self.isASCIIWhitespace(buf[j]) { j += 1 }
                        if j < end, buf[j] == 0x5D { return 0 }
                        break
                    }
                    val = add
                    j += 1
                }
                if j > digitsStart {
                    while j < end, Self.isASCIIWhitespace(buf[j]) { j += 1 }
                    if j < end, buf[j] == 0x5D /* ] */ {
                        return negative ? -val : val
                    }
                }
            }
            i += 1
        }
        return nil
    }

    @inline(__always)
    private static func makeString(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int
    ) -> String {
        guard start < end, let base = buf.baseAddress else { return "" }
        return String(decoding: UnsafeBufferPointer(start: base + start, count: end - start), as: UTF8.self)
    }
}
