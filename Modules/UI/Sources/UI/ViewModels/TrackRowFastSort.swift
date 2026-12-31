import Foundation

// MARK: - TrackRowFastSort

/// Fast, ordering-equivalent sorting and filtering helpers for `[TrackRow]`.
///
/// Uses Schwartzian index sorting, unique-string rank compression, a
/// locale-verified ASCII UTF-8 fast comparator with 8-byte prefix keys, and
/// a zero-allocation ASCII filter scan.
@MainActor
enum TrackRowFastSort {
    struct LocaleASCIITable: Sendable {
        let localeIdentifier: String
        let isValid: Bool
        let charRank: [UInt8]
        let baseRank: [UInt8]
    }

    private struct ByteSpan {
        let base: UnsafePointer<UInt8>
        let count: Int
    }

    private struct RankTables {
        let baseRank: UnsafePointer<UInt8>
        let charRank: UnsafePointer<UInt8>
    }

    private struct NumericRunCursor {
        let lhs: ByteSpan
        let rhs: ByteSpan
        var idxA: Int
        var idxB: Int
        var tieBreak: Int
    }

    private enum NumericRunOutcome {
        case decided(ComparisonResult)
        case deferToICU
        case equal
    }

    private static var cachedTable: LocaleASCIITable?

    static func currentASCIITable() -> LocaleASCIITable {
        let id = Locale.current.identifier
        if let existing = Self.cachedTable, existing.localeIdentifier == id {
            return existing
        }
        let built = Self.buildASCIITable(localeIdentifier: id)
        Self.cachedTable = built
        return built
    }

    private static func buildASCIITable(localeIdentifier: String) -> LocaleASCIITable {
        let chars = (0x20 ... 0x7E).compactMap { UnicodeScalar($0).map(String.init) }
        let sorted = chars.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        var charRank = [UInt8](repeating: 0xFE, count: 128)
        for (rank, ch) in sorted.enumerated() {
            if let byte = ch.utf8.first, byte < 128 {
                charRank[Int(byte)] = UInt8(rank)
            }
        }
        var baseRank = [UInt8](repeating: 0xFE, count: 128)
        for byteVal in 0 ..< 128 {
            let lower = (byteVal >= 0x41 && byteVal <= 0x5A) ? (byteVal + 0x20) : byteVal
            baseRank[byteVal] = charRank[lower]
        }
        let candidate = LocaleASCIITable(
            localeIdentifier: localeIdentifier,
            isValid: true,
            charRank: charRank,
            baseRank: baseRank
        )
        let ok = Self.verifyASCIITable(candidate)
        return LocaleASCIITable(
            localeIdentifier: localeIdentifier,
            isValid: ok,
            charRank: charRank,
            baseRank: baseRank
        )
    }

    private static func verifyASCIITable(_ candidate: LocaleASCIITable) -> Bool {
        let sentinels: [(String, String)] = [
            ("ch", "cz"), ("ch", "hz"), ("ll", "m"), ("ll", "lz"),
            ("cs", "cz"), ("gy", "gz"), ("ly", "lz"), ("ny", "nz"),
            ("ty", "tz"), ("zs", "zz"), ("dz", "e"), ("aa", "z"),
            ("a", "A"), ("aA", "Aa"), ("ab", "aB"),
            ("0", "00"), ("02", "2"), ("002a", "02a"), ("002a", "02b"),
            ("a02", "A2"), ("A02", "a2"), ("a0", "a00"),
            ("Track 2", "Track 10"), ("Track 02", "Track 2"),
            ("a-b", "a b"), ("a_b", "a-b"), ("a.b", "a-b"),
            ("99999999999999999", "100000000000000000"),
        ]
        for (lhs, rhs) in sentinels {
            guard let fast = Self.compareASCIISafe(lhs, rhs, table: candidate),
                  fast == lhs.localizedStandardCompare(rhs) else { return false }
        }
        let lcSentinels: [(String, String)] = [
            ("ch", "cz"), ("ch", "hz"), ("ll", "m"), ("ll", "lz"),
            ("cs", "cz"), ("gy", "gz"), ("ly", "lz"), ("ny", "nz"),
            ("ty", "tz"), ("zs", "zz"), ("aa", "z"),
            ("a", "A"), ("aA", "Aa"), ("ab", "aB"),
            ("Track 2", "Track 10"), ("a-b", "a b"), ("a_b", "a-b"), ("a.b", "a-b"),
        ]
        for (lhs, rhs) in lcSentinels {
            guard let fast = Self.compareLocalizedASCIISafe(lhs, rhs, table: candidate),
                  fast == lhs.localizedCompare(rhs) else { return false }
        }
        return true
    }

    // MARK: - String comparison

    static func compareLocalized(_ lhs: String, _ rhs: String, table: LocaleASCIITable) -> ComparisonResult {
        guard table.isValid else { return lhs.localizedCompare(rhs) }
        return self.compareLocalizedASCIISafe(lhs, rhs, table: table) ?? lhs.localizedCompare(rhs)
    }

    static func compareLocalizedStandard(_ lhs: String, _ rhs: String, table: LocaleASCIITable) -> ComparisonResult {
        guard table.isValid else { return lhs.localizedStandardCompare(rhs) }
        return self.compareASCIISafe(lhs, rhs, table: table) ?? lhs.localizedStandardCompare(rhs)
    }

    @inline(__always)
    static func compareLocalizedASCIISafePtrs(
        _ lhs: String,
        _ rhs: String,
        baseRank: UnsafePointer<UInt8>,
        charRank: UnsafePointer<UInt8>
    ) -> ComparisonResult? {
        let ranks = RankTables(baseRank: baseRank, charRank: charRank)
        let outer: ComparisonResult?? = lhs.utf8.withContiguousStorageIfAvailable { lhsBuf -> ComparisonResult? in
            let inner: ComparisonResult?? = rhs.utf8.withContiguousStorageIfAvailable { rhsBuf -> ComparisonResult? in
                guard let aBase = lhsBuf.baseAddress, let bBase = rhsBuf.baseAddress else { return nil }
                return Self.compareLocalizedBytes(
                    lhs: ByteSpan(base: aBase, count: lhsBuf.count),
                    rhs: ByteSpan(base: bBase, count: rhsBuf.count),
                    ranks: ranks
                )
            }
            return inner.flatMap(\.self)
        }
        return outer.flatMap(\.self)
    }

    @inline(__always)
    private static func compareLocalizedBytes(
        lhs: ByteSpan,
        rhs: ByteSpan,
        ranks: RankTables
    ) -> ComparisonResult? {
        let lim = min(lhs.count, rhs.count)
        var tieBreak = 0
        for idx in 0 ..< lim {
            let ca = lhs.base[idx]
            let cb = rhs.base[idx]
            if ca == cb {
                continue
            }
            if Self.isNonPrintable(ca) || Self.isNonPrintable(cb) {
                return nil
            }
            if let decided = Self.compareRankedPair(
                lhs: lhs,
                rhs: rhs,
                idxA: idx,
                idxB: idx,
                ranks: ranks
            ) {
                return decided
            }
            if ranks.baseRank[Int(ca)] != ranks.baseRank[Int(cb)] {
                return nil
            }
            if tieBreak == 0 {
                tieBreak = ranks.charRank[Int(ca)] < ranks.charRank[Int(cb)] ? -1 : 1
            }
        }
        return Self.finalizeComparison(lhs: lhs, rhs: rhs, idxA: lim, idxB: lim, tieBreak: tieBreak)
    }

    @inline(__always)
    private static func compareRankedPair(
        lhs: ByteSpan,
        rhs: ByteSpan,
        idxA: Int,
        idxB: Int,
        ranks: RankTables
    ) -> ComparisonResult? {
        let ra = ranks.baseRank[Int(lhs.base[idxA])]
        let rb = ranks.baseRank[Int(rhs.base[idxB])]
        guard ra != rb else { return nil }
        if Self.hasUnsafeNeighbour(lhs.base, count: lhs.count, at: idxA)
            || Self.hasUnsafeNeighbour(rhs.base, count: rhs.count, at: idxB) {
            return nil
        }
        if idxA > 0, lhs.base[idxA - 1] >= 0x80 {
            return nil
        }
        return ra < rb ? .orderedAscending : .orderedDescending
    }

    @inline(__always)
    private static func finalizeComparison(
        lhs: ByteSpan,
        rhs: ByteSpan,
        idxA: Int,
        idxB: Int,
        tieBreak: Int
    ) -> ComparisonResult? {
        if idxA < lhs.count, self.isNonPrintable(lhs.base[idxA]) {
            return nil
        }
        if idxB < rhs.count, self.isNonPrintable(rhs.base[idxB]) {
            return nil
        }
        if idxA != lhs.count || idxB != rhs.count {
            return idxA == lhs.count ? .orderedAscending : .orderedDescending
        }
        if tieBreak != 0 {
            return tieBreak < 0 ? .orderedAscending : .orderedDescending
        }
        return .orderedSame
    }

    @inline(__always)
    private static func isNonPrintable(_ byte: UInt8) -> Bool {
        byte < 0x20 || byte >= 0x7F
    }

    @inline(__always)
    private static func hasUnsafeNeighbour(_ base: UnsafePointer<UInt8>, count: Int, at idx: Int) -> Bool {
        idx + 1 < count && self.isNonPrintable(base[idx + 1])
    }

    @inline(__always)
    private static func compareLocalizedASCIISafe(
        _ lhs: String,
        _ rhs: String,
        table: LocaleASCIITable
    ) -> ComparisonResult? {
        table.baseRank.withUnsafeBufferPointer { baseRank in
            table.charRank.withUnsafeBufferPointer { charRank in
                guard let brPtr = baseRank.baseAddress, let crPtr = charRank.baseAddress else { return nil }
                return Self.compareLocalizedASCIISafePtrs(lhs, rhs, baseRank: brPtr, charRank: crPtr)
            }
        }
    }

    @inline(__always)
    static func compareASCIISafePtrs(
        _ lhs: String,
        _ rhs: String,
        baseRank: UnsafePointer<UInt8>,
        charRank: UnsafePointer<UInt8>
    ) -> ComparisonResult? {
        let ranks = RankTables(baseRank: baseRank, charRank: charRank)
        let outer: ComparisonResult?? = lhs.utf8.withContiguousStorageIfAvailable { lhsBuf -> ComparisonResult? in
            let inner: ComparisonResult?? = rhs.utf8.withContiguousStorageIfAvailable { rhsBuf -> ComparisonResult? in
                guard let aBase = lhsBuf.baseAddress, let bBase = rhsBuf.baseAddress else { return nil }
                return Self.compareStandardBytes(
                    lhs: ByteSpan(base: aBase, count: lhsBuf.count),
                    rhs: ByteSpan(base: bBase, count: rhsBuf.count),
                    ranks: ranks
                )
            }
            return inner.flatMap(\.self)
        }
        return outer.flatMap(\.self)
    }

    @inline(__always)
    private static func compareStandardBytes(
        lhs: ByteSpan,
        rhs: ByteSpan,
        ranks: RankTables
    ) -> ComparisonResult? {
        var cursor = NumericRunCursor(lhs: lhs, rhs: rhs, idxA: 0, idxB: 0, tieBreak: 0)
        while cursor.idxA < lhs.count, cursor.idxB < rhs.count {
            let ca = lhs.base[cursor.idxA]
            let cb = rhs.base[cursor.idxB]
            if ca == cb, !(ca >= 0x30 && ca <= 0x39) {
                cursor.idxA += 1
                cursor.idxB += 1
                continue
            }
            if Self.isNonPrintable(ca) || Self.isNonPrintable(cb) {
                return nil
            }
            if ca >= 0x30, ca <= 0x39, cb >= 0x30, cb <= 0x39 {
                switch Self.compareNumericRun(&cursor) {
                case let .decided(result):
                    return result

                case .deferToICU:
                    return nil

                case .equal:
                    continue
                }
            }
            if let decided = Self.compareRankedPair(lhs: lhs, rhs: rhs, idxA: cursor.idxA, idxB: cursor.idxB, ranks: ranks) {
                return decided
            }
            if ranks.baseRank[Int(ca)] != ranks.baseRank[Int(cb)] {
                return nil
            }
            if cursor.tieBreak == 0, ca != cb {
                cursor.tieBreak = ranks.charRank[Int(ca)] < ranks.charRank[Int(cb)] ? -1 : 1
            }
            cursor.idxA += 1
            cursor.idxB += 1
        }
        return Self.finalizeComparison(lhs: lhs, rhs: rhs, idxA: cursor.idxA, idxB: cursor.idxB, tieBreak: cursor.tieBreak)
    }

    @inline(__always)
    private static func isASCIIDigit(_ byte: UInt8) -> Bool {
        byte >= 0x30 && byte <= 0x39
    }

    @inline(__always)
    private static func skipLeadingZeros(_ span: ByteSpan, from index: Int) -> Int {
        var idx = index
        while idx < span.count, span.base[idx] == 0x30 {
            idx += 1
        }
        return idx
    }

    @inline(__always)
    private static func skipDigits(_ span: ByteSpan, from index: Int) -> Int {
        var idx = index
        while idx < span.count, Self.isASCIIDigit(span.base[idx]) {
            idx += 1
        }
        return idx
    }

    @inline(__always)
    private static func compareNumericRun(_ cursor: inout NumericRunCursor) -> NumericRunOutcome {
        let startA = cursor.idxA
        let startB = cursor.idxB
        let sigA = Self.skipLeadingZeros(cursor.lhs, from: startA)
        let sigB = Self.skipLeadingZeros(cursor.rhs, from: startB)
        cursor.idxA = Self.skipDigits(cursor.lhs, from: sigA)
        cursor.idxB = Self.skipDigits(cursor.rhs, from: sigB)
        if (cursor.idxA < cursor.lhs.count && Self.isNonPrintable(cursor.lhs.base[cursor.idxA]))
            || (cursor.idxB < cursor.rhs.count && Self.isNonPrintable(cursor.rhs.base[cursor.idxB])) {
            return .deferToICU
        }
        let lenA = cursor.idxA - sigA
        let lenB = cursor.idxB - sigB
        if lenA > 18 || lenB > 18 || (cursor.idxA - startA) > 18 || (cursor.idxB - startB) > 18 {
            return .deferToICU
        }
        if lenA != lenB {
            return .decided(lenA < lenB ? .orderedAscending : .orderedDescending)
        }
        for offset in 0 ..< lenA {
            let da = cursor.lhs.base[sigA + offset]
            let db = cursor.rhs.base[sigB + offset]
            if da != db {
                return .decided(da < db ? .orderedAscending : .orderedDescending)
            }
        }
        if cursor.tieBreak == 0, cursor.idxA - startA != cursor.idxB - startB {
            cursor.tieBreak = (cursor.idxA - startA) < (cursor.idxB - startB) ? -1 : 1
        }
        return .equal
    }

    @inline(__always)
    private static func compareASCIISafe(
        _ lhs: String,
        _ rhs: String,
        table: LocaleASCIITable
    ) -> ComparisonResult? {
        table.baseRank.withUnsafeBufferPointer { baseRank in
            table.charRank.withUnsafeBufferPointer { charRank in
                guard let brPtr = baseRank.baseAddress, let crPtr = charRank.baseAddress else { return nil }
                return Self.compareASCIISafePtrs(lhs, rhs, baseRank: brPtr, charRank: crPtr)
            }
        }
    }

    @inline(__always)
    static func safePrefixKey(
        _ string: String,
        baseRank: UnsafeBufferPointer<UInt8>,
        allowDigits: Bool = false
    ) -> UInt64 {
        string.utf8.withContiguousStorageIfAvailable { buf -> UInt64 in
            let count = buf.count
            guard count > 0, let ptr = buf.baseAddress else { return count == 0 ? 0 : 0xFF00_0000_0000_0000 }
            var key: UInt64 = 0
            var shift = 56
            let limit = min(count, 8)
            var idx = 0
            while idx < limit {
                let byte = ptr[idx]
                if Self.isNonPrintable(byte) || (!allowDigits && Self.isASCIIDigit(byte)) {
                    return key | (UInt64(0xFF) << shift)
                }
                if idx + 1 < count, Self.isNonPrintable(ptr[idx + 1]) {
                    return key | (UInt64(0xFF) << shift)
                }
                key |= UInt64(baseRank[Int(byte)] &+ 1) << shift
                shift -= 8
                idx += 1
            }
            return key
        } ?? 0xFF00_0000_0000_0000
    }

    @inline(__always)
    static func comparePrefixKeys(_ ka: UInt64, _ kb: UInt64) -> ComparisonResult? {
        let diff = ka ^ kb
        guard diff != 0 else { return nil }
        let byteIdx = diff.leadingZeroBitCount >> 3
        let shift = (7 - byteIdx) << 3
        let ba = UInt8((ka >> shift) & 0xFF)
        let bb = UInt8((kb >> shift) & 0xFF)
        if ba == 0xFF || bb == 0xFF {
            return nil
        }
        return ba < bb ? .orderedAscending : .orderedDescending
    }
}
