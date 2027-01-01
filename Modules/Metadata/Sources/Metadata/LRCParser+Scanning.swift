import Foundation

// MARK: - LRCParser scanning helpers

extension LRCParser {
    // MARK: - Word timing extraction

    struct WordExtractionState {
        var words: [LyricsDocument.WordTime] = []
        var cleanBytes: [UInt8] = []
        var pendingTS: Double?
        var prefixStart = -1
        var prefixEnd = -1
        var segStart: Int

        init(start: Int, cleanBytes: [UInt8]) {
            self.segStart = start
            self.cleanBytes = cleanBytes
            self.cleanBytes.removeAll(keepingCapacity: true)
        }
    }

    /// Strips enhanced `<mm:ss.xx>` markers from `buf[start..<end]`, returning
    /// clean display text and an array of ``LyricsDocument/WordTime`` values.
    static func extractWordTimings(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int,
        cleanBytes: inout [UInt8]
    ) -> (cleanText: String, words: [LyricsDocument.WordTime]) {
        var state = WordExtractionState(start: start, cleanBytes: cleanBytes)
        var i = start
        var sawMarker = false

        while i < end {
            if buf[i] == 0x3C,
               let (ts, next) = Self.parseTimestamp(buf, at: i, end: end, open: 0x3C, close: 0x3E) {
                if !sawMarker {
                    sawMarker = true
                    state.words.reserveCapacity(8)
                }
                Self.flushWordSegment(buf, upTo: i, state: &state)
                state.pendingTS = ts
                i = next
                state.segStart = next
            } else {
                i += 1
            }
        }

        if !sawMarker {
            cleanBytes = state.cleanBytes
            return (Self.makeString(buf, start: start, end: end), [])
        }
        Self.flushWordTail(buf, end: end, state: &state)
        cleanBytes = state.cleanBytes
        let trimmed = cleanBytes.withUnsafeBufferPointer { cbuf in
            let (ts, te) = Self.trimASCIIWhitespace(cbuf, start: 0, end: cbuf.count)
            return Self.makeString(cbuf, start: ts, end: te)
        }
        return (trimmed, state.words)
    }

    private static func flushWordSegment(
        _ buf: UnsafeBufferPointer<UInt8>,
        upTo limit: Int,
        state: inout WordExtractionState
    ) {
        guard limit > state.segStart || (state.pendingTS != nil && state.prefixStart >= 0) else { return }
        guard let prev = state.pendingTS else {
            state.prefixStart = state.segStart
            state.prefixEnd = limit
            return
        }
        let word = Self.appendWordBytes(buf, limit: limit, state: &state)
        state.words.append(LyricsDocument.WordTime(start: prev, word: word))
    }

    private static func flushWordTail(
        _ buf: UnsafeBufferPointer<UInt8>,
        end: Int,
        state: inout WordExtractionState
    ) {
        guard end > state.segStart || state.prefixStart >= 0 else { return }
        guard let prev = state.pendingTS else {
            if end > state.segStart, let base = buf.baseAddress {
                state.cleanBytes.append(contentsOf: UnsafeBufferPointer(start: base + state.segStart, count: end - state.segStart))
            }
            return
        }
        let word = Self.appendWordBytes(buf, limit: end, state: &state)
        state.words.append(LyricsDocument.WordTime(start: prev, word: word))
    }

    private static func appendWordBytes(
        _ buf: UnsafeBufferPointer<UInt8>,
        limit: Int,
        state: inout WordExtractionState
    ) -> String {
        if state.prefixStart >= 0, let base = buf.baseAddress {
            var tmp: [UInt8] = []
            tmp.reserveCapacity((state.prefixEnd - state.prefixStart) + (limit - state.segStart))
            tmp.append(contentsOf: UnsafeBufferPointer(start: base + state.prefixStart, count: state.prefixEnd - state.prefixStart))
            if limit > state.segStart {
                tmp.append(contentsOf: UnsafeBufferPointer(start: base + state.segStart, count: limit - state.segStart))
            }
            state.cleanBytes.append(contentsOf: tmp)
            state.prefixStart = -1
            return String(bytes: tmp, encoding: .utf8) ?? ""
        }
        if let base = buf.baseAddress {
            state.cleanBytes.append(contentsOf: UnsafeBufferPointer(start: base + state.segStart, count: limit - state.segStart))
        }
        return Self.makeString(buf, start: state.segStart, end: limit)
    }

    // MARK: - Derive end times

    /// Derives `end` times from the next line's `start` (minus a 50ms gap).
    /// The last line ends at `trackDuration` when one is given.
    static func deriveEndTimes(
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
    static func scanLine(
        _ buf: UnsafeBufferPointer<UInt8>,
        from start: Int
    ) -> (lineEnd: Int, nextPos: Int) {
        let n = buf.count
        var i = start
        while i < n {
            let b = buf[i]
            if b == 0x0A {
                return (i, i + 1)
            }
            if b == 0x0D {
                return (i + 1 < n && buf[i + 1] == 0x0A) ? (i, i + 2) : (i, i + 1)
            }
            if b == 0x0B || b == 0x0C {
                return (i, i + 1)
            }
            if b == 0xC2, i + 1 < n, buf[i + 1] == 0x85 {
                return (i, i + 2)
            }
            if b == 0xE2, i + 2 < n, buf[i + 1] == 0x80, buf[i + 2] == 0xA8 || buf[i + 2] == 0xA9 {
                return (i, i + 3)
            }
            i += 1
        }
        return (n, n)
    }

    @inline(__always)
    static func isASCIIWhitespace(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09
    }

    @inline(__always)
    static func trimASCIIWhitespace(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int
    ) -> (Int, Int) {
        var s = start
        var endIdx = end
        while s < endIdx, Self.isASCIIWhitespace(buf[s]) {
            s += 1
        }
        while endIdx > s, Self.isASCIIWhitespace(buf[endIdx - 1]) {
            endIdx -= 1
        }
        return (s, endIdx)
    }

    @inline(__always)
    static func isDigit(_ b: UInt8) -> Bool {
        b >= 0x30 && b <= 0x39
    }

    @inline(__always)
    static func containsByte(
        _ buf: UnsafeBufferPointer<UInt8>,
        byte: UInt8,
        start: Int,
        end: Int
    ) -> Bool {
        var i = start
        while i < end {
            if buf[i] == byte {
                return true
            }
            i += 1
        }
        return false
    }

    /// Parses `[(\d{1,3}):(\d{2})\.(\d{2,3})]` (or `<...>` with `open`/`close`)
    /// starting exactly at `at`.
    @inline(__always)
    static func parseTimestamp(
        _ buf: UnsafeBufferPointer<UInt8>,
        at start: Int,
        end: Int,
        open: UInt8,
        close: UInt8
    ) -> (Double, Int)? {
        guard start + 9 <= end, buf[start] == open else { return nil }
        var i = start + 1
        var minutes = 0
        var mmCount = 0
        while i < end, mmCount < 3, Self.isDigit(buf[i]) {
            minutes = minutes * 10 + Int(buf[i] - 0x30)
            mmCount += 1
            i += 1
        }
        guard mmCount >= 1, i + 6 <= end, buf[i] == 0x3A else { return nil }
        i += 1
        let s1 = buf[i]
        let s2 = buf[i + 1]
        guard Self.isDigit(s1), Self.isDigit(s2), buf[i + 2] == 0x2E else { return nil }
        let seconds = Int(s1 - 0x30) * 10 + Int(s2 - 0x30)
        i += 3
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
    static func containsTimestamp(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int
    ) -> Bool {
        var i = start
        while i + 9 <= end {
            if buf[i] == 0x5B, Self.parseTimestamp(buf, at: i, end: end, open: 0x5B, close: 0x5D) != nil {
                return true
            }
            i += 1
        }
        return false
    }

    /// Matches `#/^\[(?:ti|ar|al|by|length|re|ve):/#` at `start`.
    @inline(__always)
    static func isMetaTag(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int
    ) -> Bool {
        let len = end - start
        guard len >= 4, buf[start] == 0x5B else { return false }
        if buf[start + 3] == 0x3A {
            let b1 = buf[start + 1]
            let b2 = buf[start + 2]
            return (b1 == 0x74 && b2 == 0x69) ||
                (b1 == 0x61 && b2 == 0x72) ||
                (b1 == 0x61 && b2 == 0x6C) ||
                (b1 == 0x62 && b2 == 0x79) ||
                (b1 == 0x72 && b2 == 0x65) ||
                (b1 == 0x76 && b2 == 0x65)
        }
        if len >= 8, buf[start + 7] == 0x3A {
            return buf[start + 1] == 0x6C &&
                buf[start + 2] == 0x65 &&
                buf[start + 3] == 0x6E &&
                buf[start + 4] == 0x67 &&
                buf[start + 5] == 0x74 &&
                buf[start + 6] == 0x68
        }
        return false
    }

    /// Matches `#/\[offset:\s*([+-]?\d+)\s*\]/#` anywhere in `buf[start..<end]`.
    static func findOffset(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int
    ) -> Int? {
        guard end - start >= 10 else { return nil }
        var i = start
        let limit = end - 10
        while i <= limit {
            if Self.matchesOffsetPrefix(buf, at: i), let parsed = Self.parseOffsetBody(buf, at: i + 8, end: end) {
                return parsed
            }
            i += 1
        }
        return nil
    }

    private static func matchesOffsetPrefix(_ buf: UnsafeBufferPointer<UInt8>, at i: Int) -> Bool {
        buf[i] == 0x5B && buf[i + 1] == 0x6F && buf[i + 2] == 0x66 && buf[i + 3] == 0x66 &&
            buf[i + 4] == 0x73 && buf[i + 5] == 0x65 && buf[i + 6] == 0x74 && buf[i + 7] == 0x3A
    }

    private static func parseOffsetBody(_ buf: UnsafeBufferPointer<UInt8>, at start: Int, end: Int) -> Int? {
        var j = start
        while j < end, Self.isASCIIWhitespace(buf[j]) {
            j += 1
        }
        var negative = false
        if j < end {
            if buf[j] == 0x2D {
                negative = true
                j += 1
            } else if buf[j] == 0x2B {
                j += 1
            }
        }
        let digitsStart = j
        var val = 0
        while j < end, Self.isDigit(buf[j]) {
            let (mul, ov1) = val.multipliedReportingOverflow(by: 10)
            let (add, ov2) = mul.addingReportingOverflow(Int(buf[j] - 0x30))
            if ov1 || ov2 {
                while j < end, Self.isDigit(buf[j]) {
                    j += 1
                }
                while j < end, Self.isASCIIWhitespace(buf[j]) {
                    j += 1
                }
                return (j < end && buf[j] == 0x5D) ? 0 : nil
            }
            val = add
            j += 1
        }
        guard j > digitsStart else { return nil }
        while j < end, Self.isASCIIWhitespace(buf[j]) {
            j += 1
        }
        return (j < end && buf[j] == 0x5D) ? (negative ? -val : val) : nil
    }

    @inline(__always)
    static func makeString(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int
    ) -> String {
        guard start < end, let base = buf.baseAddress else { return "" }
        return String(bytes: UnsafeBufferPointer(start: base + start, count: end - start), encoding: .utf8) ?? ""
    }
}
