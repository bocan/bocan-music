import Foundation

// MARK: - FeedDateRepair month shortening & ASCII date-only parsing

extension FeedDateRepair {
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
            while i < n, Self.isWordByte(buf[i]) {
                i += 1
            }
            let wordLen = i - wordStart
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
                out?.append(repl.b0)
                out?.append(repl.b1)
                out?.append(repl.b2)
                copied = i
            }
        }

        guard var finalBytes = out else { return original }
        if copied < n, let base = buf.baseAddress {
            finalBytes.append(contentsOf: UnsafeBufferPointer(start: base + copied, count: n - copied))
        }
        return String(bytes: finalBytes, encoding: .utf8) ?? original
    }

    @inline(__always)
    private static func asciiLower(_ b: UInt8) -> UInt8 {
        (b >= 0x41 && b <= 0x5A) ? (b | 0x20) : b
    }

    @inline(__always)
    private static func matchWordCI(_ buf: UnsafeBufferPointer<UInt8>, start: Int, literal: StaticString) -> Bool {
        literal.withUTF8Buffer { lit in
            for i in 0 ..< lit.count where Self.asciiLower(buf[start + i]) != lit[i] {
                return false
            }
            return true
        }
    }

    private struct MonthTriple {
        let b0: UInt8
        let b1: UInt8
        let b2: UInt8
    }

    @inline(__always)
    private static func monthAbbreviation(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        len: Int
    ) -> MonthTriple? {
        let b0 = Self.asciiLower(buf[start])
        switch len {
        case 4:
            return Self.monthAbbrevLen4(buf, start: start, firstByte: b0)

        case 5:
            return Self.monthAbbrevLen5(buf, start: start, firstByte: b0)

        case 6:
            return (b0 == 0x61 && Self.matchWordCI(buf, start: start, literal: "august"))
                ? MonthTriple(b0: 0x41, b1: 0x75, b2: 0x67)
                : nil

        case 7:
            return Self.monthAbbrevLen7(buf, start: start, firstByte: b0)

        case 8:
            return Self.monthAbbrevLen8(buf, start: start, firstByte: b0)

        case 9:
            return (b0 == 0x73 && Self.matchWordCI(buf, start: start, literal: "september"))
                ? MonthTriple(b0: 0x53, b1: 0x65, b2: 0x70)
                : nil

        default:
            return nil
        }
    }

    private static func monthAbbrevLen4(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        firstByte b0: UInt8
    ) -> MonthTriple? {
        if b0 == 0x6A, self.matchWordCI(buf, start: start, literal: "june") {
            return MonthTriple(b0: 0x4A, b1: 0x75, b2: 0x6E)
        }
        if b0 == 0x6A, self.matchWordCI(buf, start: start, literal: "july") {
            return MonthTriple(b0: 0x4A, b1: 0x75, b2: 0x6C)
        }
        if b0 == 0x73, self.matchWordCI(buf, start: start, literal: "sept") {
            return MonthTriple(b0: 0x53, b1: 0x65, b2: 0x70)
        }
        return nil
    }

    private static func monthAbbrevLen5(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        firstByte b0: UInt8
    ) -> MonthTriple? {
        if b0 == 0x6D, self.matchWordCI(buf, start: start, literal: "march") {
            return MonthTriple(b0: 0x4D, b1: 0x61, b2: 0x72)
        }
        if b0 == 0x61, self.matchWordCI(buf, start: start, literal: "april") {
            return MonthTriple(b0: 0x41, b1: 0x70, b2: 0x72)
        }
        return nil
    }

    private static func monthAbbrevLen7(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        firstByte b0: UInt8
    ) -> MonthTriple? {
        if b0 == 0x6A, self.matchWordCI(buf, start: start, literal: "january") {
            return MonthTriple(b0: 0x4A, b1: 0x61, b2: 0x6E)
        }
        if b0 == 0x6F, self.matchWordCI(buf, start: start, literal: "october") {
            return MonthTriple(b0: 0x4F, b1: 0x63, b2: 0x74)
        }
        return nil
    }

    private static func monthAbbrevLen8(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        firstByte b0: UInt8
    ) -> MonthTriple? {
        if b0 == 0x66, self.matchWordCI(buf, start: start, literal: "february") {
            return MonthTriple(b0: 0x46, b1: 0x65, b2: 0x62)
        }
        if b0 == 0x6E, self.matchWordCI(buf, start: start, literal: "november") {
            return MonthTriple(b0: 0x4E, b1: 0x6F, b2: 0x76)
        }
        if b0 == 0x64, self.matchWordCI(buf, start: start, literal: "december") {
            return MonthTriple(b0: 0x44, b1: 0x65, b2: 0x63)
        }
        return nil
    }

    // MARK: - Direct strict ASCII date-only parser

    private struct CivilDate {
        let year: Int
        let month: Int
        let day: Int
    }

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
        let (startIdx, endIdx) = Self.stripOptionalWeekday(buf)
        guard startIdx < endIdx else { return nil }
        let len = endIdx - startIdx

        let parsed: CivilDate? = if len == 10, buf[startIdx + 4] == 0x2D, buf[startIdx + 7] == 0x2D {
            Self.parseISO(buf, start: startIdx)
        } else if Self.isDigit(buf[startIdx]) {
            Self.parseDayMonthYear(buf, start: startIdx, end: endIdx)
        } else {
            Self.parseMonthDayYear(buf, start: startIdx, end: endIdx)
        }

        guard let civil = parsed,
              civil.year >= 1,
              civil.month >= 1,
              civil.month <= 12,
              civil.day >= 1,
              civil.day <= Self.daysInMonth(civil.month, year: civil.year) else {
            return nil
        }
        let days = Self.daysFromCivil(year: civil.year, month: civil.month, day: civil.day)
        return Date(timeIntervalSince1970: Double(days) * 86400.0)
    }

    private static func stripOptionalWeekday(_ buf: UnsafeBufferPointer<UInt8>) -> (Int, Int) {
        var s = 0
        let endCount = buf.count
        guard s < endCount else { return (0, 0) }
        var comma = -1
        var allLetters = true
        var i = s
        while i < endCount {
            let b = buf[i]
            if b == 0x2C {
                comma = i
                break
            }
            if !((b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)) {
                allLetters = false
                if b >= 0x80 {
                    break
                }
            }
            i += 1
        }
        if comma > s, allLetters {
            s = comma + 1
            while s < endCount, buf[s] == 0x20 || buf[s] == 0x09 {
                s += 1
            }
        }
        var end = endCount
        while end > s, buf[end - 1] == 0x20 || buf[end - 1] == 0x09 {
            end -= 1
        }
        return (s, end)
    }

    private static func parseISO(_ buf: UnsafeBufferPointer<UInt8>, start: Int) -> CivilDate? {
        guard let year = parseDigits(buf, start: start, count: 4),
              let month = parseDigits(buf, start: start + 5, count: 2),
              let day = parseDigits(buf, start: start + 8, count: 2) else {
            return nil
        }
        return CivilDate(year: year, month: month, day: day)
    }

    private static func parseDayMonthYear(_ buf: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> CivilDate? {
        guard let (day, next) = parse1or2Digits(buf, at: start, end: end) else { return nil }
        var pos = next
        guard pos < end, buf[pos] == 0x20 else { return nil }
        pos += 1
        guard pos + 4 < end, let month = Self.parseMonth3(buf, at: pos) else { return nil }
        pos += 3
        guard pos < end, buf[pos] == 0x20 else { return nil }
        pos += 1
        guard pos + 4 == end, let year = Self.parseDigits(buf, start: pos, count: 4) else { return nil }
        return CivilDate(year: year, month: month, day: day)
    }

    private static func parseMonthDayYear(_ buf: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> CivilDate? {
        guard end - start >= 10, let month = parseMonth3(buf, at: start) else { return nil }
        var pos = start + 3
        guard pos < end, buf[pos] == 0x20 else { return nil }
        pos += 1
        guard let (day, next) = Self.parse1or2Digits(buf, at: pos, end: end) else { return nil }
        pos = next
        guard pos + 6 == end, buf[pos] == 0x2C, buf[pos + 1] == 0x20 else { return nil }
        guard let year = Self.parseDigits(buf, start: pos + 2, count: 4) else { return nil }
        return CivilDate(year: year, month: month, day: day)
    }

    @inline(__always)
    private static func isDigit(_ b: UInt8) -> Bool {
        b >= 0x30 && b <= 0x39
    }

    @inline(__always)
    private static func parseDigits(_ buf: UnsafeBufferPointer<UInt8>, start: Int, count: Int) -> Int? {
        var val = 0
        for i in 0 ..< count {
            let b = buf[start + i]
            guard b >= 0x30, b <= 0x39 else { return nil }
            val = val * 10 + Int(b - 0x30)
        }
        return val
    }

    @inline(__always)
    private static func parse1or2Digits(_ buf: UnsafeBufferPointer<UInt8>, at start: Int, end: Int) -> (Int, Int)? {
        guard start < end, self.isDigit(buf[start]) else { return nil }
        let d0 = Int(buf[start] - 0x30)
        if start + 1 < end, Self.isDigit(buf[start + 1]) {
            return (d0 * 10 + Int(buf[start + 1] - 0x30), start + 2)
        }
        return (d0, start + 1)
    }

    @inline(__always)
    private static func parseMonth3(_ buf: UnsafeBufferPointer<UInt8>, at pos: Int) -> Int? {
        let first = Self.asciiLower(buf[pos])
        let second = Self.asciiLower(buf[pos + 1])
        let third = Self.asciiLower(buf[pos + 2])
        let packed = (UInt32(first) << 16) | (UInt32(second) << 8) | UInt32(third)
        switch packed {
        case 0x6A616E:
            return 1

        case 0x666562:
            return 2

        case 0x6D6172:
            return 3

        case 0x617072:
            return 4

        case 0x6D6179:
            return 5

        case 0x6A756E:
            return 6

        case 0x6A756C:
            return 7

        case 0x617567:
            return 8

        case 0x736570:
            return 9

        case 0x6F6374:
            return 10

        case 0x6E6F76:
            return 11

        case 0x646563:
            return 12

        default:
            return nil
        }
    }

    @inline(__always)
    private static func daysInMonth(_ month: Int, year: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12:
            31

        case 4, 6, 9, 11:
            30

        case 2:
            (year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)) ? 29 : 28

        default:
            0
        }
    }

    @inline(__always)
    private static func daysFromCivil(year: Int, month: Int, day: Int) -> Int64 {
        let y = Int64(year) - (month <= 2 ? 1 : 0)
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let month64 = Int64(month)
        let doy = (153 * (month64 + (month64 > 2 ? -3 : 9)) + 2) / 5 + Int64(day) - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    static func formatISO8601GMT(_ date: Date) -> String {
        let totalDays = Int64(date.timeIntervalSince1970 / 86400.0)
        let z = totalDays + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        var y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = Int(doy - (153 * mp + 2) / 5 + 1)
        let month = Int(mp + (mp < 10 ? 3 : -9))
        if month <= 2 {
            y += 1
        }
        return String(unsafeUninitializedCapacity: 20) { dst in
            let yi = Int(y)
            dst[0] = UInt8(48 + (yi / 1000) % 10)
            dst[1] = UInt8(48 + (yi / 100) % 10)
            dst[2] = UInt8(48 + (yi / 10) % 10)
            dst[3] = UInt8(48 + yi % 10)
            dst[4] = 0x2D
            dst[5] = UInt8(48 + month / 10)
            dst[6] = UInt8(48 + month % 10)
            dst[7] = 0x2D
            dst[8] = UInt8(48 + day / 10)
            dst[9] = UInt8(48 + day % 10)
            dst[10] = 0x54
            dst[11] = 0x30
            dst[12] = 0x30
            dst[13] = 0x3A
            dst[14] = 0x30
            dst[15] = 0x30
            dst[16] = 0x3A
            dst[17] = 0x30
            dst[18] = 0x30
            dst[19] = 0x5A
            return 20
        }
    }
}
