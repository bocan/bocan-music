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
        var builder = SafeHTMLBuilder(capacityHint: buf.count)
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
              self.asciiLower(buf[start + 1]) == 0x6C, // l
              self.asciiLower(buf[start + 2]) == 0x74, // t
              buf[start + 3] == 0x3B // ;
        else { return nil }

        var i = start + 4
        var isClosing = false
        if i < n, buf[i] == 0x2F /* / */ {
            isClosing = true
            i += 1
        }

        let nameStart = i
        while i < n, self.isASCIILetter(buf[i]) {
            i += 1
        }
        let nameLen = i - nameStart
        guard let tag = matchInlineTag(buf, start: nameStart, len: nameLen) else { return nil }

        if !isClosing, i < n, buf[i] == 0x2F /* / */ {
            i += 1
        }

        guard i + 4 <= n,
              buf[i] == 0x26, // &
              self.asciiLower(buf[i + 1]) == 0x67, // g
              self.asciiLower(buf[i + 2]) == 0x74, // t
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
            switch self.asciiLower(buf[start]) {
            case 0x62:
                return .b

            case 0x69:
                return .i

            case 0x75:
                return .underline

            default:
                return nil
            }

        case 2:
            let b0 = self.asciiLower(buf[start])
            let b1 = self.asciiLower(buf[start + 1])
            if b0 == 0x65, b1 == 0x6D {
                return .em
            }
            if b0 == 0x62, b1 == 0x72 {
                return .br
            }
            return nil

        case 6:
            if self.matchCI(buf, start: start, literal: "strong") {
                return .strong
            }
            return nil

        default:
            return nil
        }
    }

    private struct TagBounds {
        let nameStart: Int
        let nameLen: Int
        let attrStart: Int
        let attrEnd: Int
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
            while i < n, buf[i] != 0x3E /* > */ {
                i += 1
            }
            return (nil, min(i + 1, n))
        }

        let isClosing = buf[i] == 0x2F /* / */
        if isClosing {
            i += 1
        }

        guard let bounds = Self.scanTagBounds(buf, from: i) else {
            return nil
        }
        let end = bounds.attrEnd + 1

        if !isClosing, let rawTag = matchRawTextTag(buf, start: bounds.nameStart, len: bounds.nameLen) {
            return (nil, self.skipRawText(buf, tag: rawTag, from: end))
        }

        guard let tag = matchKnownTag(buf, start: bounds.nameStart, len: bounds.nameLen) else {
            return (nil, end)
        }
        if isClosing {
            return (.close(tag), end)
        }
        let href: URL? = (tag == .anchor) ? self.extractHref(buf, start: bounds.attrStart, end: bounds.attrEnd) : nil
        return (.open(tag, href: href), end)
    }

    @inline(__always)
    private static func scanTagBounds(
        _ buf: UnsafeBufferPointer<UInt8>,
        from start: Int
    ) -> TagBounds? {
        let n = buf.count
        var i = start
        while i < n, self.isASCIILetterOrDigit(buf[i]) {
            i += 1
        }
        let nameLen = i - start
        guard nameLen > 0 else { return nil }

        let attrStart = i
        while i < n, buf[i] != 0x3E /* > */ {
            i += 1
        }
        guard i < n else { return nil }
        return TagBounds(nameStart: start, nameLen: nameLen, attrStart: attrStart, attrEnd: i)
    }

    private static func matchRawTextTag(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        len: Int
    ) -> RawTextTag? {
        switch len {
        case 4:
            if self.matchCI(buf, start: start, literal: "head") {
                return .head
            }

        case 5:
            let b0 = self.asciiLower(buf[start])
            if b0 == 0x73, self.matchCI(buf, start: start, literal: "style") {
                return .style
            }
            if b0 == 0x74, self.matchCI(buf, start: start, literal: "title") {
                return .title
            }

        case 6:
            if self.matchCI(buf, start: start, literal: "script") {
                return .script
            }

        case 8:
            if self.matchCI(buf, start: start, literal: "noscript") {
                return .noscript
            }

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
        case .script:
            "</script"

        case .style:
            "</style"

        case .head:
            "</head"

        case .title:
            "</title"

        case .noscript:
            "</noscript"
        }
        let litLen = lit.utf8CodeUnitCount
        let n = buf.count
        var i = start
        while i + litLen <= n {
            if buf[i] == 0x3C, buf[i + 1] == 0x2F,
               self.matchCI(buf, start: i, literal: lit) {
                var j = i + litLen
                while j < n, buf[j] != 0x3E {
                    j += 1
                }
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
            self.matchSingleCharTag(self.asciiLower(buf[start]))

        case 2:
            self.matchTwoCharTag(
                self.asciiLower(buf[start]),
                self.asciiLower(buf[start + 1])
            )

        case 3:
            self.matchCI(buf, start: start, literal: "div") ? .div : nil

        case 6:
            self.matchCI(buf, start: start, literal: "strong") ? .strong : nil

        case 10:
            self.matchCI(buf, start: start, literal: "blockquote") ? .blockquote : nil

        default:
            nil
        }
    }

    @inline(__always)
    private static func matchSingleCharTag(_ b: UInt8) -> HTMLTag? {
        switch b {
        case 0x61:
            .anchor

        case 0x62:
            .b

        case 0x69:
            .i

        case 0x70:
            .paragraph

        case 0x75:
            .underline

        default:
            nil
        }
    }

    @inline(__always)
    private static func matchTwoCharTag(_ b0: UInt8, _ b1: UInt8) -> HTMLTag? {
        if b0 == 0x68 {
            return self.matchHeadingDigit(b1)
        }
        if b0 == 0x62, b1 == 0x72 {
            return .br
        }
        if b0 == 0x65, b1 == 0x6D {
            return .em
        }
        if b0 == 0x6C, b1 == 0x69 {
            return .li
        }
        if b0 == 0x6F, b1 == 0x6C {
            return .ol
        }
        if b0 == 0x75, b1 == 0x6C {
            return .ul
        }
        return nil
    }

    @inline(__always)
    private static func matchHeadingDigit(_ b1: UInt8) -> HTMLTag? {
        switch b1 {
        case 0x31:
            .h1

        case 0x32:
            .h2

        case 0x33:
            .h3

        case 0x34:
            .h4

        case 0x35:
            .h5

        case 0x36:
            .h6

        default:
            nil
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
            if self.asciiLower(buf[i]) == 0x68,
               self.asciiLower(buf[i + 1]) == 0x72,
               self.asciiLower(buf[i + 2]) == 0x65,
               self.asciiLower(buf[i + 3]) == 0x66 {
                var j = i + 4
                while j < end, buf[j] == 0x20 || buf[j] == 0x3D {
                    j += 1
                }
                guard j < end else { return nil }
                let quote = buf[j]
                guard quote == 0x22 || quote == 0x27 else { return nil }
                j += 1
                let valStart = j
                while j < end, buf[j] != quote {
                    j += 1
                }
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
        self.isASCIILetter(b) || (b >= 0x30 && b <= 0x39)
    }

    @inline(__always)
    private static func matchCI(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        literal: StaticString
    ) -> Bool {
        literal.withUTF8Buffer { lit in
            for k in 0 ..< lit.count where self.asciiLower(buf[start + k]) != lit[k] {
                return false
            }
            return true
        }
    }
}
