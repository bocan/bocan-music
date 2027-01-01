import Foundation

// MARK: - HTMLEntities

/// Minimal, dependency-free HTML entity decoder: the named entities common in
/// podcast notes plus decimal/hex numeric references. Unknown entities are left
/// verbatim.
enum HTMLEntities {
    static func decode(_ string: String) -> String {
        guard string.utf8.contains(0x26 /* & */ ) else { return string }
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
            return String(bytes: UnsafeBufferPointer(start: base + start, count: end - start), encoding: .utf8) ?? ""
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
        return String(bytes: out, encoding: .utf8) ?? ""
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
            guard let value = Self.decodeNumericEntity(buf, start: bodyStart + 1, end: semi) else {
                return nil
            }
            return (value, semi + 1)
        }

        if let scalar = Self.namedEntity(buf, start: bodyStart, len: bodyLen) {
            return (scalar, semi + 1)
        }
        return nil
    }

    private static func decodeNumericEntity(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int
    ) -> UInt32? {
        guard start < end else { return nil }
        let isHex = buf[start] == 0x78 || buf[start] == 0x58
        let value = isHex
            ? Self.parseDigits(buf, start: start + 1, end: end, base: 16)
            : Self.parseDigits(buf, start: start, end: end, base: 10)
        guard let value, Unicode.Scalar(value) != nil else { return nil }
        return value
    }

    private static func parseDigits(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int,
        base: UInt32
    ) -> UInt32? {
        guard start < end else { return nil }
        var value: UInt32 = 0
        var pos = start
        while pos < end {
            guard let digit = Self.digitValue(buf[pos], isHex: base == 16) else {
                return nil
            }
            let (mul, mulOverflow) = value.multipliedReportingOverflow(by: base)
            let (add, addOverflow) = mul.addingReportingOverflow(digit)
            if mulOverflow || addOverflow {
                return nil
            }
            value = add
            pos += 1
        }
        return value
    }

    @inline(__always)
    private static func digitValue(_ byte: UInt8, isHex: Bool) -> UInt32? {
        if byte >= 0x30, byte <= 0x39 {
            return UInt32(byte - 0x30)
        }
        if isHex, byte >= 0x61, byte <= 0x66 {
            return UInt32(byte - 0x61 + 10)
        }
        if isHex, byte >= 0x41, byte <= 0x46 {
            return UInt32(byte - 0x41 + 10)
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
            self.namedEntityLen2(buf, start: start)

        case 3:
            self.namedEntityLen3(buf, start: start)

        case 4:
            self.namedEntityLen4(buf, start: start)

        case 5:
            self.namedEntityLen5(buf, start: start)

        case 6:
            self.namedEntityLen6(buf, start: start)

        default:
            nil
        }
    }

    private static func namedEntityLen2(_ buf: UnsafeBufferPointer<UInt8>, start: Int) -> UInt32? {
        guard buf[start + 1] == 0x74 else { return nil }
        if buf[start] == 0x6C {
            return 0x3C
        }
        if buf[start] == 0x67 {
            return 0x3E
        }
        return nil
    }

    private static func namedEntityLen3(_ buf: UnsafeBufferPointer<UInt8>, start: Int) -> UInt32? {
        if self.eq(buf, start, "amp") {
            return 0x26
        }
        if self.eq(buf, start, "reg") {
            return 0xAE
        }
        if self.eq(buf, start, "deg") {
            return 0xB0
        }
        return nil
    }

    private static func namedEntityLen4(_ buf: UnsafeBufferPointer<UInt8>, start: Int) -> UInt32? {
        if self.eq(buf, start, "quot") {
            return 0x22
        }
        if self.eq(buf, start, "apos") {
            return 0x27
        }
        if self.eq(buf, start, "nbsp") {
            return 0xA0
        }
        if self.eq(buf, start, "copy") {
            return 0xA9
        }
        if self.eq(buf, start, "bull") {
            return 0x2022
        }
        return nil
    }

    private static func namedEntityLen5(_ buf: UnsafeBufferPointer<UInt8>, start: Int) -> UInt32? {
        if self.eq(buf, start, "mdash") {
            return 0x2014
        }
        if self.eq(buf, start, "ndash") {
            return 0x2013
        }
        if self.eq(buf, start, "lsquo") {
            return 0x2018
        }
        if self.eq(buf, start, "rsquo") {
            return 0x2019
        }
        if self.eq(buf, start, "ldquo") {
            return 0x201C
        }
        if self.eq(buf, start, "rdquo") {
            return 0x201D
        }
        if self.eq(buf, start, "trade") {
            return 0x2122
        }
        return nil
    }

    private static func namedEntityLen6(_ buf: UnsafeBufferPointer<UInt8>, start: Int) -> UInt32? {
        if self.eq(buf, start, "hellip") {
            return 0x2026
        }
        if self.eq(buf, start, "middot") {
            return 0xB7
        }
        if self.eq(buf, start, "eacute") {
            return 0xE9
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
    static func appendUTF8(_ value: UInt32, to out: inout [UInt8]) {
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
