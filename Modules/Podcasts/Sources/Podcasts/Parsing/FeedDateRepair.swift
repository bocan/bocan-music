import FeedKit
import Foundation

/// Rewrites or removes the dates in a feed that FeedKit cannot read, so that one
/// bad `pubDate` does not fail the whole feed.
///
/// FeedKit throws out of `Feed(data:)` on any date it cannot read (`2024-01-01`,
/// `01 Sept 2024`). `FeedParser.parse` calls this only after that parse has
/// failed, so a feed that parses today never comes through here.
///
/// A date FeedKit reads stays as the feed wrote it. A date it cannot read is
/// rewritten when it is one of the few shapes understood here (a long month
/// name, a date without a time), and its element is removed otherwise. The
/// episode then has no date; it keeps everything else.
struct FeedDateRepair {
    /// The repaired bytes, and how many date elements changed.
    struct Outcome {
        let data: Data
        let rewritten: Int
        let dropped: Int
    }

    /// What to do with one date value.
    private enum Verdict {
        case keep
        case rewrite(String)
        case drop
    }

    private struct DateMatch {
        let fullStart: Int
        let fullEnd: Int
        let nameStart: Int
        let nameEnd: Int
        let valStart: Int
        let valEnd: Int
    }

    /// Returns the repaired feed, or `nil` when FeedKit reads every date in
    /// `data` (the parse failed for some other reason) or no date was found.
    func repair(_ data: Data) -> Outcome? {
        let matches: [DateMatch] = data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return [] }
            let buf = UnsafeBufferPointer(start: ptr, count: raw.count)
            return Self.scanDateElements(buf)
        }
        guard !matches.isEmpty else { return nil }

        // Latin-1 maps every byte to one character and back, so any
        // ASCII-compatible encoding round-trips byte for byte.
        let values: [String] = data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return [] }
            let buf = UnsafeBufferPointer(start: ptr, count: raw.count)
            return matches.map { Self.trimmedLatin1(buf, start: $0.valStart, end: $0.valEnd) }
        }

        // One probe for the common case: every date is readable.
        if Self.feedKitReads(Set(values)) {
            return nil
        }

        var verdicts: [String: Verdict] = [:]
        verdicts.reserveCapacity(min(values.count, 64))
        var outBytes = Data()
        outBytes.reserveCapacity(data.count)
        var cursor = 0
        var rewritten = 0
        var dropped = 0

        data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let buf = UnsafeBufferPointer(start: ptr, count: raw.count)
            for (match, value) in zip(matches, values) {
                let verdict = verdicts[value] ?? Self.verdict(for: value)
                verdicts[value] = verdict

                if match.fullStart > cursor {
                    outBytes.append(ptr + cursor, count: match.fullStart - cursor)
                }
                switch verdict {
                case .keep:
                    outBytes.append(ptr + match.fullStart, count: match.fullEnd - match.fullStart)

                case let .rewrite(date):
                    outBytes.append(0x3C) // <
                    outBytes.append(ptr + match.nameStart, count: match.nameEnd - match.nameStart)
                    outBytes.append(0x3E) // >
                    outBytes.append(contentsOf: date.utf8)
                    outBytes.append(0x3C) // <
                    outBytes.append(0x2F) // /
                    outBytes.append(ptr + match.nameStart, count: match.nameEnd - match.nameStart)
                    outBytes.append(0x3E) // >
                    rewritten += 1

                case .drop:
                    dropped += 1
                }
                cursor = match.fullEnd
            }
            if cursor < buf.count {
                outBytes.append(ptr + cursor, count: buf.count - cursor)
            }
        }

        guard rewritten + dropped > 0 else { return nil }
        return Outcome(data: outBytes, rewritten: rewritten, dropped: dropped)
    }

    // MARK: - Element scanner

    /// Matches:
    /// `<(pubDate|lastBuildDate|updated|published|dc:date|sy:updateBase)(?:\s[^>]*)?>\s*(?:<!\[CDATA\[(.*?)\]\]>|([^<]*))\s*</\1\s*>`
    private static func scanDateElements(_ buf: UnsafeBufferPointer<UInt8>) -> [DateMatch] {
        let n = buf.count
        var matches: [DateMatch] = []
        var i = 0

        while i < n {
            guard buf[i] == 0x3C /* < */ else {
                i += 1
                continue
            }
            let nameStart = i + 1
            guard let nameLen = Self.matchDateElementName(buf, at: nameStart) else {
                i += 1
                continue
            }
            let nameEnd = nameStart + nameLen
            var j = nameEnd

            // Require '>' or ASCII whitespace before optional attributes.
            guard j < n else { break }
            if buf[j] != 0x3E /* > */ {
                guard Self.isASCIIWhitespace(buf[j]) else {
                    i += 1
                    continue
                }
                j += 1
                while j < n, buf[j] != 0x3E { j += 1 }
                guard j < n else { break }
            }
            j += 1 // past '>'

            // Skip leading whitespace before CDATA or text value.
            while j < n, Self.isASCIIWhitespace(buf[j]) { j += 1 }

            let valStart: Int
            let valEnd: Int
            var afterVal: Int

            if Self.hasPrefix(buf, at: j, literal: "<![CDATA[") {
                valStart = j + 9
                var k = valStart
                var foundEnd = false
                while k + 2 < n {
                    if buf[k] == 0x5D, buf[k + 1] == 0x5D, buf[k + 2] == 0x3E {
                        foundEnd = true
                        break
                    }
                    k += 1
                }
                guard foundEnd else {
                    i += 1
                    continue
                }
                valEnd = k
                afterVal = k + 3
            } else {
                valStart = j
                var k = j
                while k < n, buf[k] != 0x3C /* < */ { k += 1 }
                valEnd = k
                afterVal = k
            }

            // Skip trailing whitespace after CDATA (for plain text it is already before '<').
            while afterVal < n, Self.isASCIIWhitespace(buf[afterVal]) { afterVal += 1 }

            // Expect closing tag </name\s*>.
            guard afterVal + 2 + nameLen <= n,
                  buf[afterVal] == 0x3C,
                  buf[afterVal + 1] == 0x2F,
                  Self.bytesEqual(buf, at: afterVal + 2, otherAt: nameStart, count: nameLen) else {
                i += 1
                continue
            }
            var closeEnd = afterVal + 2 + nameLen
            while closeEnd < n, Self.isASCIIWhitespace(buf[closeEnd]) { closeEnd += 1 }
            guard closeEnd < n, buf[closeEnd] == 0x3E else {
                i += 1
                continue
            }
            let fullEnd = closeEnd + 1
            matches.append(DateMatch(
                fullStart: i,
                fullEnd: fullEnd,
                nameStart: nameStart,
                nameEnd: nameEnd,
                valStart: valStart,
                valEnd: valEnd
            ))
            i = fullEnd
        }

        return matches
    }

    @inline(__always)
    private static func matchDateElementName(_ buf: UnsafeBufferPointer<UInt8>, at pos: Int) -> Int? {
        guard pos + 7 <= buf.count else { return nil }
        switch buf[pos] {
        case 0x70: // p -> pubDate (7), published (9)
            if Self.hasPrefix(buf, at: pos, literal: "pubDate") { return 7 }
            if Self.hasPrefix(buf, at: pos, literal: "published") { return 9 }
        case 0x6C: // l -> lastBuildDate (13)
            if Self.hasPrefix(buf, at: pos, literal: "lastBuildDate") { return 13 }
        case 0x75: // u -> updated (7)
            if Self.hasPrefix(buf, at: pos, literal: "updated") { return 7 }
        case 0x64: // d -> dc:date (7)
            if Self.hasPrefix(buf, at: pos, literal: "dc:date") { return 7 }
        case 0x73: // s -> sy:updateBase (13)
            if Self.hasPrefix(buf, at: pos, literal: "sy:updateBase") { return 13 }
        default:
            break
        }
        return nil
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
    private static func bytesEqual(
        _ buf: UnsafeBufferPointer<UInt8>,
        at a: Int,
        otherAt b: Int,
        count: Int
    ) -> Bool {
        for i in 0 ..< count where buf[a + i] != buf[b + i] {
            return false
        }
        return true
    }

    @inline(__always)
    private static func isASCIIWhitespace(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x0B || b == 0x0C
    }

    private static func trimmedLatin1(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int
    ) -> String {
        var s = start
        var e = end
        while s < e, Self.isASCIIWhitespace(buf[s]) { s += 1 }
        while e > s, Self.isASCIIWhitespace(buf[e - 1]) { e -= 1 }
        guard s < e, let base = buf.baseAddress else { return "" }
        // Fast path for pure ASCII (all valid feed dates).
        var isASCII = true
        var i = s
        while i < e {
            if buf[i] >= 0x80 {
                isASCII = false
                break
            }
            i += 1
        }
        if isASCII {
            return String(decoding: UnsafeBufferPointer(start: base + s, count: e - s), as: UTF8.self)
        }
        let slice = Data(bytes: base + s, count: e - s)
        return String(data: slice, encoding: .isoLatin1) ?? ""
    }

    // MARK: - Verdicts

    private static func verdict(for value: String) -> Verdict {
        if value.isEmpty || self.feedKitReads([value]) {
            return .keep
        }
        let shortened = self.shorteningMonths(in: value)
        if shortened != value, self.feedKitReads([shortened]) {
            return .rewrite(shortened)
        }
        if let date = self.dateOnly(shortened) {
            return .rewrite(Self.formatISO8601GMT(date))
        }
        return .drop
    }

    /// True when FeedKit reads every value as a date. The probe is a minimal
    /// RSS document, because FeedKit's date reader is not public.
    private static func feedKitReads(_ values: Set<String>) -> Bool {
        var probe = #"<rss version="2.0"><channel><title>probe</title>"#
        probe.reserveCapacity(probe.utf8.count + values.count * 64 + 16)
        for value in values {
            probe += "<item><pubDate>"
            if value.utf8.contains(where: { $0 == 0x26 || $0 == 0x3C || $0 == 0x3E }) {
                for b in value.utf8 {
                    switch b {
                    case 0x26: probe += "&amp;"
                    case 0x3C: probe += "&lt;"
                    case 0x3E: probe += "&gt;"
                    default: probe.unicodeScalars.append(Unicode.Scalar(b))
                    }
                }
            } else {
                probe += value
            }
            probe += "</pubDate></item>"
        }
        probe += "</channel></rss>"
        do {
            _ = try Feed(data: Data(probe.utf8))
            return true
        } catch {
            return false
        }
    }

    // MARK: - Month shortening (single-pass ASCII word scan)

    @inline(__always)
    private static func isWordByte(_ b: UInt8) -> Bool {
        (b >= 0x41 && b <= 0x5A) ||
            (b >= 0x61 && b <= 0x7A) ||
            (b >= 0x30 && b <= 0x39) ||
            b == 0x5F
    }

    /// Single-pass replacement of long month names (and "Sept") on ASCII word
    /// boundaries with RFC 822 three-letter month abbreviations.
    static func shorteningMonths(in value: String) -> String {
        guard value.utf8.count >= 4 else { return value }
        return value.utf8.withContiguousStorageIfAvailable { buf in
            Self.shorteningMonthsUTF8(buf, original: value)
        } ?? {
            let bytes = Array(value.utf8)
            return bytes.withUnsafeBufferPointer { buf in
                Self.shorteningMonthsUTF8(buf, original: value)
            }
        }()
    }

    private static func shorteningMonthsUTF8(
        _ buf: UnsafeBufferPointer<UInt8>,
        original: String
    ) -> String {
        let n = buf.count
        var out: [UInt8]?
        var copied = 0
        var i = 0

        while i < n {
            if !Self.isWordByte(buf[i]) {
                i += 1
                continue
            }
            let wordStart = i
            while i < n, Self.isWordByte(buf[i]) { i += 1 }
            let wordLen = i - wordStart
            // Shortest target is "Sept" (4), longest is "September" (9).
            guard wordLen >= 4, wordLen <= 9 else { continue }
            if let repl = Self.monthAbbreviation(buf, start: wordStart, len: wordLen) {
                if out == nil {
                    var arr: [UInt8] = []
                    arr.reserveCapacity(n)
                    out = arr
                }
                if wordStart > copied, let base = buf.baseAddress {
                    out?.append(contentsOf: UnsafeBufferPointer(start: base + copied, count: wordStart - copied))
                }
                out?.append(repl.0)
                out?.append(repl.1)
                out?.append(repl.2)
                copied = i
            }
        }

        guard var finalBytes = out else { return original }
        if copied < n, let base = buf.baseAddress {
            finalBytes.append(contentsOf: UnsafeBufferPointer(start: base + copied, count: n - copied))
        }
        return String(decoding: finalBytes, as: UTF8.self)
    }

    @inline(__always)
    private static func asciiLower(_ b: UInt8) -> UInt8 {
        (b >= 0x41 && b <= 0x5A) ? (b | 0x20) : b
    }

    @inline(__always)
    private static func matchWordCI(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        literal: StaticString
    ) -> Bool {
        literal.withUTF8Buffer { lit in
            for i in 0 ..< lit.count where Self.asciiLower(buf[start + i]) != lit[i] {
                return false
            }
            return true
        }
    }

    @inline(__always)
    private static func monthAbbreviation(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        len: Int
    ) -> (UInt8, UInt8, UInt8)? {
        let b0 = Self.asciiLower(buf[start])
        switch len {
        case 4:
            if b0 == 0x6A, Self.matchWordCI(buf, start: start, literal: "june") { return (0x4A, 0x75, 0x6E) } // Jun
            if b0 == 0x6A, Self.matchWordCI(buf, start: start, literal: "july") { return (0x4A, 0x75, 0x6C) } // Jul
            if b0 == 0x73, Self.matchWordCI(buf, start: start, literal: "sept") { return (0x53, 0x65, 0x70) } // Sep
        case 5:
            if b0 == 0x6D, Self.matchWordCI(buf, start: start, literal: "march") { return (0x4D, 0x61, 0x72) } // Mar
            if b0 == 0x61, Self.matchWordCI(buf, start: start, literal: "april") { return (0x41, 0x70, 0x72) } // Apr
        case 6:
            if b0 == 0x61, Self.matchWordCI(buf, start: start, literal: "august") { return (0x41, 0x75, 0x67) } // Aug
        case 7:
            if b0 == 0x6A, Self.matchWordCI(buf, start: start, literal: "january") { return (0x4A, 0x61, 0x6E) } // Jan
            if b0 == 0x6F, Self.matchWordCI(buf, start: start, literal: "october") { return (0x4F, 0x63, 0x74) } // Oct
        case 8:
            if b0 == 0x66, Self.matchWordCI(buf, start: start, literal: "february") { return (0x46, 0x65, 0x62) } // Feb
            if b0 == 0x6E, Self.matchWordCI(buf, start: start, literal: "november") { return (0x4E, 0x6F, 0x76) } // Nov
            if b0 == 0x64, Self.matchWordCI(buf, start: start, literal: "december") { return (0x44, 0x65, 0x63) } // Dec
        case 9:
            if b0 == 0x73, Self.matchWordCI(buf, start: start, literal: "september") { return (0x53, 0x65, 0x70) } // Sep
        default:
            break
        }
        return nil
    }

    // MARK: - Direct strict ASCII date-only parser

    /// Reads a date that has no time (`yyyy-MM-dd`, `d MMM yyyy`, `MMM d, yyyy`),
    /// with or without a leading weekday, as midnight UTC of that day.
    static func dateOnly(_ value: String) -> Date? {
        value.utf8.withContiguousStorageIfAvailable { buf in
            Self.dateOnlyUTF8(buf)
        } ?? {
            let bytes = Array(value.utf8)
            return bytes.withUnsafeBufferPointer { buf in
                Self.dateOnlyUTF8(buf)
            }
        }()
    }

    private static func dateOnlyUTF8(_ buf: UnsafeBufferPointer<UInt8>) -> Date? {
        var s = 0
        let e = buf.count
        guard s < e else { return nil }

        // Strip optional leading weekday ("Sun, ...").
        var comma = -1
        var allLetters = true
        var i = s
        while i < e {
            let b = buf[i]
            if b == 0x2C /* , */ {
                comma = i
                break
            }
            if !((b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)) {
                allLetters = false
                if b >= 0x80 { break }
            }
            i += 1
        }
        if comma > s, allLetters {
            s = comma + 1
            while s < e, buf[s] == 0x20 || buf[s] == 0x09 { s += 1 }
        }
        var end = e
        while end > s, buf[end - 1] == 0x20 || buf[end - 1] == 0x09 { end -= 1 }
        guard s < end else { return nil }

        let len = end - s
        let year: Int
        let month: Int
        let day: Int

        if len == 10, buf[s + 4] == 0x2D /* - */, buf[s + 7] == 0x2D /* - */ {
            // yyyy-MM-dd
            guard let y = Self.parseDigits(buf, start: s, count: 4),
                  let m = Self.parseDigits(buf, start: s + 5, count: 2),
                  let d = Self.parseDigits(buf, start: s + 8, count: 2) else {
                return nil
            }
            year = y
            month = m
            day = d
        } else if Self.isDigit(buf[s]) {
            // d MMM yyyy
            var p = s
            guard let (d, next) = Self.parse1or2Digits(buf, at: p, end: end) else { return nil }
            p = next
            guard p < end, buf[p] == 0x20 else { return nil }
            p += 1
            guard p + 4 < end, let m = Self.parseMonth3(buf, at: p) else { return nil }
            p += 3
            guard p < end, buf[p] == 0x20 else { return nil }
            p += 1
            guard p + 4 == end, let y = Self.parseDigits(buf, start: p, count: 4) else { return nil }
            year = y
            month = m
            day = d
        } else {
            // MMM d, yyyy
            guard len >= 10, let m = Self.parseMonth3(buf, at: s) else { return nil }
            var p = s + 3
            guard p < end, buf[p] == 0x20 else { return nil }
            p += 1
            guard let (d, next) = Self.parse1or2Digits(buf, at: p, end: end) else { return nil }
            p = next
            guard p + 6 == end, buf[p] == 0x2C /* , */, buf[p + 1] == 0x20 else { return nil }
            guard let y = Self.parseDigits(buf, start: p + 2, count: 4) else { return nil }
            year = y
            month = m
            day = d
        }

        guard year >= 1, month >= 1, month <= 12, day >= 1,
              day <= Self.daysInMonth(month, year: year) else {
            return nil
        }

        let days = Self.daysFromCivil(year: year, month: month, day: day)
        return Date(timeIntervalSince1970: Double(days) * 86_400.0)
    }

    @inline(__always)
    private static func isDigit(_ b: UInt8) -> Bool {
        b >= 0x30 && b <= 0x39
    }

    @inline(__always)
    private static func parseDigits(_ buf: UnsafeBufferPointer<UInt8>, start: Int, count: Int) -> Int? {
        var v = 0
        for i in 0 ..< count {
            let b = buf[start + i]
            guard b >= 0x30 && b <= 0x39 else { return nil }
            v = v * 10 + Int(b - 0x30)
        }
        return v
    }

    @inline(__always)
    private static func parse1or2Digits(_ buf: UnsafeBufferPointer<UInt8>, at start: Int, end: Int) -> (Int, Int)? {
        guard start < end, Self.isDigit(buf[start]) else { return nil }
        let d0 = Int(buf[start] - 0x30)
        if start + 1 < end, Self.isDigit(buf[start + 1]) {
            return (d0 * 10 + Int(buf[start + 1] - 0x30), start + 2)
        }
        return (d0, start + 1)
    }

    @inline(__always)
    private static func parseMonth3(_ buf: UnsafeBufferPointer<UInt8>, at pos: Int) -> Int? {
        let a = Self.asciiLower(buf[pos])
        let b = Self.asciiLower(buf[pos + 1])
        let c = Self.asciiLower(buf[pos + 2])
        switch (a, b, c) {
        case (0x6A, 0x61, 0x6E): return 1  // jan
        case (0x66, 0x65, 0x62): return 2  // feb
        case (0x6D, 0x61, 0x72): return 3  // mar
        case (0x61, 0x70, 0x72): return 4  // apr
        case (0x6D, 0x61, 0x79): return 5  // may
        case (0x6A, 0x75, 0x6E): return 6  // jun
        case (0x6A, 0x75, 0x6C): return 7  // jul
        case (0x61, 0x75, 0x67): return 8  // aug
        case (0x73, 0x65, 0x70): return 9  // sep
        case (0x6F, 0x63, 0x74): return 10 // oct
        case (0x6E, 0x6F, 0x76): return 11 // nov
        case (0x64, 0x65, 0x63): return 12 // dec
        default: return nil
        }
    }

    @inline(__always)
    private static func daysInMonth(_ month: Int, year: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2:
            return (year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)) ? 29 : 28
        default: return 0
        }
    }

    /// Howard Hinnant's Gregorian calendar day-count formula relative to 1970-01-01.
    @inline(__always)
    private static func daysFromCivil(year: Int, month: Int, day: Int) -> Int64 {
        let y = Int64(year) - (month <= 2 ? 1 : 0)
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let m = Int64(month)
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + Int64(day) - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    /// Formats a midnight-UTC `Date` as `YYYY-MM-DDT00:00:00Z` without `DateFormatter`.
    private static func formatISO8601GMT(_ date: Date) -> String {
        let totalDays = Int64(date.timeIntervalSince1970 / 86_400.0)
        let z = totalDays + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        var y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp + (mp < 10 ? 3 : -9)
        if m <= 2 { y += 1 }
        return String(unsafeUninitializedCapacity: 20) { dst in
            let yi = Int(y), mi = Int(m), di = Int(d)
            dst[0] = UInt8(48 + (yi / 1000) % 10)
            dst[1] = UInt8(48 + (yi / 100) % 10)
            dst[2] = UInt8(48 + (yi / 10) % 10)
            dst[3] = UInt8(48 + yi % 10)
            dst[4] = 0x2D // -
            dst[5] = UInt8(48 + mi / 10)
            dst[6] = UInt8(48 + mi % 10)
            dst[7] = 0x2D // -
            dst[8] = UInt8(48 + di / 10)
            dst[9] = UInt8(48 + di % 10)
            dst[10] = 0x54 // T
            dst[11] = 0x30; dst[12] = 0x30; dst[13] = 0x3A // 00:
            dst[14] = 0x30; dst[15] = 0x30; dst[16] = 0x3A // 00:
            dst[17] = 0x30; dst[18] = 0x30; dst[19] = 0x5A // 00Z
            return 20
        }
    }
}
