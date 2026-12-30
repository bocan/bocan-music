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
    enum Verdict {
        case keep
        case rewrite(String)
        case drop
    }

    struct DateMatch {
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
            return Self.scanDateElements(UnsafeBufferPointer(start: ptr, count: raw.count))
        }
        guard !matches.isEmpty else { return nil }

        let values: [String] = data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return [] }
            let buf = UnsafeBufferPointer(start: ptr, count: raw.count)
            return matches.map { Self.trimmedLatin1(buf, start: $0.valStart, end: $0.valEnd) }
        }
        if Self.feedKitReads(Set(values)) {
            return nil
        }

        let outcome = Self.applyVerdicts(data: data, matches: matches, values: values)
        guard outcome.rewritten + outcome.dropped > 0 else { return nil }
        return outcome
    }

    private static func applyVerdicts(data: Data, matches: [DateMatch], values: [String]) -> Outcome {
        var verdicts: [String: Verdict] = [:]
        verdicts.reserveCapacity(min(values.count, 64))
        var outBytes = Data()
        outBytes.reserveCapacity(data.count)
        var cursor = 0
        var rewritten = 0
        var dropped = 0

        data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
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
                    Self.appendRewrittenElement(ptr: ptr, match: match, date: date, into: &outBytes)
                    rewritten += 1

                case .drop:
                    dropped += 1
                }
                cursor = match.fullEnd
            }
            if cursor < raw.count {
                outBytes.append(ptr + cursor, count: raw.count - cursor)
            }
        }
        return Outcome(data: outBytes, rewritten: rewritten, dropped: dropped)
    }

    private static func appendRewrittenElement(
        ptr: UnsafePointer<UInt8>,
        match: DateMatch,
        date: String,
        into outBytes: inout Data
    ) {
        let nameLen = match.nameEnd - match.nameStart
        outBytes.append(0x3C)
        outBytes.append(ptr + match.nameStart, count: nameLen)
        outBytes.append(0x3E)
        outBytes.append(contentsOf: date.utf8)
        outBytes.append(0x3C)
        outBytes.append(0x2F)
        outBytes.append(ptr + match.nameStart, count: nameLen)
        outBytes.append(0x3E)
    }

    // MARK: - Element scanner

    private static func scanDateElements(_ buf: UnsafeBufferPointer<UInt8>) -> [DateMatch] {
        let n = buf.count
        var matches: [DateMatch] = []
        var i = 0
        while i < n {
            guard buf[i] == 0x3C, let match = Self.parseDateElement(buf, at: i) else {
                i += 1
                continue
            }
            matches.append(match)
            i = match.fullEnd
        }
        return matches
    }

    private static func parseDateElement(_ buf: UnsafeBufferPointer<UInt8>, at start: Int) -> DateMatch? {
        let n = buf.count
        let nameStart = start + 1
        guard let nameLen = Self.matchDateElementName(buf, at: nameStart) else { return nil }
        let nameEnd = nameStart + nameLen
        guard let afterOpen = Self.skipOpenTagEnd(buf, from: nameEnd) else { return nil }

        var j = afterOpen
        while j < n, Self.isASCIIWhitespace(buf[j]) {
            j += 1
        }
        guard let valueSpan = Self.readDateValue(buf, from: j) else { return nil }

        var afterVal = valueSpan.after
        while afterVal < n, Self.isASCIIWhitespace(buf[afterVal]) {
            afterVal += 1
        }
        guard afterVal + 2 + nameLen <= n,
              buf[afterVal] == 0x3C,
              buf[afterVal + 1] == 0x2F,
              Self.bytesEqual(buf, at: afterVal + 2, otherAt: nameStart, count: nameLen) else {
            return nil
        }
        var closeEnd = afterVal + 2 + nameLen
        while closeEnd < n, Self.isASCIIWhitespace(buf[closeEnd]) {
            closeEnd += 1
        }
        guard closeEnd < n, buf[closeEnd] == 0x3E else { return nil }
        return DateMatch(
            fullStart: start,
            fullEnd: closeEnd + 1,
            nameStart: nameStart,
            nameEnd: nameEnd,
            valStart: valueSpan.start,
            valEnd: valueSpan.end
        )
    }

    private static func skipOpenTagEnd(_ buf: UnsafeBufferPointer<UInt8>, from start: Int) -> Int? {
        let n = buf.count
        var j = start
        guard j < n else { return nil }
        if buf[j] != 0x3E {
            guard Self.isASCIIWhitespace(buf[j]) else { return nil }
            j += 1
            while j < n, buf[j] != 0x3E {
                j += 1
            }
            guard j < n else { return nil }
        }
        return j + 1
    }

    private struct ValueSpan {
        let start: Int
        let end: Int
        let after: Int
    }

    private static func readDateValue(_ buf: UnsafeBufferPointer<UInt8>, from start: Int) -> ValueSpan? {
        let n = buf.count
        if Self.hasPrefix(buf, at: start, literal: "<![CDATA[") {
            let valStart = start + 9
            var k = valStart
            while k + 2 < n {
                if buf[k] == 0x5D, buf[k + 1] == 0x5D, buf[k + 2] == 0x3E {
                    return ValueSpan(start: valStart, end: k, after: k + 3)
                }
                k += 1
            }
            return nil
        }
        var k = start
        while k < n, buf[k] != 0x3C {
            k += 1
        }
        return ValueSpan(start: start, end: k, after: k)
    }

    @inline(__always)
    private static func matchDateElementName(_ buf: UnsafeBufferPointer<UInt8>, at pos: Int) -> Int? {
        guard pos + 7 <= buf.count else { return nil }
        switch buf[pos] {
        case 0x70:
            if self.hasPrefix(buf, at: pos, literal: "pubDate") {
                return 7
            }
            if self.hasPrefix(buf, at: pos, literal: "published") {
                return 9
            }

        case 0x6C:
            if self.hasPrefix(buf, at: pos, literal: "lastBuildDate") {
                return 13
            }

        case 0x75:
            if self.hasPrefix(buf, at: pos, literal: "updated") {
                return 7
            }

        case 0x64:
            if self.hasPrefix(buf, at: pos, literal: "dc:date") {
                return 7
            }

        case 0x73:
            if self.hasPrefix(buf, at: pos, literal: "sy:updateBase") {
                return 13
            }

        default:
            break
        }
        return nil
    }

    @inline(__always)
    private static func hasPrefix(_ buf: UnsafeBufferPointer<UInt8>, at pos: Int, literal: StaticString) -> Bool {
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
    private static func bytesEqual(_ buf: UnsafeBufferPointer<UInt8>, at first: Int, otherAt second: Int, count: Int) -> Bool {
        for i in 0 ..< count where buf[first + i] != buf[second + i] {
            return false
        }
        return true
    }

    @inline(__always)
    static func isASCIIWhitespace(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x0B || b == 0x0C
    }

    private static func trimmedLatin1(_ buf: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> String {
        var s = start
        var endIdx = end
        while s < endIdx, Self.isASCIIWhitespace(buf[s]) {
            s += 1
        }
        while endIdx > s, Self.isASCIIWhitespace(buf[endIdx - 1]) {
            endIdx -= 1
        }
        guard s < endIdx, let base = buf.baseAddress else { return "" }
        var isASCII = true
        var i = s
        while i < endIdx {
            if buf[i] >= 0x80 {
                isASCII = false
                break
            }
            i += 1
        }
        if isASCII {
            return String(bytes: UnsafeBufferPointer(start: base + s, count: endIdx - s), encoding: .utf8) ?? ""
        }
        return String(data: Data(bytes: base + s, count: endIdx - s), encoding: .isoLatin1) ?? ""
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

    private static func feedKitReads(_ values: Set<String>) -> Bool {
        var probe = #"<rss version="2.0"><channel><title>probe</title>"#
        probe.reserveCapacity(probe.utf8.count + values.count * 64 + 16)
        for value in values {
            probe += "<item><pubDate>"
            if value.utf8.contains(where: { $0 == 0x26 || $0 == 0x3C || $0 == 0x3E }) {
                for b in value.utf8 {
                    switch b {
                    case 0x26:
                        probe += "&amp;"

                    case 0x3C:
                        probe += "&lt;"

                    case 0x3E:
                        probe += "&gt;"

                    default:
                        probe.unicodeScalars.append(Unicode.Scalar(b))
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
}
