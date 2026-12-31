import Foundation

// MARK: - TranscriptParser HTML stripping & byte primitives

extension TranscriptParser {
    // MARK: - HTML stripper (single-pass zero-regex UTF-8)

    static func stripHTML(_ content: String) -> String {
        content.utf8.withContiguousStorageIfAvailable { buf in
            Self.stripHTMLUTF8(buf)
        } ?? {
            let bytes = Array(content.utf8)
            return bytes.withUnsafeBufferPointer { buf in
                Self.stripHTMLUTF8(buf)
            }
        }()
    }

    private struct HTMLStripState {
        var i: Int
        var writeIdx = 0
        var pendingSpace = false
        var atLineStart = true

        mutating func emit(_ byte: UInt8, into dstBase: UnsafeMutablePointer<UInt8>) {
            if self.pendingSpace {
                dstBase[self.writeIdx] = 0x20
                self.writeIdx += 1
                self.pendingSpace = false
            }
            dstBase[self.writeIdx] = byte
            self.writeIdx += 1
            self.atLineStart = false
        }
    }

    private static func stripHTMLUTF8(_ buf: UnsafeBufferPointer<UInt8>) -> String {
        let n = buf.count
        let start = (n >= 3 && buf[0] == 0xEF && buf[1] == 0xBB && buf[2] == 0xBF) ? 3 : 0
        guard start < n, let srcBase = buf.baseAddress else { return "" }

        return String(unsafeUninitializedCapacity: n - start) { dst in
            guard let dstBase = dst.baseAddress else { return 0 }
            var state = HTMLStripState(i: start)
            while state.i < n {
                Self.stepHTMLStrip(srcBase: srcBase, count: n, dstBase: dstBase, state: &state)
            }
            var startIdx = 0
            while startIdx < state.writeIdx, Self.isHorizontalOrVerticalWS(dstBase[startIdx]) {
                startIdx += 1
            }
            var endIdx = state.writeIdx
            while endIdx > startIdx, Self.isHorizontalOrVerticalWS(dstBase[endIdx - 1]) {
                endIdx -= 1
            }
            let outLen = endIdx - startIdx
            if startIdx > 0, outLen > 0 {
                dstBase.update(from: dstBase + startIdx, count: outLen)
            }
            return outLen
        }
    }

    private static func stepHTMLStrip(
        srcBase: UnsafePointer<UInt8>,
        count n: Int,
        dstBase: UnsafeMutablePointer<UInt8>,
        state: inout HTMLStripState
    ) {
        let byte = srcBase[state.i]
        if byte == 0x3C {
            Self.handleAngleBracket(srcBase: srcBase, count: n, dstBase: dstBase, state: &state)
        } else if byte == 0x26 {
            Self.handleEntity(srcBase: srcBase, count: n, dstBase: dstBase, state: &state)
        } else if byte == 0x20 || byte == 0x09 {
            if !state.atLineStart {
                state.pendingSpace = true
            }
            state.i += 1
            while state.i < n, srcBase[state.i] == 0x20 || srcBase[state.i] == 0x09 {
                state.i += 1
            }
        } else if byte == 0x0A || byte == 0x0D {
            dstBase[state.writeIdx] = 0x0A
            state.writeIdx += 1
            state.pendingSpace = false
            state.atLineStart = true
            let isCRLF = byte == 0x0D && state.i + 1 < n && srcBase[state.i + 1] == 0x0A
            state.i += isCRLF ? 2 : 1
        } else {
            if state.pendingSpace {
                dstBase[state.writeIdx] = 0x20
                state.writeIdx += 1
                state.pendingSpace = false
            }
            let runStart = state.i
            state.i += 1
            while state.i < n {
                let nb = srcBase[state.i]
                if nb == 0x3C || nb == 0x26 || nb == 0x20 || nb == 0x09 || nb == 0x0A || nb == 0x0D {
                    break
                }
                state.i += 1
            }
            let runLen = state.i - runStart
            (dstBase + state.writeIdx).initialize(from: srcBase + runStart, count: runLen)
            state.writeIdx += runLen
            state.atLineStart = false
        }
    }

    private static func handleAngleBracket(
        srcBase: UnsafePointer<UInt8>,
        count n: Int,
        dstBase: UnsafeMutablePointer<UInt8>,
        state: inout HTMLStripState
    ) {
        if let afterScript = skipScriptTag(srcBase: srcBase, from: state.i, count: n) {
            state.i = afterScript
            return
        }
        var j = state.i + 1
        while j < n, srcBase[j] != 0x3E {
            j += 1
        }
        if j < n, j > state.i + 1 {
            if !state.atLineStart {
                state.pendingSpace = true
            }
            state.i = j + 1
            return
        }
        state.emit(0x3C, into: dstBase)
        state.i += 1
    }

    private static func skipScriptTag(srcBase: UnsafePointer<UInt8>, from start: Int, count n: Int) -> Int? {
        guard start + 7 <= n,
              self.matchesBytes(srcBase, at: start, "<script") else { return nil }
        var closeIdx = start + 7
        while closeIdx + 9 <= n {
            if Self.matchesBytes(srcBase, at: closeIdx, "</script>") {
                return closeIdx + 9
            }
            closeIdx += 1
        }
        return nil
    }

    private static func handleEntity(
        srcBase: UnsafePointer<UInt8>,
        count n: Int,
        dstBase: UnsafeMutablePointer<UInt8>,
        state: inout HTMLStripState
    ) {
        let pos = state.i
        let entities: [(StaticString, UInt8?)] = [
            ("&amp;", 0x26),
            ("&lt;", 0x3C),
            ("&gt;", 0x3E),
            ("&quot;", 0x22),
            ("&#39;", 0x27),
            ("&nbsp;", nil),
        ]
        for (literal, replacement) in entities {
            let len = literal.utf8CodeUnitCount
            if pos + len <= n, Self.matchesBytes(srcBase, at: pos, literal) {
                if let ch = replacement {
                    state.emit(ch, into: dstBase)
                } else if !state.atLineStart {
                    state.pendingSpace = true
                }
                state.i += len
                return
            }
        }
        state.emit(0x26, into: dstBase)
        state.i += 1
    }

    @inline(__always)
    private static func matchesBytes(_ base: UnsafePointer<UInt8>, at pos: Int, _ literal: StaticString) -> Bool {
        literal.withUTF8Buffer { lit in
            for idx in 0 ..< lit.count where base[pos + idx] != lit[idx] {
                return false
            }
            return true
        }
    }

    // MARK: - Byte primitives

    @inline(__always)
    static func nextLine(_ buf: UnsafeBufferPointer<UInt8>, from start: Int) -> (lineEnd: Int, nextPos: Int) {
        let n = buf.count
        var i = start
        while i < n {
            let b = buf[i]
            if b == 0x0A {
                return (i, i + 1)
            }
            if b == 0x0D {
                return (i, (i + 1 < n && buf[i + 1] == 0x0A) ? i + 2 : i + 1)
            }
            i += 1
        }
        return (n, n)
    }

    @inline(__always)
    static func findArrow(_ buf: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> Int {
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
    static func firstToken(_ buf: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> (Int, Int) {
        var startIdx = start
        while startIdx < end, buf[startIdx] == 0x20 || buf[startIdx] == 0x09 {
            startIdx += 1
        }
        var endIdx = startIdx
        while endIdx < end, buf[endIdx] != 0x20, buf[endIdx] != 0x09 {
            endIdx += 1
        }
        return (startIdx, endIdx)
    }

    @inline(__always)
    static func isHorizontalOrVerticalWS(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x0B || b == 0x0C
    }

    @inline(__always)
    static func trimWhitespace(_ buf: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> (Int, Int) {
        var startIdx = start
        var endIdx = end
        while startIdx < endIdx, Self.isHorizontalOrVerticalWS(buf[startIdx]) {
            startIdx += 1
        }
        while endIdx > startIdx, Self.isHorizontalOrVerticalWS(buf[endIdx - 1]) {
            endIdx -= 1
        }
        return (startIdx, endIdx)
    }

    @inline(__always)
    static func containsByte(_ buf: UnsafeBufferPointer<UInt8>, byte: UInt8, start: Int, end: Int) -> Bool {
        var i = start
        while i < end {
            if buf[i] == byte {
                return true
            }
            i += 1
        }
        return false
    }

    @inline(__always)
    static func makeString(_ buf: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> String {
        guard start < end, let base = buf.baseAddress else { return "" }
        return String(bytes: UnsafeBufferPointer(start: base + start, count: end - start), encoding: .utf8) ?? ""
    }

    static func stripBOM(_ content: String) -> String {
        content.hasPrefix("\u{FEFF}") ? String(content.dropFirst()) : content
    }
}

// MARK: - JSON shapes (Podcasting 2.0 transcript)

struct JSONTranscriptDocument: Decodable {
    let segments: [JSONTranscriptSegment]?
}

struct JSONTranscriptSegment: Decodable {
    let startTime: Double?
    let endTime: Double?
    let speaker: String?
    let body: String?
}
