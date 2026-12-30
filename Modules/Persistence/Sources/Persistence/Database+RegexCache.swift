import Foundation
import Synchronization

// MARK: - REGEXP cache

struct ASCIIAlternations {
    let needles: [[UInt8]]
    let maskLo: UInt64 // bytes 0..63 (case-folded)
    let maskHi: UInt64 // bytes 64..127 (case-folded)
    let minLen: Int

    init(needles: [[UInt8]]) {
        self.needles = needles
        var lo: UInt64 = 0
        var hi: UInt64 = 0
        var minLen = Int.max
        for needle in needles {
            let first = needle[0]
            if first < 64 {
                lo |= 1 << UInt64(first)
            } else if first < 128 {
                hi |= 1 << UInt64(first - 64)
            }
            if needle.count < minLen {
                minLen = needle.count
            }
        }
        self.maskLo = lo
        self.maskHi = hi
        self.minLen = minLen
    }
}

struct RegexCacheEntry {
    let patternBytes: [UInt8]
    let regex: NSRegularExpression?
    let ascii: ASCIIAlternations?
    var stamp: UInt64
}

struct RegexCacheState: @unchecked Sendable {
    var entries: [String: RegexCacheEntry] = [:]
    var lastEntry: RegexCacheEntry?
    var clock: UInt64 = 0
}

/// Bounded per-connection cache for compiled `REGEXP` patterns.
///
/// Guarded with a `Mutex` so the instance is safe across queues; on the
/// hot path a single raw-byte MRU slot avoids both `String` allocation and
/// dictionary hashing.
final class RegexCache: Sendable {
    private let capacity: Int
    private let state: Mutex<RegexCacheState>

    init(capacity: Int) {
        self.capacity = max(1, capacity)
        var initial = RegexCacheState()
        initial.entries.reserveCapacity(self.capacity)
        self.state = Mutex(initial)
    }

    func matchesUTF8(
        patternPtr: UnsafePointer<UInt8>,
        patternLen: Int,
        valuePtr: UnsafePointer<UInt8>,
        valueLen: Int
    ) -> Bool {
        let entry = self.lookup(patternPtr: patternPtr, patternLen: patternLen)
        if let ascii = entry.ascii {
            let fast = Self.matchASCIIAlternations(ascii, ptr: valuePtr, len: valueLen)
            if fast >= 0 {
                return fast != 0
            }
        }
        guard let regex = entry.regex else {
            return false
        }
        let value = String(bytes: UnsafeBufferPointer(start: valuePtr, count: valueLen), encoding: .utf8) ?? ""
        let range = NSRange(location: 0, length: value.utf16.count)
        return regex.rangeOfFirstMatch(in: value, options: [], range: range).location != NSNotFound
    }

    private func lookup(patternPtr: UnsafePointer<UInt8>, patternLen: Int) -> RegexCacheEntry {
        self.state.withLock { st in
            if let last = st.lastEntry, last.patternBytes.count == patternLen {
                let same = last.patternBytes.withUnsafeBufferPointer { buf -> Bool in
                    guard let base = buf.baseAddress else { return patternLen == 0 }
                    return memcmp(base, patternPtr, patternLen) == 0
                }
                if same {
                    return last
                }
            }

            let patternBytes = Array(UnsafeBufferPointer(start: patternPtr, count: patternLen))
            let pattern = String(bytes: patternBytes, encoding: .utf8) ?? ""
            st.clock &+= 1
            if var hit = st.entries[pattern] {
                hit.stamp = st.clock
                st.entries[pattern] = hit
                st.lastEntry = hit
                return hit
            }

            let compiled: NSRegularExpression?
            do {
                compiled = try NSRegularExpression(pattern: pattern, options: .caseInsensitive)
            } catch {
                compiled = nil
            }
            let ascii = compiled == nil ? nil : Self.compileASCIIAlternations(patternBytes).map {
                ASCIIAlternations(needles: $0)
            }
            let entry = RegexCacheEntry(patternBytes: patternBytes, regex: compiled, ascii: ascii, stamp: st.clock)

            if st.entries.count >= self.capacity,
               let victim = st.entries.min(by: { $0.value.stamp < $1.value.stamp })?.key {
                st.entries.removeValue(forKey: victim)
            }
            st.entries[pattern] = entry
            st.lastEntry = entry
            return entry
        }
    }

    /// Compiles a pure printable-ASCII literal or `|`-alternation pattern
    /// (with optional leading `(?i)`) into lowercased UTF-8 needles.
    /// Returns `nil` for any pattern with regex metacharacters or non-ASCII bytes.
    private static func compileASCIIAlternations(_ patternBytes: [UInt8]) -> [[UInt8]]? {
        var start = 0
        if patternBytes.count >= 4,
           patternBytes[0] == 0x28, patternBytes[1] == 0x3F,
           patternBytes[2] == 0x69, patternBytes[3] == 0x29 {
            start = 4
        }
        guard start < patternBytes.count else { return nil }
        var needles: [[UInt8]] = []
        var current: [UInt8] = []
        for idx in start ..< patternBytes.count {
            let byte = patternBytes[idx]
            if byte == 0x7C { // '|'
                guard !current.isEmpty else { return nil }
                needles.append(current)
                current.removeAll(keepingCapacity: true)
                continue
            }
            guard byte >= 0x20, byte < 0x7F else { return nil }
            switch byte {
            case 0x2E, 0x5E, 0x24, 0x2A, 0x2B, 0x3F,
                 0x28, 0x29, 0x5B, 0x5D, 0x7B, 0x7D, 0x5C:
                return nil

            default:
                current.append(Self.asciiLower(byte))
            }
        }
        guard !current.isEmpty else { return nil }
        needles.append(current)
        return needles
    }

    /// Single-pass matcher returning `1` (match), `0` (no match), or `-1`
    /// (non-ASCII byte encountered; caller falls back to `NSRegularExpression`).
    private static func matchASCIIAlternations(
        _ ascii: ASCIIAlternations,
        ptr: UnsafePointer<UInt8>,
        len: Int
    ) -> Int {
        if len < ascii.minLen {
            for idx in 0 ..< len where ptr[idx] >= 0x80 {
                return -1
            }
            return 0
        }
        var idx = 0
        while idx < len {
            let raw = ptr[idx]
            if raw >= 0x80 {
                return -1
            }
            let lower = Self.asciiLower(raw)
            let candidate = lower < 64
                ? (ascii.maskLo & (1 << UInt64(lower))) != 0
                : (ascii.maskHi & (1 << UInt64(lower - 64))) != 0
            if candidate, (len - idx) >= ascii.minLen {
                let outcome = Self.matchNeedles(ascii.needles, firstByte: lower, ptr: ptr + idx, remaining: len - idx)
                if outcome != 0 {
                    return outcome
                }
            }
            idx += 1
        }
        return 0
    }

    private static func matchNeedles(
        _ needles: [[UInt8]],
        firstByte: UInt8,
        ptr: UnsafePointer<UInt8>,
        remaining: Int
    ) -> Int {
        for needle in needles where needle[0] == firstByte && remaining >= needle.count {
            var matched = true
            for offset in 1 ..< needle.count {
                let byte = ptr[offset]
                if byte >= 0x80 {
                    return -1
                }
                if Self.asciiLower(byte) != needle[offset] {
                    matched = false
                    break
                }
            }
            if matched {
                return 1
            }
        }
        return 0
    }

    @inline(__always)
    private static func asciiLower(_ byte: UInt8) -> UInt8 {
        (byte >= 0x41 && byte <= 0x5A) ? (byte | 0x20) : byte
    }
}
