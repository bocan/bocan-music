import SwiftUI

// MARK: - SafeHTMLBuilder (single plain buffer + span records -> one NSMutableAttributedString conversion)

private struct StyleSpan {
    let start: Int // UTF-16 offset
    let length: Int // UTF-16 length
    let intentRaw: UInt // InlinePresentationIntent raw bits
}

private struct LinkSpan {
    let start: Int
    let length: Int
    let url: URL
}

private struct HeadingSpan {
    let start: Int
    let length: Int
    let level: UInt8
}

struct SafeHTMLBuilder {
    private var docBytes: [UInt8] = []
    private var docUTF16Len = 0
    private var styleSpans: [StyleSpan] = []
    private var linkSpans: [LinkSpan] = []
    private var headingSpans: [HeadingSpan] = []

    private var bold = 0
    private var italic = 0
    private var linkStack: [URL] = []
    private var headingStack: [Int] = []
    private var listStack: [(ordered: Bool, counter: Int)] = []
    private var pendingNewlines = 0

    private static let intentValues: [NSNumber] = [
        NSNumber(value: 0),
        NSNumber(value: InlinePresentationIntent.emphasized.rawValue),
        NSNumber(value: InlinePresentationIntent.stronglyEmphasized.rawValue),
        NSNumber(value: InlinePresentationIntent.stronglyEmphasized.rawValue | InlinePresentationIntent.emphasized.rawValue),
    ]
    private static let h1Font: Font = .system(size: 17, weight: .bold)
    private static let h2Font: Font = .system(size: 15, weight: .bold)
    private static let h3Font: Font = .system(size: 14, weight: .bold)

    init(capacityHint: Int) {
        let estText = max(64, capacityHint * 3 / 4)
        self.docBytes.reserveCapacity(estText)
        let estSpans = max(16, capacityHint / 128)
        self.styleSpans.reserveCapacity(estSpans)
        self.linkSpans.reserveCapacity(max(4, estSpans / 4))
        self.headingSpans.reserveCapacity(max(4, estSpans / 8))
    }

    mutating func finish() -> AttributedString {
        // Trim trailing newlines directly from the byte buffer.
        while let last = self.docBytes.last, last == 0x0A {
            self.docBytes.removeLast()
            self.docUTF16Len -= 1
        }
        guard !self.docBytes.isEmpty else { return AttributedString() }

        let fullString = String(bytes: self.docBytes, encoding: .utf8) ?? ""
        let totalUTF16 = self.docUTF16Len

        if self.styleSpans.isEmpty, self.linkSpans.isEmpty, self.headingSpans.isEmpty {
            return AttributedString(fullString)
        }

        // Building via NSMutableAttributedString and converting once to AttributedString
        // avoids O(runs) copy-on-write merges (~5.6x faster than repeated append).
        let ns = NSMutableAttributedString(string: fullString)
        ns.beginEditing()
        for span in self.styleSpans where span.start < totalUTF16 {
            let len = min(span.length, totalUTF16 - span.start)
            guard len > 0 else { continue }
            let val = Self.intentValues[Int(span.intentRaw & 3)]
            ns.addAttribute(.inlinePresentationIntent, value: val, range: NSRange(location: span.start, length: len))
        }
        for span in self.linkSpans where span.start < totalUTF16 {
            let len = min(span.length, totalUTF16 - span.start)
            guard len > 0 else { continue }
            ns.addAttribute(.link, value: span.url, range: NSRange(location: span.start, length: len))
        }
        ns.endEditing()

        var out = AttributedString(ns)
        if !self.headingSpans.isEmpty {
            self.applyHeadingSpans(to: &out, fullString: fullString, totalUTF16: totalUTF16)
        }
        return out
    }

    private func applyHeadingSpans(
        to out: inout AttributedString,
        fullString: String,
        totalUTF16: Int
    ) {
        // Apply SwiftUI heading fonts using a forward UTF-16 cursor on fullString
        // (macOS 15 compatible; AttributedString.utf16 requires macOS 26+).
        let sUTF16 = fullString.utf16
        var sCursor = sUTF16.startIndex
        var cursorPos = 0
        for span in self.headingSpans where span.start < totalUTF16 {
            let len = min(span.length, totalUTF16 - span.start)
            guard len > 0 else { continue }
            let delta = span.start - cursorPos
            let sStart = (delta >= 0)
                ? sUTF16.index(sCursor, offsetBy: delta)
                : sUTF16.index(sUTF16.startIndex, offsetBy: span.start)
            let sEnd = sUTF16.index(sStart, offsetBy: len)
            sCursor = sEnd
            cursorPos = span.start + len
            if let aRange = Range(sStart ..< sEnd, in: out) {
                let font = span.level <= 1 ? Self.h1Font : (span.level == 2 ? Self.h2Font : Self.h3Font)
                out[aRange].font = font
            }
        }
    }

    mutating func apply(_ event: TagEvent) {
        switch event {
        case let .open(tag, href):
            self.openTag(tag, href: href)

        case let .close(tag):
            self.closeTag(tag)
        }
    }

    private mutating func openTag(_ tag: HTMLTag, href: URL?) {
        switch tag {
        case .b, .strong:
            self.bold += 1

        case .i, .em:
            self.italic += 1

        case .underline:
            break

        case .anchor:
            if let href {
                self.linkStack.append(href)
            }

        case .br:
            self.pendingNewlines = max(self.pendingNewlines, 1)

        case .ul:
            self.listStack.append((ordered: false, counter: 0))

        case .ol:
            self.listStack.append((ordered: true, counter: 0))

        case .h1, .h2, .h3, .h4, .h5, .h6:
            self.requestParagraphBreak()
            self.headingStack.append(Int(tag.rawValue - HTMLTag.h1.rawValue) + 1)

        case .li:
            self.requestParagraphBreak()
            self.flushPendingNewlines()
            self.appendMarker()

        case .paragraph, .div, .blockquote:
            self.requestParagraphBreak()
        }
    }

    private mutating func closeTag(_ tag: HTMLTag) {
        switch tag {
        case .b, .strong:
            self.bold = max(0, self.bold - 1)

        case .i, .em:
            self.italic = max(0, self.italic - 1)

        case .anchor:
            if !self.linkStack.isEmpty {
                self.linkStack.removeLast()
            }

        case .ul, .ol:
            if !self.listStack.isEmpty {
                self.listStack.removeLast()
            }

        case .h1, .h2, .h3, .h4, .h5, .h6:
            if !self.headingStack.isEmpty {
                self.headingStack.removeLast()
            }
            self.requestParagraphBreak()

        case .paragraph, .div, .blockquote, .li:
            self.requestParagraphBreak()

        default:
            break
        }
    }

    mutating func appendRawText(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int
    ) {
        // Reserve rollback position in case this token is whitespace-only.
        let saveBytes = self.docBytes.count
        let saveUTF16 = self.docUTF16Len
        var state = RawTextState()

        var i = start
        while i < end {
            i = self.consumeRawByte(buf, at: i, end: end, state: &state)
        }

        if !state.hasNonWS {
            self.docBytes.removeSubrange(saveBytes ..< self.docBytes.count)
            self.docUTF16Len = saveUTF16
            return
        }

        let writtenUTF16 = self.docUTF16Len - saveUTF16
        let spanStart = self.prependPendingNewlines(before: saveBytes, saveUTF16: saveUTF16)
        self.recordCurrentSpans(start: spanStart, length: writtenUTF16)
    }

    private struct RawTextState {
        var hasNonWS = false
        var lastSpace = false
    }

    private mutating func emitSpace(state: inout RawTextState) {
        if !state.lastSpace {
            self.docBytes.append(0x20)
            self.docUTF16Len += 1
            state.lastSpace = true
        }
    }

    private mutating func consumeRawByte(
        _ buf: UnsafeBufferPointer<UInt8>,
        at i: Int,
        end: Int,
        state: inout RawTextState
    ) -> Int {
        let b = buf[i]
        if b == 0x26 /* & */ {
            return self.consumeAmpersand(buf, at: i, end: end, state: &state)
        }
        if Self.isASCIIWhitespace(b) {
            self.emitSpace(state: &state)
            return i + 1
        }
        if b < 0x80 {
            return self.consumeASCIIRun(buf, at: i, end: end, state: &state)
        }
        if b >= 0xC2, let (wsLen, isWS) = Self.checkUTF8Whitespace(buf, at: i, end: end), isWS {
            self.emitSpace(state: &state)
            return i + wsLen
        }
        // Non-ASCII UTF-8 sequence.
        let seqLen = (b & 0xE0) == 0xC0 ? 2 : ((b & 0xF0) == 0xE0 ? 3 : ((b & 0xF8) == 0xF0 ? 4 : 1))
        let actualEnd = min(end, i + seqLen)
        if let base = buf.baseAddress {
            self.docBytes.append(contentsOf: UnsafeBufferPointer(start: base + i, count: actualEnd - i))
        }
        self.docUTF16Len += (seqLen == 4) ? 2 : 1
        state.hasNonWS = true
        state.lastSpace = false
        return actualEnd
    }

    @inline(__always)
    private mutating func consumeAmpersand(
        _ buf: UnsafeBufferPointer<UInt8>,
        at i: Int,
        end: Int,
        state: inout RawTextState
    ) -> Int {
        if let (decoded, next) = HTMLEntities.decodeEntityBytes(buf, at: i, end: end) {
            if Self.isWhitespaceScalar(decoded) {
                self.emitSpace(state: &state)
            } else {
                self.docUTF16Len += (decoded >= 0x10000) ? 2 : 1
                HTMLEntities.appendUTF8(decoded, to: &self.docBytes)
                state.hasNonWS = true
                state.lastSpace = false
            }
            return next
        }
        self.docBytes.append(0x26)
        self.docUTF16Len += 1
        state.hasNonWS = true
        state.lastSpace = false
        return i + 1
    }

    private mutating func consumeASCIIRun(
        _ buf: UnsafeBufferPointer<UInt8>,
        at start: Int,
        end: Int,
        state: inout RawTextState
    ) -> Int {
        var i = start + 1
        while i < end {
            let nb = buf[i]
            if nb < 0x80, nb != 0x26, !Self.isASCIIWhitespace(nb) {
                i += 1
            } else {
                break
            }
        }
        let count = i - start
        if let base = buf.baseAddress {
            self.docBytes.append(contentsOf: UnsafeBufferPointer(start: base + start, count: count))
        }
        self.docUTF16Len += count
        state.hasNonWS = true
        state.lastSpace = false
        return i
    }

    private mutating func prependPendingNewlines(before saveBytes: Int, saveUTF16: Int) -> Int {
        var spanStart = saveUTF16
        if self.pendingNewlines > 0, saveBytes > 0 {
            let nlCount = self.pendingNewlines
            let writtenBytes = self.docBytes.count - saveBytes
            self.docBytes.reserveCapacity(self.docBytes.count + nlCount)
            self.docBytes.append(contentsOf: repeatElement(UInt8(0x0A), count: nlCount))
            self.docBytes.withUnsafeMutableBufferPointer { dst in
                guard let base = dst.baseAddress else { return }
                (base + saveBytes + nlCount).update(from: base + saveBytes, count: writtenBytes)
                for k in 0 ..< nlCount {
                    base[saveBytes + k] = 0x0A
                }
            }
            self.docUTF16Len += nlCount
            spanStart += nlCount
        }
        self.pendingNewlines = 0
        return spanStart
    }

    private mutating func appendMarker() {
        guard !self.listStack.isEmpty else { return }
        let topIdx = self.listStack.count - 1
        var top = self.listStack[topIdx]
        top.counter += 1
        self.listStack[topIdx] = top

        let spanStart = self.docUTF16Len
        let indentCount = max(0, self.listStack.count - 1)
        if indentCount > 0 {
            let spaces = indentCount * 4
            self.docBytes.append(contentsOf: repeatElement(UInt8(0x20), count: spaces))
            self.docUTF16Len += spaces
        }
        if top.ordered {
            let digits = String(top.counter)
            self.docBytes.append(contentsOf: digits.utf8)
            self.docBytes.append(0x2E) // .
            self.docBytes.append(0x20) // ' '
            self.docUTF16Len += digits.utf8.count + 2
        } else {
            // "•  " = E2 80 A2 20 20 (3 UTF-16 code units)
            self.docBytes.append(0xE2)
            self.docBytes.append(0x80)
            self.docBytes.append(0xA2)
            self.docBytes.append(0x20)
            self.docBytes.append(0x20)
            self.docUTF16Len += 3
        }
        self.recordCurrentSpans(start: spanStart, length: self.docUTF16Len - spanStart)
    }

    @inline(__always)
    private mutating func recordCurrentSpans(start: Int, length: Int) {
        guard length > 0 else { return }
        var intentRaw: UInt = 0
        if self.bold > 0 || !self.headingStack.isEmpty {
            intentRaw |= InlinePresentationIntent.stronglyEmphasized.rawValue
        }
        if self.italic > 0 {
            intentRaw |= InlinePresentationIntent.emphasized.rawValue
        }
        if intentRaw != 0 {
            if let last = self.styleSpans.last, last.intentRaw == intentRaw, last.start + last.length == start {
                self.styleSpans[self.styleSpans.count - 1] = StyleSpan(
                    start: last.start,
                    length: last.length + length,
                    intentRaw: intentRaw
                )
            } else {
                self.styleSpans.append(StyleSpan(start: start, length: length, intentRaw: intentRaw))
            }
        }
        if let url = self.linkStack.last {
            if let last = self.linkSpans.last, last.url == url, last.start + last.length == start {
                self.linkSpans[self.linkSpans.count - 1] = LinkSpan(start: last.start, length: last.length + length, url: url)
            } else {
                self.linkSpans.append(LinkSpan(start: start, length: length, url: url))
            }
        }
        if let level = self.headingStack.last {
            let lv = UInt8(clamping: level)
            if let last = self.headingSpans.last, last.level == lv, last.start + last.length == start {
                self.headingSpans[self.headingSpans.count - 1] = HeadingSpan(start: last.start, length: last.length + length, level: lv)
            } else {
                self.headingSpans.append(HeadingSpan(start: start, length: length, level: lv))
            }
        }
    }

    @inline(__always)
    private mutating func requestParagraphBreak() {
        guard !self.docBytes.isEmpty || self.pendingNewlines > 0 else { return }
        self.pendingNewlines = 2
    }

    @inline(__always)
    private mutating func flushPendingNewlines() {
        guard self.pendingNewlines > 0, !self.docBytes.isEmpty else {
            self.pendingNewlines = 0
            return
        }
        let nlCount = self.pendingNewlines
        self.docBytes.append(contentsOf: repeatElement(UInt8(0x0A), count: nlCount))
        self.docUTF16Len += nlCount
        self.pendingNewlines = 0
    }
}

private extension SafeHTMLBuilder {
    @inline(__always)
    static func isASCIIWhitespace(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x0B || b == 0x0C
    }

    @inline(__always)
    static func isWhitespaceScalar(_ scalar: UInt32) -> Bool {
        switch scalar {
        case 0x20, 0x09, 0x0A, 0x0D, 0x0B, 0x0C, 0x0085, 0x00A0, 0x1680, 0x2000 ... 0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
            true

        default:
            false
        }
    }

    @inline(__always)
    static func checkUTF8Whitespace(
        _ buf: UnsafeBufferPointer<UInt8>,
        at i: Int,
        end: Int
    ) -> (Int, Bool)? {
        let b0 = buf[i]
        if b0 == 0xC2, i + 1 < end {
            let b1 = buf[i + 1]
            if b1 == 0xA0 || b1 == 0x85 {
                return (2, true)
            }
            return (2, false)
        }
        if b0 == 0xE1, i + 2 < end, buf[i + 1] == 0x9A, buf[i + 2] == 0x80 {
            return (3, true)
        }
        if b0 == 0xE2, i + 2 < end {
            let b1 = buf[i + 1]
            let b2 = buf[i + 2]
            if b1 == 0x80, (b2 >= 0x80 && b2 <= 0x8A) || b2 == 0xA8 || b2 == 0xA9 || b2 == 0xAF {
                return (3, true)
            }
            if b1 == 0x81, b2 == 0x9F {
                return (3, true)
            }
            return (3, false)
        }
        if b0 == 0xE3, i + 2 < end, buf[i + 1] == 0x80, buf[i + 2] == 0x80 {
            return (3, true)
        }
        return nil
    }
}
