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

    struct LineBuffers {
        var timestamps: [Double] = []
        var cleanBytes: [UInt8] = []

        init(includeCleanBytes: Bool) {
            self.timestamps.reserveCapacity(4)
            if includeCleanBytes {
                self.cleanBytes.reserveCapacity(256)
            }
        }
    }

    private static func stripBOMStart(_ buf: UnsafeBufferPointer<UInt8>) -> Int {
        if buf.count >= 3, buf[0] == 0xEF, buf[1] == 0xBB, buf[2] == 0xBF {
            return 3
        }
        return 0
    }

    private static func parseDocumentUTF8(
        _ buf: UnsafeBufferPointer<UInt8>,
        trackDuration: TimeInterval?
    ) -> LyricsDocument {
        let startIdx = Self.stripBOMStart(buf)
        let n = buf.count
        var offsetMS = 0
        var sawTimestamp = false
        var result: [LyricsDocument.LyricsLine] = []
        var preSyncLines: [(Int, Int)] = []
        var buffers = LineBuffers(includeCleanBytes: true)

        var pos = startIdx
        while pos < n {
            let (lineEnd, nextPos) = Self.scanLine(buf, from: pos)
            let (tStart, tEnd) = Self.trimASCIIWhitespace(buf, start: pos, end: lineEnd)
            pos = nextPos
            guard tStart < tEnd else { continue }

            if !sawTimestamp {
                guard Self.containsTimestamp(buf, start: tStart, end: tEnd) else {
                    preSyncLines.append((tStart, tEnd))
                    continue
                }
                sawTimestamp = true
                result.reserveCapacity(max(16, (n - startIdx) / 40))
                Self.replayDocumentLines(buf, lines: preSyncLines, offsetMS: &offsetMS, buffers: &buffers, to: &result)
                preSyncLines.removeAll(keepingCapacity: false)
            }
            Self.consumeDocumentLine(buf, start: tStart, end: tEnd, offsetMS: &offsetMS, buffers: &buffers, to: &result)
        }

        if !sawTimestamp {
            return .unsynced(Self.joinLines(buf, lines: preSyncLines))
        }
        result.sort { $0.start < $1.start }
        Self.deriveEndTimes(in: &result, trackDuration: trackDuration)
        return .synced(lines: result, offsetMS: offsetMS)
    }

    private static func replayDocumentLines(
        _ buf: UnsafeBufferPointer<UInt8>,
        lines: [(Int, Int)],
        offsetMS: inout Int,
        buffers: inout LineBuffers,
        to result: inout [LyricsDocument.LyricsLine]
    ) {
        for (ps, pe) in lines {
            self.consumeDocumentLine(buf, start: ps, end: pe, offsetMS: &offsetMS, buffers: &buffers, to: &result)
        }
    }

    // swiftlint:disable:next function_parameter_count
    private static func consumeDocumentLine(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int,
        offsetMS: inout Int,
        buffers: inout LineBuffers,
        to result: inout [LyricsDocument.LyricsLine]
    ) {
        if let parsedOffset = findOffset(buf, start: start, end: end) {
            offsetMS = parsedOffset
            return
        }
        if Self.isMetaTag(buf, start: start, end: end) {
            return
        }
        Self.appendDocumentLines(buf, start: start, end: end, buffers: &buffers, to: &result)
    }

    private static func joinLines(_ buf: UnsafeBufferPointer<UInt8>, lines: [(Int, Int)]) -> String {
        guard !lines.isEmpty else { return "" }
        var totalBytes = lines.count - 1
        for (startPos, endPos) in lines {
            totalBytes += (endPos - startPos)
        }
        return String(unsafeUninitializedCapacity: totalBytes) { dst in
            var writeIdx = 0
            for (index, pair) in lines.enumerated() {
                if index > 0 {
                    dst[writeIdx] = 0x0A
                    writeIdx += 1
                }
                let len = pair.1 - pair.0
                if let base = buf.baseAddress, let outBase = dst.baseAddress {
                    (outBase + writeIdx).initialize(from: base + pair.0, count: len)
                }
                writeIdx += len
            }
            return writeIdx
        }
    }

    private static func parseLegacyUTF8(_ buf: UnsafeBufferPointer<UInt8>) -> [LyricLine] {
        let startIdx = Self.stripBOMStart(buf)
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
                guard Self.containsTimestamp(buf, start: tStart, end: tEnd) else {
                    preSyncLines.append((tStart, tEnd))
                    continue
                }
                sawTimestamp = true
                result.reserveCapacity(max(16, (n - startIdx) / 40))
                for (ps, pe) in preSyncLines {
                    Self.consumeLegacyLine(buf, start: ps, end: pe, timestamps: &timestamps, to: &result)
                }
                preSyncLines.removeAll(keepingCapacity: false)
            }
            Self.consumeLegacyLine(buf, start: tStart, end: tEnd, timestamps: &timestamps, to: &result)
        }

        if !sawTimestamp {
            return preSyncLines.map { LyricLine(text: Self.makeString(buf, start: $0.0, end: $0.1)) }
        }
        result.sort { ($0.timestamp ?? 0) < ($1.timestamp ?? 0) }
        return result
    }

    private static func consumeLegacyLine(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int,
        timestamps: inout [Double],
        to result: inout [LyricLine]
    ) {
        if isMetaTag(buf, start: start, end: end) || findOffset(buf, start: start, end: end) != nil {
            return
        }
        self.appendLegacyLines(buf, start: start, end: end, timestamps: &timestamps, to: &result)
    }

    // MARK: - Line appending

    private static func appendDocumentLines(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int,
        buffers: inout LineBuffers,
        to result: inout [LyricsDocument.LyricsLine]
    ) {
        buffers.timestamps.removeAll(keepingCapacity: true)
        var cursor = start
        while cursor < end, buf[cursor] == 0x5B {
            guard let (ts, next) = Self.parseTimestamp(buf, at: cursor, end: end, open: 0x5B, close: 0x5D) else {
                break
            }
            buffers.timestamps.append(ts)
            cursor = next
        }

        let (textStart, textEnd) = Self.trimASCIIWhitespace(buf, start: cursor, end: end)
        let textRawIsEmpty = textStart >= textEnd

        if !Self.containsByte(buf, byte: 0x3C, start: textStart, end: textEnd) {
            if buffers.timestamps.isEmpty {
                if !textRawIsEmpty {
                    let text = Self.makeString(buf, start: textStart, end: textEnd)
                    result.append(LyricsDocument.LyricsLine(start: 0, text: text, words: nil, malformed: true))
                }
            } else {
                let text = textRawIsEmpty ? "" : Self.makeString(buf, start: textStart, end: textEnd)
                for ts in buffers.timestamps {
                    result.append(LyricsDocument.LyricsLine(start: ts, text: text, words: nil))
                }
            }
            return
        }

        let (cleanText, wordTimes) = Self.extractWordTimings(
            buf,
            start: textStart,
            end: textEnd,
            cleanBytes: &buffers.cleanBytes
        )
        let wordsOrNil = wordTimes.isEmpty ? nil : wordTimes
        let text = cleanText.isEmpty ? Self.makeString(buf, start: textStart, end: textEnd) : cleanText
        if buffers.timestamps.isEmpty {
            if !textRawIsEmpty {
                result.append(LyricsDocument.LyricsLine(start: 0, text: text, words: wordsOrNil, malformed: true))
            }
        } else {
            for ts in buffers.timestamps {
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
        while cursor < end, buf[cursor] == 0x5B {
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
}
