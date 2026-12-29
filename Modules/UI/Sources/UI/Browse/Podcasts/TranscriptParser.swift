import Foundation
import Persistence

// MARK: - Cue types

/// One transcript cue. `end` is nil when the source format gives no end time.
public struct TranscriptCue: Sendable, Hashable, Identifiable {
    public let id: Int
    public let start: TimeInterval
    public let end: TimeInterval?
    public let speaker: String?
    public let text: String

    public init(id: Int, start: TimeInterval, end: TimeInterval?, speaker: String?, text: String) {
        self.id = id
        self.start = start
        self.end = end
        self.speaker = speaker
        self.text = text
    }
}

/// A parsed transcript: timed cues, or one plain block when there is no timing.
public enum TranscriptContent: Sendable, Hashable {
    case timed([TranscriptCue])
    case plain(String)
}

// MARK: - TranscriptParser

/// Pure, I/O-free transcript parser. Best-effort: a malformed body for any format
/// degrades to `.plain(content)` rather than failing the viewer.
///
/// Lives in `UI` (not `Podcasts`) because it is consumed at view time and `UI`
/// must not import `Podcasts`; it shares only the `TranscriptFormat` discriminator
/// via `Persistence`. The fetch/cache parser-free path lives in `Podcasts`.
enum TranscriptParser {
    static func parse(_ content: String, format: TranscriptFormat) -> TranscriptContent {
        switch format {
        case .vtt:
            return Self.parseCues(content)

        case .srt:
            return Self.parseCues(content)

        case .json:
            let body = Self.stripBOM(content)
            return Self.parseJSON(body)

        case .html:
            return .plain(Self.stripHTML(content))

        case .plain:
            return .plain(Self.stripBOM(content))
        }
    }

    // MARK: - VTT / SRT (single-pass zero-regex UTF-8 scanner)

    /// Parses WebVTT and SRT in a single pass over UTF-8 bytes without allocating
    /// normalized string copies, line arrays, or compiling ICU regexes.
    private static func parseCues(_ content: String) -> TranscriptContent {
        let cues: [TranscriptCue] = content.utf8.withContiguousStorageIfAvailable { buf in
            Self.parseCuesUTF8(buf)
        } ?? {
            let bytes = Array(content.utf8)
            return bytes.withUnsafeBufferPointer { buf in
                Self.parseCuesUTF8(buf)
            }
        }()
        return cues.isEmpty ? .plain(Self.stripBOM(content)) : .timed(cues)
    }

    private static func parseCuesUTF8(_ buf: UnsafeBufferPointer<UInt8>) -> [TranscriptCue] {
        let n = buf.count
        var pos = (n >= 3 && buf[0] == 0xEF && buf[1] == 0xBB && buf[2] == 0xBF) ? 3 : 0
        var cues: [TranscriptCue] = []
        cues.reserveCapacity(max(16, (n - pos) / 85))

        // Reusable scratch buffers for multi-line cue text / tag stripping.
        var cueBytes: [UInt8] = []
        cueBytes.reserveCapacity(256)
        var strippedBytes: [UInt8] = []
        strippedBytes.reserveCapacity(256)
        var textLines: [(Int, Int)] = []
        textLines.reserveCapacity(4)

        while pos < n {
            // Skip blank lines between blocks (line containing zero bytes).
            let (firstEnd, afterFirst) = Self.nextLine(buf, from: pos)
            if firstEnd == pos {
                pos = afterFirst
                continue
            }

            // Collect non-empty lines until blank line (double newline) or EOF.
            var timingStart = -1
            var timingEnd = -1
            var arrowIdx = -1
            textLines.removeAll(keepingCapacity: true)

            var lineStart = pos
            var lineEnd = firstEnd
            var nextPos = afterFirst

            while true {
                if lineEnd > lineStart {
                    if timingStart < 0 {
                        let a = Self.findArrow(buf, start: lineStart, end: lineEnd)
                        if a >= 0 {
                            timingStart = lineStart
                            timingEnd = lineEnd
                            arrowIdx = a
                        }
                    } else {
                        textLines.append((lineStart, lineEnd))
                    }
                }
                if nextPos >= n {
                    pos = n
                    break
                }
                // Check for blank line delimiter (matches "\n\n" after CRLF/CR normalization).
                let (nsEnd, nsNext) = Self.nextLine(buf, from: nextPos)
                if nsEnd == nextPos {
                    pos = nsNext
                    break
                }
                lineStart = nextPos
                lineEnd = nsEnd
                nextPos = nsNext
            }

            guard timingStart >= 0, !textLines.isEmpty else { continue }

            // Ensure there is only one "-->" on the timing line (matches endpoints.count == 2).
            let afterArrow = arrowIdx + 3
            if Self.findArrow(buf, start: afterArrow, end: timingEnd) >= 0 { continue }

            guard let start = Self.parseTimestamp(buf, start: timingStart, end: arrowIdx) else { continue }

            // End timestamp is the first whitespace-delimited token after "-->".
            let (eStart, eEnd) = Self.firstToken(buf, start: afterArrow, end: timingEnd)
            let end: TimeInterval? = (eStart < eEnd) ? Self.parseTimestamp(buf, start: eStart, end: eEnd) : nil

            // Fast path: single-line cue with no '<' (no voice tag or inline markup).
            if textLines.count == 1 {
                let (ts, te) = textLines[0]
                if !Self.containsByte(buf, byte: 0x3C /* < */, start: ts, end: te) {
                    let (trimS, trimE) = Self.trimWhitespace(buf, start: ts, end: te)
                    let text = Self.makeString(buf, start: trimS, end: trimE)
                    cues.append(TranscriptCue(id: cues.count, start: start, end: end, speaker: nil, text: text))
                    continue
                }
                let (speaker, text) = Self.extractVoiceAndStrip(
                    buf,
                    start: ts,
                    end: te,
                    scratch: &strippedBytes
                )
                cues.append(TranscriptCue(id: cues.count, start: start, end: end, speaker: speaker, text: text))
            } else {
                // Join multi-line cue text with '\n' in reusable buffer.
                cueBytes.removeAll(keepingCapacity: true)
                var hasAngle = false
                if let base = buf.baseAddress {
                    for (idx, line) in textLines.enumerated() {
                        if idx > 0 { cueBytes.append(0x0A) }
                        let len = line.1 - line.0
                        if !hasAngle, Self.containsByte(buf, byte: 0x3C, start: line.0, end: line.1) {
                            hasAngle = true
                        }
                        cueBytes.append(contentsOf: UnsafeBufferPointer(start: base + line.0, count: len))
                    }
                }
                let (speaker, text): (String?, String) = cueBytes.withUnsafeBufferPointer { cbuf in
                    if !hasAngle {
                        let (trimS, trimE) = Self.trimWhitespace(cbuf, start: 0, end: cbuf.count)
                        return (nil, Self.makeString(cbuf, start: trimS, end: trimE))
                    }
                    return Self.extractVoiceAndStrip(
                        cbuf,
                        start: 0,
                        end: cbuf.count,
                        scratch: &strippedBytes
                    )
                }
                cues.append(TranscriptCue(id: cues.count, start: start, end: end, speaker: speaker, text: text))
            }
        }
        return cues
    }

    /// Parses `HH:MM:SS.mmm`, `MM:SS.mmm`, or `SS.mmm` (`.` or `,` decimal)
    /// directly from ASCII bytes without allocating a `String`.
    @inline(__always)
    private static func parseTimestamp(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int
    ) -> TimeInterval? {
        let (s, e) = Self.trimWhitespace(buf, start: start, end: end)
        guard s < e else { return nil }

        var total = 0.0
        var i = s
        while i < e {
            var intPart = 0.0
            var sawDigit = false
            while i < e {
                let b = buf[i]
                if b >= 0x30 && b <= 0x39 {
                    intPart = intPart * 10.0 + Double(b - 0x30)
                    sawDigit = true
                    i += 1
                } else {
                    break
                }
            }
            var fracPart = 0.0
            if i < e, buf[i] == 0x2E /* . */ || buf[i] == 0x2C /* , */ {
                i += 1
                var place = 0.1
                while i < e {
                    let b = buf[i]
                    if b >= 0x30 && b <= 0x39 {
                        fracPart += Double(b - 0x30) * place
                        place *= 0.1
                        sawDigit = true
                        i += 1
                    } else {
                        break
                    }
                }
            }
            guard sawDigit else { return nil }
            total = total * 60.0 + (intPart + fracPart)
            if i < e {
                guard buf[i] == 0x3A /* : */ else { return nil }
                i += 1
            }
        }
        return total
    }

    /// Lifts the first `<v Speaker>` voice tag into `speaker` and strips every
    /// `<[^>]+>` inline tag in a single pass with zero regexes.
    private static func extractVoiceAndStrip(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int,
        scratch: inout [UInt8]
    ) -> (speaker: String?, text: String) {
        scratch.removeAll(keepingCapacity: true)
        var speaker: String?
        var i = start

        guard let base = buf.baseAddress else { return (nil, "") }
        while i < end {
            let b = base[i]
            if b == 0x3C /* < */ {
                var j = i + 1
                while j < end, base[j] != 0x3E /* > */ { j += 1 }
                if j < end {
                    if speaker == nil,
                       i + 3 < j,
                       base[i + 1] == 0x76 /* v */,
                       Self.isHorizontalOrVerticalWS(base[i + 2]) {
                        var spStart = i + 3
                        while spStart < j, Self.isHorizontalOrVerticalWS(base[spStart]) { spStart += 1 }
                        var spEnd = j
                        while spEnd > spStart, Self.isHorizontalOrVerticalWS(base[spEnd - 1]) { spEnd -= 1 }
                        if spStart < spEnd {
                            speaker = Self.makeString(buf, start: spStart, end: spEnd)
                        }
                    }
                    i = j + 1
                    continue
                }
                scratch.append(0x3C)
                i += 1
            } else {
                let runStart = i
                i += 1
                while i < end, base[i] != 0x3C { i += 1 }
                scratch.append(contentsOf: UnsafeBufferPointer(start: base + runStart, count: i - runStart))
            }
        }

        let text = scratch.withUnsafeBufferPointer { sbuf in
            let (ts, te) = Self.trimWhitespace(sbuf, start: 0, end: sbuf.count)
            return Self.makeString(sbuf, start: ts, end: te)
        }
        return (speaker, text)
    }

    // MARK: - JSON (Podcasting 2.0)

    private static func parseJSON(_ content: String) -> TranscriptContent {
        guard let data = content.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(JSONTranscriptDocument.self, from: data),
              let segments = decoded.segments, !segments.isEmpty else {
            return .plain(content)
        }
        var cues: [TranscriptCue] = []
        cues.reserveCapacity(segments.count)
        for segment in segments {
            let text = (segment.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            cues.append(TranscriptCue(
                id: cues.count,
                start: segment.startTime ?? 0,
                end: segment.endTime,
                speaker: segment.speaker,
                text: text
            ))
        }
        return cues.isEmpty ? .plain(content) : .timed(cues)
    }

    // MARK: - HTML stripper (single-pass zero-regex UTF-8)

    private static func stripHTML(_ content: String) -> String {
        content.utf8.withContiguousStorageIfAvailable { buf in
            Self.stripHTMLUTF8(buf)
        } ?? {
            let bytes = Array(content.utf8)
            return bytes.withUnsafeBufferPointer { buf in
                Self.stripHTMLUTF8(buf)
            }
        }()
    }

    private static func stripHTMLUTF8(_ buf: UnsafeBufferPointer<UInt8>) -> String {
        let n = buf.count
        let start = (n >= 3 && buf[0] == 0xEF && buf[1] == 0xBB && buf[2] == 0xBF) ? 3 : 0
        guard start < n, let srcBase = buf.baseAddress else { return "" }

        return String(unsafeUninitializedCapacity: n - start) { dst in
            guard let dstBase = dst.baseAddress else { return 0 }
            var i = start
            var w = 0
            var pendingSpace = false
            var atLineStart = true

            while i < n {
                let b = srcBase[i]
                if b == 0x3C /* < */ {
                    // Skip `<script[\s\S]*?</script>`.
                    if i + 7 <= n,
                       srcBase[i + 1] == 0x73, srcBase[i + 2] == 0x63, srcBase[i + 3] == 0x72,
                       srcBase[i + 4] == 0x69, srcBase[i + 5] == 0x70, srcBase[i + 6] == 0x74 {
                        var closeIdx = i + 7
                        var foundClose = false
                        while closeIdx + 9 <= n {
                            if srcBase[closeIdx] == 0x3C,
                               srcBase[closeIdx + 1] == 0x2F,
                               srcBase[closeIdx + 2] == 0x73,
                               srcBase[closeIdx + 3] == 0x63,
                               srcBase[closeIdx + 4] == 0x72,
                               srcBase[closeIdx + 5] == 0x69,
                               srcBase[closeIdx + 6] == 0x70,
                               srcBase[closeIdx + 7] == 0x74,
                               srcBase[closeIdx + 8] == 0x3E {
                                i = closeIdx + 9
                                foundClose = true
                                break
                            }
                            closeIdx += 1
                        }
                        if foundClose {
                            continue
                        }
                    }
                    // Replace `<[^>]+>` with a single space.
                    var j = i + 1
                    while j < n, srcBase[j] != 0x3E /* > */ { j += 1 }
                    if j < n, j > i + 1 {
                        if !atLineStart { pendingSpace = true }
                        i = j + 1
                        continue
                    }
                    if pendingSpace { dstBase[w] = 0x20; w += 1; pendingSpace = false }
                    dstBase[w] = 0x3C; w += 1; atLineStart = false
                    i += 1
                } else if b == 0x26 /* & */ {
                    let rem = n - i
                    let emitted: UInt8?
                    if rem >= 5, srcBase[i + 1] == 0x61, srcBase[i + 2] == 0x6D, srcBase[i + 3] == 0x70, srcBase[i + 4] == 0x3B {
                        emitted = 0x26; i += 5 // &amp;
                    } else if rem >= 4, srcBase[i + 1] == 0x6C, srcBase[i + 2] == 0x74, srcBase[i + 3] == 0x3B {
                        emitted = 0x3C; i += 4 // &lt;
                    } else if rem >= 4, srcBase[i + 1] == 0x67, srcBase[i + 2] == 0x74, srcBase[i + 3] == 0x3B {
                        emitted = 0x3E; i += 4 // &gt;
                    } else if rem >= 6, srcBase[i + 1] == 0x71, srcBase[i + 2] == 0x75, srcBase[i + 3] == 0x6F, srcBase[i + 4] == 0x74, srcBase[i + 5] == 0x3B {
                        emitted = 0x22; i += 6 // &quot;
                    } else if rem >= 5, srcBase[i + 1] == 0x23, srcBase[i + 2] == 0x33, srcBase[i + 3] == 0x39, srcBase[i + 4] == 0x3B {
                        emitted = 0x27; i += 5 // &#39;
                    } else if rem >= 6, srcBase[i + 1] == 0x6E, srcBase[i + 2] == 0x62, srcBase[i + 3] == 0x73, srcBase[i + 4] == 0x70, srcBase[i + 5] == 0x3B {
                        if !atLineStart { pendingSpace = true }
                        i += 6; continue // &nbsp;
                    } else {
                        emitted = 0x26; i += 1
                    }
                    if let ch = emitted {
                        if pendingSpace { dstBase[w] = 0x20; w += 1; pendingSpace = false }
                        dstBase[w] = ch; w += 1; atLineStart = false
                    }
                } else if b == 0x20 || b == 0x09 {
                    if !atLineStart { pendingSpace = true }
                    i += 1
                    while i < n, srcBase[i] == 0x20 || srcBase[i] == 0x09 { i += 1 }
                } else if b == 0x0A /* \n */ {
                    dstBase[w] = 0x0A; w += 1
                    pendingSpace = false
                    atLineStart = true
                    i += 1
                } else if b == 0x0D /* \r */ {
                    dstBase[w] = 0x0A; w += 1
                    pendingSpace = false
                    atLineStart = true
                    i += (i + 1 < n && srcBase[i + 1] == 0x0A) ? 2 : 1
                } else {
                    if pendingSpace { dstBase[w] = 0x20; w += 1; pendingSpace = false }
                    let runStart = i
                    i += 1
                    while i < n {
                        let nb = srcBase[i]
                        if nb == 0x3C || nb == 0x26 || nb == 0x20 || nb == 0x09 || nb == 0x0A || nb == 0x0D {
                            break
                        }
                        i += 1
                    }
                    let count = i - runStart
                    (dstBase + w).initialize(from: srcBase + runStart, count: count)
                    w += count
                    atLineStart = false
                }
            }

            // Trim leading and trailing whitespace/newlines.
            var s = 0
            while s < w, Self.isHorizontalOrVerticalWS(dstBase[s]) { s += 1 }
            var e = w
            while e > s, Self.isHorizontalOrVerticalWS(dstBase[e - 1]) { e -= 1 }
            let outLen = e - s
            if s > 0, outLen > 0 {
                dstBase.update(from: dstBase + s, count: outLen)
            }
            return outLen
        }
    }

    // MARK: - Byte primitives

    @inline(__always)
    private static func nextLine(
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
                return (i, (i + 1 < n && buf[i + 1] == 0x0A) ? i + 2 : i + 1)
            }
            i += 1
        }
        return (n, n)
    }

    @inline(__always)
    private static func findArrow(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int
    ) -> Int {
        var i = start
        let limit = end - 3
        while i <= limit {
            if buf[i] == 0x2D, buf[i + 1] == 0x2D, buf[i + 2] == 0x3E {
                return i
            }
            i += 1
        }
        return -1
    }

    @inline(__always)
    private static func firstToken(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int
    ) -> (Int, Int) {
        var s = start
        while s < end, buf[s] == 0x20 || buf[s] == 0x09 { s += 1 }
        var e = s
        while e < end, buf[e] != 0x20 && buf[e] != 0x09 { e += 1 }
        return (s, e)
    }

    @inline(__always)
    private static func isHorizontalOrVerticalWS(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x0B || b == 0x0C
    }

    @inline(__always)
    private static func trimWhitespace(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int
    ) -> (Int, Int) {
        var s = start
        var e = end
        while s < e, Self.isHorizontalOrVerticalWS(buf[s]) { s += 1 }
        while e > s, Self.isHorizontalOrVerticalWS(buf[e - 1]) { e -= 1 }
        return (s, e)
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

    @inline(__always)
    private static func hasPrefix(
        _ buf: UnsafeBufferPointer<UInt8>,
        at pos: Int,
        literal: StaticString
    ) -> Bool {
        let len = literal.utf8CodeUnitCount
        guard pos + len <= buf.count else { return false }
        return literal.withUTF8Buffer { lit in
            for i in 0 ..< len where buf[pos + i] != lit[i] {
                return false
            }
            return true
        }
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

    private static func stripBOM(_ content: String) -> String {
        content.hasPrefix("\u{FEFF}") ? String(content.dropFirst()) : content
    }
}

// MARK: - JSON shapes (Podcasting 2.0 transcript)

private struct JSONTranscriptDocument: Decodable {
    let segments: [JSONTranscriptSegment]?
}

private struct JSONTranscriptSegment: Decodable {
    let startTime: Double?
    let endTime: Double?
    let speaker: String?
    let body: String?
}
