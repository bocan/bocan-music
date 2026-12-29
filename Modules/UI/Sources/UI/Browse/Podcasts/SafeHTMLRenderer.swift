import SwiftUI

// MARK: - SafeHTMLRenderer

/// Network-free, whitelist-based HTML to `AttributedString` renderer for podcast
/// show notes.
///
/// It replaces `NSAttributedString`'s HTML importer, which is unsuitable here for
/// two reasons: it can issue synchronous network requests for remote resources
/// (images, external CSS) while parsing, and it renders entity-escaped inline
/// tags (very common in real feeds, e.g. `&lt;b&gt;Note&lt;/b&gt;`) as literal
/// visible text rather than formatting.
///
/// Supported markup: paragraphs / line breaks, `<b>`/`<strong>`, `<i>`/`<em>`,
/// `<a href>` (http/https only), `<ul>`/`<ol>`/`<li>`, `<h1>`-`<h6>`,
/// `<blockquote>`, and HTML entity decoding. Everything else (colours, fonts,
/// inline styles, scripts, images) is dropped. Attribute-less inline tags that a
/// feed entity-escaped inside otherwise-real HTML are recognised and rendered as
/// formatting too.
enum SafeHTMLRenderer {
    /// Renders `html` to a styled `AttributedString`. Never throws; malformed
    /// input degrades to its readable text.
    static func render(_ html: String) -> AttributedString {
        guard !html.isEmpty else { return AttributedString() }
        return html.utf8.withContiguousStorageIfAvailable { buf in
            Self.renderUTF8(buf)
        } ?? {
            let bytes = Array(html.utf8)
            return bytes.withUnsafeBufferPointer { buf in
                Self.renderUTF8(buf)
            }
        }()
    }

    /// Single-pass fused UTF-8 scanner: unescapes attribute-less inline tags,
    /// tokenizes HTML, decodes entities, collapses whitespace, accumulates one
    /// flat plain-text buffer plus compact attribute spans, and converts once
    /// via `NSMutableAttributedString` -> `AttributedString`.
    private static func renderUTF8(_ buf: UnsafeBufferPointer<UInt8>) -> AttributedString {
        var builder = Builder(capacityHint: buf.count)
        let n = buf.count
        var i = 0
        var textStart = 0

        while i < n {
            let b = buf[i]
            if b == 0x3C /* < */ {
                if let (tagEvent, next) = HTMLScanner.parseTag(buf, from: i) {
                    if i > textStart {
                        builder.appendRawText(buf, start: textStart, end: i)
                    }
                    if let event = tagEvent {
                        builder.apply(event)
                    }
                    i = next
                    textStart = next
                    continue
                }
            } else if b == 0x26 /* & */ {
                if let (event, next) = HTMLScanner.matchEscapedInlineTag(buf, from: i) {
                    if i > textStart {
                        builder.appendRawText(buf, start: textStart, end: i)
                    }
                    builder.apply(event)
                    i = next
                    textStart = next
                    continue
                }
            }
            i += 1
        }

        if n > textStart {
            builder.appendRawText(buf, start: textStart, end: n)
        }
        return builder.finish()
    }
}

// MARK: - Tag representation

private enum HTMLTag: UInt8 {
    case b
    case strong
    case i
    case em
    case u
    case a
    case br
    case p
    case div
    case ul
    case ol
    case li
    case blockquote
    case h1
    case h2
    case h3
    case h4
    case h5
    case h6
}

private enum RawTextTag: UInt8 {
    case script
    case style
    case head
    case title
    case noscript
}

private enum TagEvent {
    case open(HTMLTag, href: URL?)
    case close(HTMLTag)
}

// MARK: - HTMLScanner

private enum HTMLScanner {
    /// Recognises attribute-less entity-escaped inline tags:
    /// `&lt;(b|strong|i|em|u|br)&gt;`, `&lt;tag/&gt;`, `&lt;/tag&gt;`
    /// (ASCII case-insensitive).
    @inline(__always)
    static func matchEscapedInlineTag(
        _ buf: UnsafeBufferPointer<UInt8>,
        from start: Int
    ) -> (TagEvent, Int)? {
        // Shortest: `&lt;b&gt;` = 9 bytes.
        let n = buf.count
        guard start + 9 <= n,
              buf[start] == 0x26, // &
              asciiLower(buf[start + 1]) == 0x6C, // l
              asciiLower(buf[start + 2]) == 0x74, // t
              buf[start + 3] == 0x3B // ;
        else { return nil }

        var i = start + 4
        var isClosing = false
        if i < n, buf[i] == 0x2F /* / */ {
            isClosing = true
            i += 1
        }

        let nameStart = i
        while i < n, isASCIILetter(buf[i]) { i += 1 }
        let nameLen = i - nameStart
        guard let tag = matchInlineTag(buf, start: nameStart, len: nameLen) else { return nil }

        if !isClosing, i < n, buf[i] == 0x2F /* / */ {
            i += 1
        }

        guard i + 4 <= n,
              buf[i] == 0x26, // &
              asciiLower(buf[i + 1]) == 0x67, // g
              asciiLower(buf[i + 2]) == 0x74, // t
              buf[i + 3] == 0x3B // ;
        else { return nil }

        let event: TagEvent = isClosing ? .close(tag) : .open(tag, href: nil)
        return (event, i + 4)
    }

    @inline(__always)
    private static func matchInlineTag(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        len: Int
    ) -> HTMLTag? {
        switch len {
        case 1:
            switch asciiLower(buf[start]) {
            case 0x62: return .b
            case 0x69: return .i
            case 0x75: return .u
            default: return nil
            }
        case 2:
            let b0 = asciiLower(buf[start])
            let b1 = asciiLower(buf[start + 1])
            if b0 == 0x65, b1 == 0x6D { return .em }
            if b0 == 0x62, b1 == 0x72 { return .br }
            return nil
        case 6:
            if matchCI(buf, start: start, literal: "strong") { return .strong }
            return nil
        default:
            return nil
        }
    }

    @inline(__always)
    static func parseTag(
        _ buf: UnsafeBufferPointer<UInt8>,
        from start: Int
    ) -> (TagEvent?, Int)? {
        let n = buf.count
        var i = start + 1
        guard i < n else { return nil }

        // Comments and declarations: skip to the next '>'.
        if buf[i] == 0x21 /* ! */ {
            while i < n, buf[i] != 0x3E /* > */ { i += 1 }
            return (nil, min(i + 1, n))
        }

        let isClosing = buf[i] == 0x2F /* / */
        if isClosing { i += 1 }

        let nameStart = i
        while i < n, isASCIILetterOrDigit(buf[i]) { i += 1 }
        let nameLen = i - nameStart
        guard nameLen > 0 else { return nil }

        let attrStart = i
        while i < n, buf[i] != 0x3E /* > */ { i += 1 }
        guard i < n else { return nil }
        let attrEnd = i
        let end = i + 1

        if !isClosing, let rawTag = matchRawTextTag(buf, start: nameStart, len: nameLen) {
            return (nil, skipRawText(buf, tag: rawTag, from: end))
        }

        guard let tag = matchKnownTag(buf, start: nameStart, len: nameLen) else {
            return (nil, end)
        }
        if isClosing {
            return (.close(tag), end)
        }
        let href: URL? = (tag == .a) ? extractHref(buf, start: attrStart, end: attrEnd) : nil
        return (.open(tag, href: href), end)
    }

    private static func matchRawTextTag(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        len: Int
    ) -> RawTextTag? {
        switch len {
        case 4:
            if matchCI(buf, start: start, literal: "head") { return .head }
        case 5:
            let b0 = asciiLower(buf[start])
            if b0 == 0x73, matchCI(buf, start: start, literal: "style") { return .style }
            if b0 == 0x74, matchCI(buf, start: start, literal: "title") { return .title }
        case 6:
            if matchCI(buf, start: start, literal: "script") { return .script }
        case 8:
            if matchCI(buf, start: start, literal: "noscript") { return .noscript }
        default:
            break
        }
        return nil
    }

    private static func skipRawText(
        _ buf: UnsafeBufferPointer<UInt8>,
        tag: RawTextTag,
        from start: Int
    ) -> Int {
        let lit: StaticString = switch tag {
        case .script: "</script"
        case .style: "</style"
        case .head: "</head"
        case .title: "</title"
        case .noscript: "</noscript"
        }
        let litLen = lit.utf8CodeUnitCount
        let n = buf.count
        var i = start
        while i + litLen <= n {
            if buf[i] == 0x3C, buf[i + 1] == 0x2F,
               matchCI(buf, start: i, literal: lit) {
                var j = i + litLen
                while j < n, buf[j] != 0x3E { j += 1 }
                return min(j + 1, n)
            }
            i += 1
        }
        return n
    }

    private static func matchKnownTag(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        len: Int
    ) -> HTMLTag? {
        switch len {
        case 1:
            switch asciiLower(buf[start]) {
            case 0x61: return .a
            case 0x62: return .b
            case 0x69: return .i
            case 0x70: return .p
            case 0x75: return .u
            default: return nil
            }
        case 2:
            let b0 = asciiLower(buf[start])
            let b1 = asciiLower(buf[start + 1])
            if b0 == 0x68 {
                switch b1 {
                case 0x31: return .h1
                case 0x32: return .h2
                case 0x33: return .h3
                case 0x34: return .h4
                case 0x35: return .h5
                case 0x36: return .h6
                default: return nil
                }
            }
            if b0 == 0x62, b1 == 0x72 { return .br }
            if b0 == 0x65, b1 == 0x6D { return .em }
            if b0 == 0x6C, b1 == 0x69 { return .li }
            if b0 == 0x6F, b1 == 0x6C { return .ol }
            if b0 == 0x75, b1 == 0x6C { return .ul }
            return nil
        case 3:
            if matchCI(buf, start: start, literal: "div") { return .div }
            return nil
        case 6:
            if matchCI(buf, start: start, literal: "strong") { return .strong }
            return nil
        case 10:
            if matchCI(buf, start: start, literal: "blockquote") { return .blockquote }
            return nil
        default:
            return nil
        }
    }

    private static func extractHref(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int
    ) -> URL? {
        guard end - start >= 6 else { return nil }
        var i = start
        let limit = end - 4
        while i <= limit {
            if asciiLower(buf[i]) == 0x68,
               asciiLower(buf[i + 1]) == 0x72,
               asciiLower(buf[i + 2]) == 0x65,
               asciiLower(buf[i + 3]) == 0x66
            {
                var j = i + 4
                while j < end, buf[j] == 0x20 || buf[j] == 0x3D { j += 1 }
                guard j < end else { return nil }
                let quote = buf[j]
                guard quote == 0x22 || quote == 0x27 else { return nil }
                j += 1
                let valStart = j
                while j < end, buf[j] != quote { j += 1 }
                let raw = HTMLEntities.decodeUTF8(buf, start: valStart, end: j)
                return HTMLEntities.webURL(raw)
            }
            i += 1
        }
        return nil
    }

    @inline(__always)
    static func asciiLower(_ b: UInt8) -> UInt8 {
        (b >= 0x41 && b <= 0x5A) ? (b | 0x20) : b
    }

    @inline(__always)
    private static func isASCIILetter(_ b: UInt8) -> Bool {
        (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
    }

    @inline(__always)
    private static func isASCIILetterOrDigit(_ b: UInt8) -> Bool {
        isASCIILetter(b) || (b >= 0x30 && b <= 0x39)
    }

    @inline(__always)
    private static func matchCI(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        literal: StaticString
    ) -> Bool {
        literal.withUTF8Buffer { lit in
            for k in 0 ..< lit.count where asciiLower(buf[start + k]) != lit[k] {
                return false
            }
            return true
        }
    }
}

// MARK: - Builder (single plain buffer + span records -> one NSMutableAttributedString conversion)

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

private struct Builder {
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

        let fullString = String(decoding: self.docBytes, as: UTF8.self)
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
        return out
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
        case .u:
            break
        case .a:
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
        case .p, .div, .blockquote:
            self.requestParagraphBreak()
        }
    }

    private mutating func closeTag(_ tag: HTMLTag) {
        switch tag {
        case .b, .strong:
            self.bold = max(0, self.bold - 1)
        case .i, .em:
            self.italic = max(0, self.italic - 1)
        case .a:
            if !self.linkStack.isEmpty { self.linkStack.removeLast() }
        case .ul, .ol:
            if !self.listStack.isEmpty { self.listStack.removeLast() }
        case .h1, .h2, .h3, .h4, .h5, .h6:
            if !self.headingStack.isEmpty { self.headingStack.removeLast() }
            self.requestParagraphBreak()
        case .p, .div, .blockquote, .li:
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
        var tokenHasNonWS = false
        var localLastSpace = false

        var i = start
        while i < end {
            let b = buf[i]
            if b == 0x26 /* & */ {
                if let (decoded, next) = HTMLEntities.decodeEntityBytes(buf, at: i, end: end) {
                    if Self.isWhitespaceScalar(decoded) {
                        if !localLastSpace {
                            self.docBytes.append(0x20)
                            self.docUTF16Len += 1
                            localLastSpace = true
                        }
                    } else {
                        self.docUTF16Len += (decoded >= 0x10000) ? 2 : 1
                        Self.appendScalarUTF8(decoded, to: &self.docBytes)
                        tokenHasNonWS = true
                        localLastSpace = false
                    }
                    i = next
                    continue
                }
                self.docBytes.append(0x26)
                self.docUTF16Len += 1
                tokenHasNonWS = true
                localLastSpace = false
                i += 1
            } else if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x0B || b == 0x0C {
                if !localLastSpace {
                    self.docBytes.append(0x20)
                    self.docUTF16Len += 1
                    localLastSpace = true
                }
                i += 1
            } else if b < 0x80 {
                // Fast path: emit contiguous plain ASCII non-whitespace run directly.
                let runStart = i
                i += 1
                while i < end {
                    let nb = buf[i]
                    if nb < 0x80 && nb != 0x26 && nb != 0x20 && nb != 0x09 && nb != 0x0A && nb != 0x0D && nb != 0x0B && nb != 0x0C {
                        i += 1
                    } else {
                        break
                    }
                }
                let count = i - runStart
                if let base = buf.baseAddress {
                    self.docBytes.append(contentsOf: UnsafeBufferPointer(start: base + runStart, count: count))
                }
                self.docUTF16Len += count
                tokenHasNonWS = true
                localLastSpace = false
            } else if b >= 0xC2, let (wsLen, isWS) = Self.checkUTF8Whitespace(buf, at: i, end: end), isWS {
                if !localLastSpace {
                    self.docBytes.append(0x20)
                    self.docUTF16Len += 1
                    localLastSpace = true
                }
                i += wsLen
            } else {
                // Non-ASCII UTF-8 sequence.
                let seqLen = (b & 0xE0) == 0xC0 ? 2 : ((b & 0xF0) == 0xE0 ? 3 : ((b & 0xF8) == 0xF0 ? 4 : 1))
                let actualEnd = min(end, i + seqLen)
                if let base = buf.baseAddress {
                    self.docBytes.append(contentsOf: UnsafeBufferPointer(start: base + i, count: actualEnd - i))
                }
                self.docUTF16Len += (seqLen == 4) ? 2 : 1
                i = actualEnd
                tokenHasNonWS = true
                localLastSpace = false
            }
        }

        if !tokenHasNonWS {
            self.docBytes.removeSubrange(saveBytes ..< self.docBytes.count)
            self.docUTF16Len = saveUTF16
            return
        }

        let writtenUTF16 = self.docUTF16Len - saveUTF16
        var spanStart = saveUTF16

        if self.pendingNewlines > 0, saveBytes > 0 {
            // Insert pending newlines strictly before this newly appended token.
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
            self.pendingNewlines = 0
        } else {
            self.pendingNewlines = 0
        }

        self.recordCurrentSpans(start: spanStart, length: writtenUTF16)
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
                self.styleSpans[self.styleSpans.count - 1] = StyleSpan(start: last.start, length: last.length + length, intentRaw: intentRaw)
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

    @inline(__always)
    private static func isWhitespaceScalar(_ scalar: UInt32) -> Bool {
        switch scalar {
        case 0x20, 0x09, 0x0A, 0x0D, 0x0B, 0x0C, 0x0085, 0x00A0, 0x1680, 0x2000 ... 0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
            true
        default:
            false
        }
    }

    @inline(__always)
    private static func checkUTF8Whitespace(
        _ buf: UnsafeBufferPointer<UInt8>,
        at i: Int,
        end: Int
    ) -> (Int, Bool)? {
        let b0 = buf[i]
        if b0 == 0xC2, i + 1 < end {
            let b1 = buf[i + 1]
            if b1 == 0xA0 || b1 == 0x85 { return (2, true) }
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

    @inline(__always)
    private static func appendScalarUTF8(_ value: UInt32, to out: inout [UInt8]) {
        if value < 0x80 {
            out.append(UInt8(value))
        } else if value < 0x800 {
            out.append(UInt8(0xC0 | (value >> 6)))
            out.append(UInt8(0x80 | (value & 0x3F)))
        } else if value < 0x10000 {
            out.append(UInt8(0xE0 | (value >> 12)))
            out.append(UInt8(0x80 | ((value >> 6) & 0x3F)))
            out.append(UInt8(0x80 | (value & 0x3F)))
        } else {
            out.append(UInt8(0xF0 | (value >> 18)))
            out.append(UInt8(0x80 | ((value >> 12) & 0x3F)))
            out.append(UInt8(0x80 | ((value >> 6) & 0x3F)))
            out.append(UInt8(0x80 | (value & 0x3F)))
        }
    }
}

// MARK: - HTMLEntities

/// Minimal, dependency-free HTML entity decoder: the named entities common in
/// podcast notes plus decimal/hex numeric references. Unknown entities are left
/// verbatim.
enum HTMLEntities {
    static func decode(_ string: String) -> String {
        guard string.utf8.contains(0x26 /* & */) else { return string }
        return string.utf8.withContiguousStorageIfAvailable { buf in
            Self.decodeUTF8(buf, start: 0, end: buf.count)
        } ?? {
            let bytes = Array(string.utf8)
            return bytes.withUnsafeBufferPointer { buf in
                Self.decodeUTF8(buf, start: 0, end: buf.count)
            }
        }()
    }

    static func decodeUTF8(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int
    ) -> String {
        var ampIdx = -1
        var i = start
        while i < end {
            if buf[i] == 0x26 {
                ampIdx = i
                break
            }
            i += 1
        }
        guard ampIdx >= 0, let base = buf.baseAddress else {
            guard start < end, let base = buf.baseAddress else { return "" }
            return String(decoding: UnsafeBufferPointer(start: base + start, count: end - start), as: UTF8.self)
        }

        var out: [UInt8] = []
        out.reserveCapacity(end - start)
        if ampIdx > start {
            out.append(contentsOf: UnsafeBufferPointer(start: base + start, count: ampIdx - start))
        }

        i = ampIdx
        while i < end {
            if buf[i] == 0x26 {
                if let (scalar, next) = Self.decodeEntityBytes(buf, at: i, end: end) {
                    Self.appendUTF8(scalar, to: &out)
                    i = next
                    continue
                }
                out.append(0x26)
                i += 1
            } else {
                out.append(buf[i])
                i += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    @inline(__always)
    static func decodeEntityBytes(
        _ buf: UnsafeBufferPointer<UInt8>,
        at amp: Int,
        end: Int
    ) -> (UInt32, Int)? {
        let bodyStart = amp + 1
        let maxSemi = min(end, bodyStart + 11)
        var semi = bodyStart
        while semi < maxSemi, buf[semi] != 0x3B {
            semi += 1
        }
        guard semi < maxSemi, semi > bodyStart else { return nil }
        let bodyLen = semi - bodyStart

        if buf[bodyStart] == 0x23 /* # */ {
            var p = bodyStart + 1
            guard p < semi else { return nil }
            var value: UInt32 = 0
            if buf[p] == 0x78 || buf[p] == 0x58 {
                p += 1
                guard p < semi else { return nil }
                while p < semi {
                    let b = buf[p]
                    let digit: UInt32
                    if b >= 0x30 && b <= 0x39 {
                        digit = UInt32(b - 0x30)
                    } else if b >= 0x61 && b <= 0x66 {
                        digit = UInt32(b - 0x61 + 10)
                    } else if b >= 0x41 && b <= 0x46 {
                        digit = UInt32(b - 0x41 + 10)
                    } else {
                        return nil
                    }
                    let (mul, o1) = value.multipliedReportingOverflow(by: 16)
                    let (add, o2) = mul.addingReportingOverflow(digit)
                    if o1 || o2 { return nil }
                    value = add
                    p += 1
                }
            } else {
                while p < semi {
                    let b = buf[p]
                    guard b >= 0x30 && b <= 0x39 else { return nil }
                    let (mul, o1) = value.multipliedReportingOverflow(by: 10)
                    let (add, o2) = mul.addingReportingOverflow(UInt32(b - 0x30))
                    if o1 || o2 { return nil }
                    value = add
                    p += 1
                }
            }
            guard Unicode.Scalar(value) != nil else { return nil }
            return (value, semi + 1)
        }

        if let scalar = Self.namedEntity(buf, start: bodyStart, len: bodyLen) {
            return (scalar, semi + 1)
        }
        return nil
    }

    @inline(__always)
    private static func namedEntity(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        len: Int
    ) -> UInt32? {
        switch len {
        case 2:
            if buf[start + 1] == 0x74 {
                if buf[start] == 0x6C { return 0x3C }
                if buf[start] == 0x67 { return 0x3E }
            }
        case 3:
            if eq(buf, start, "amp") { return 0x26 }
            if eq(buf, start, "reg") { return 0xAE }
            if eq(buf, start, "deg") { return 0xB0 }
        case 4:
            if eq(buf, start, "quot") { return 0x22 }
            if eq(buf, start, "apos") { return 0x27 }
            if eq(buf, start, "nbsp") { return 0xA0 }
            if eq(buf, start, "copy") { return 0xA9 }
            if eq(buf, start, "bull") { return 0x2022 }
        case 5:
            if eq(buf, start, "mdash") { return 0x2014 }
            if eq(buf, start, "ndash") { return 0x2013 }
            if eq(buf, start, "lsquo") { return 0x2018 }
            if eq(buf, start, "rsquo") { return 0x2019 }
            if eq(buf, start, "ldquo") { return 0x201C }
            if eq(buf, start, "rdquo") { return 0x201D }
            if eq(buf, start, "trade") { return 0x2122 }
        case 6:
            if eq(buf, start, "hellip") { return 0x2026 }
            if eq(buf, start, "middot") { return 0xB7 }
            if eq(buf, start, "eacute") { return 0xE9 }
        default:
            break
        }
        return nil
    }

    @inline(__always)
    private static func eq(
        _ buf: UnsafeBufferPointer<UInt8>,
        _ start: Int,
        _ lit: StaticString
    ) -> Bool {
        lit.withUTF8Buffer { l in
            for i in 0 ..< l.count where buf[start + i] != l[i] {
                return false
            }
            return true
        }
    }

    @inline(__always)
    private static func appendUTF8(_ value: UInt32, to out: inout [UInt8]) {
        if value < 0x80 {
            out.append(UInt8(value))
        } else if value < 0x800 {
            out.append(UInt8(0xC0 | (value >> 6)))
            out.append(UInt8(0x80 | (value & 0x3F)))
        } else if value < 0x10000 {
            out.append(UInt8(0xE0 | (value >> 12)))
            out.append(UInt8(0x80 | ((value >> 6) & 0x3F)))
            out.append(UInt8(0x80 | (value & 0x3F)))
        } else {
            out.append(UInt8(0xF0 | (value >> 18)))
            out.append(UInt8(0x80 | ((value >> 12) & 0x3F)))
            out.append(UInt8(0x80 | ((value >> 6) & 0x3F)))
            out.append(UInt8(0x80 | (value & 0x3F)))
        }
    }

    /// Only `http`/`https` links are kept; feed-supplied URLs are untrusted.
    static func webURL(_ raw: String?) -> URL? {
        guard let raw,
              let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        return url
    }
}
