import Foundation

// MARK: - TrackRowFastSort

/// Fast, ordering-equivalent sorting and filtering helpers for `[TrackRow]`.
///
/// ## Why this exists
///
/// `Array.sort(using: [KeyPathComparator<TrackRow>])` has two large costs on
/// 10,000+ track libraries:
/// 1. For `.localizedStandard` string columns, every comparison (~2*N*log2(N))
///    bridges strings into ICU collation through dynamic `SortComparator`
///    dispatch (~250 ms for 10,000 rows).
/// 2. Every swap moves an entire ~350-byte `TrackRow` struct instead of a
///    4-byte row index.
///
/// This module eliminates both costs using:
/// - **Schwartzian index sorting**: sorts compact keys + `UInt32` indices
///   (8-24 bytes) and permutes `[TrackRow]` once in `O(N)`.
/// - **Unique-string rank compression** for multi-column string keys (e.g.
///   artist -> album -> trackNumber): calls collation on `K` unique strings
///   rather than `N` rows (`K << N`), then compares `UInt32` ranks in 1 cycle.
/// - **Locale-verified ASCII fast comparator + 8-byte prefix key**: compares
///   pure printable ASCII spans directly on UTF-8 bytes with an exact rank
///   table derived from `Locale.current` (verified against sentinel digraph
///   and numeric-run pairs), falling back to `String.localizedStandardCompare`
///   whenever non-ASCII or control bytes are encountered.
/// - **Zero-allocation ASCII filter scan**: avoids per-row `.lowercased()`
///   heap allocations when filtering ASCII titles.
@MainActor
enum TrackRowFastSort {
    // MARK: - Locale ASCII collation table

    struct LocaleASCIITable: Sendable {
        let localeIdentifier: String
        let isValid: Bool
        /// Rank of each printable ASCII byte `0x20...0x7E` in `localizedStandardCompare` order.
        let charRank: [UInt8]
        /// Case-folded rank: uppercase `A-Z` maps to `charRank[lower]`.
        let baseRank: [UInt8]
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
        let chars = (0x20...0x7E).map { String(UnicodeScalar($0)!) }
        let sorted = chars.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        var charRank = [UInt8](repeating: 0xFE, count: 128)
        for (rank, ch) in sorted.enumerated() {
            if let byte = ch.utf8.first, byte < 128 {
                charRank[Int(byte)] = UInt8(rank)
            }
        }
        var baseRank = [UInt8](repeating: 0xFE, count: 128)
        for b in 0..<128 {
            let lower = (b >= 0x41 && b <= 0x5A) ? (b + 0x20) : b
            baseRank[b] = charRank[lower]
        }
        let candidate = LocaleASCIITable(
            localeIdentifier: localeIdentifier,
            isValid: true,
            charRank: charRank,
            baseRank: baseRank
        )
        // Guard against locales with digraph contractions (e.g. Spanish "ch"/"ll",
        // Danish/Norwegian "aa") or different numeric/case tie-break rules.
        // Note: digit runs > 18 chars intentionally defer to CoreFoundation in `compareASCIISafe`.
        let sentinels: [(String, String)] = [
            ("ch", "cz"), ("ll", "m"), ("aa", "z"), ("dz", "e"),
            ("a", "A"), ("aA", "Aa"), ("ab", "aB"),
            ("0", "00"), ("02", "2"), ("002a", "02a"), ("002a", "02b"),
            ("a02", "A2"), ("A02", "a2"), ("a0", "a00"),
            ("Track 2", "Track 10"), ("Track 02", "Track 2"),
            ("a-b", "a b"), ("a_b", "a-b"), ("a.b", "a-b"),
            ("99999999999999999", "100000000000000000"),
        ]
        var ok = true
        for (lhs, rhs) in sentinels {
            guard let fast = Self.compareASCIISafe(lhs, rhs, table: candidate),
                  fast == lhs.localizedStandardCompare(rhs)
            else {
                ok = false
                break
            }
        }
        // Also verify non-numeric localizedCompare matches the same ASCII table.
        if ok {
            let lcSentinels: [(String, String)] = [
                ("ch", "cz"), ("ll", "m"), ("aa", "z"),
                ("a", "A"), ("aA", "Aa"), ("ab", "aB"),
                ("Track 2", "Track 10"), ("a-b", "a b"), ("a_b", "a-b"), ("a.b", "a-b"),
            ]
            for (lhs, rhs) in lcSentinels {
                guard let fast = Self.compareLocalizedASCIISafe(lhs, rhs, table: candidate),
                      fast == lhs.localizedCompare(rhs)
                else {
                    ok = false
                    break
                }
            }
        }
        return LocaleASCIITable(
            localeIdentifier: localeIdentifier,
            isValid: ok,
            charRank: charRank,
            baseRank: baseRank
        )
    }

    // MARK: - String comparison

    /// Compares two strings identically to `localizedCompare` (non-numeric),
    /// using the locale-verified ASCII UTF-8 fast path whenever safe.
    static func compareLocalized(_ a: String, _ b: String, table: LocaleASCIITable) -> ComparisonResult {
        guard table.isValid else {
            return a.localizedCompare(b)
        }
        if let fast = Self.compareLocalizedASCIISafe(a, b, table: table) {
            return fast
        }
        return a.localizedCompare(b)
    }

    @inline(__always)
    private static func compareLocalizedASCIISafePtrs(
        _ a: String,
        _ b: String,
        baseRank: UnsafePointer<UInt8>,
        charRank: UnsafePointer<UInt8>
    ) -> ComparisonResult? {
        let result: ComparisonResult?? = a.utf8.withContiguousStorageIfAvailable { (ab) -> ComparisonResult? in
            let inner: ComparisonResult?? = b.utf8.withContiguousStorageIfAvailable { (bb) -> ComparisonResult? in
                let an = ab.count
                let bn = bb.count
                let aBase = ab.baseAddress!
                let bBase = bb.baseAddress!
                let lim = min(an, bn)
                var tieBreak = 0
                for i in 0..<lim {
                    let ca = aBase[i]
                    let cb = bBase[i]
                    if ca == cb {
                        continue
                    }
                    if ca < 0x20 || ca >= 0x7F || cb < 0x20 || cb >= 0x7F {
                        return nil
                    }
                    let ra = baseRank[Int(ca)]
                    let rb = baseRank[Int(cb)]
                    if ra != rb {
                        if (i + 1 < an && (aBase[i + 1] < 0x20 || aBase[i + 1] >= 0x7F))
                            || (i + 1 < bn && (bBase[i + 1] < 0x20 || bBase[i + 1] >= 0x7F))
                        {
                            return nil
                        }
                        if i > 0 && aBase[i - 1] >= 0x80 {
                            return nil
                        }
                        return ra < rb ? .orderedAscending : .orderedDescending
                    }
                    if tieBreak == 0 && ca != cb {
                        tieBreak = charRank[Int(ca)] < charRank[Int(cb)] ? -1 : 1
                    }
                }
                if lim < an && (aBase[lim] < 0x20 || aBase[lim] >= 0x7F) { return nil }
                if lim < bn && (bBase[lim] < 0x20 || bBase[lim] >= 0x7F) { return nil }
                if an != bn { return an < bn ? .orderedAscending : .orderedDescending }
                if tieBreak != 0 { return tieBreak < 0 ? .orderedAscending : .orderedDescending }
                return .orderedSame
            }
            return inner ?? nil
        }
        return result ?? nil
    }

    @inline(__always)
    private static func compareLocalizedASCIISafe(
        _ a: String,
        _ b: String,
        table: LocaleASCIITable
    ) -> ComparisonResult? {
        table.baseRank.withUnsafeBufferPointer { baseRank in
            table.charRank.withUnsafeBufferPointer { charRank in
                Self.compareLocalizedASCIISafePtrs(
                    a,
                    b,
                    baseRank: baseRank.baseAddress!,
                    charRank: charRank.baseAddress!
                )
            }
        }
    }

    /// Returns index order sorting `strings` identically to `localizedCompare`.
    static func sortedIndicesLocalized(_ strings: [String]) -> ContiguousArray<Int> {
        let n = strings.count
        var indices = ContiguousArray<Int>(0..<n)
        guard n > 1 else { return indices }
        let table = Self.currentASCIITable()
        guard table.isValid else {
            indices.sort { strings[$0].localizedCompare(strings[$1]) == .orderedAscending }
            return indices
        }
        var prefixes = ContiguousArray<UInt64>()
        prefixes.reserveCapacity(n)
        table.baseRank.withUnsafeBufferPointer { baseRank in
            table.charRank.withUnsafeBufferPointer { charRank in
                let br = baseRank.baseAddress!
                let cr = charRank.baseAddress!
                for s in strings {
                    prefixes.append(Self.safePrefixKey(s, baseRank: baseRank, allowDigits: true))
                }
                prefixes.withUnsafeBufferPointer { pBuf in
                    strings.withUnsafeBufferPointer { sBuf in
                        indices.sort { lhs, rhs in
                            if let decided = Self.comparePrefixKeys(pBuf[lhs], pBuf[rhs]) {
                                return decided == .orderedAscending
                            }
                            let a = sBuf[lhs], b = sBuf[rhs]
                            let cmp = Self.compareLocalizedASCIISafePtrs(a, b, baseRank: br, charRank: cr)
                                ?? a.localizedCompare(b)
                            return cmp == .orderedAscending
                        }
                    }
                }
            }
        }
        return indices
    }

    /// Compares two strings identically to `localizedStandardCompare`, using the
    /// locale-verified ASCII UTF-8 fast path whenever safe.
    static func compareLocalizedStandard(_ a: String, _ b: String, table: LocaleASCIITable) -> ComparisonResult {
        guard table.isValid else {
            return a.localizedStandardCompare(b)
        }
        let fast = Self.compareASCIISafe(a, b, table: table)
        if let fast {
            return fast
        }
        return a.localizedStandardCompare(b)
    }

    /// Returns `nil` if non-ASCII or control bytes prevent a guaranteed exact
    /// ASCII decision, instructing the caller to fall back to ICU.
    @inline(__always)
    private static func compareASCIISafePtrs(
        _ a: String,
        _ b: String,
        baseRank: UnsafePointer<UInt8>,
        charRank: UnsafePointer<UInt8>
    ) -> ComparisonResult? {
        let result: ComparisonResult?? = a.utf8.withContiguousStorageIfAvailable { (ab) -> ComparisonResult? in
            let inner: ComparisonResult?? = b.utf8.withContiguousStorageIfAvailable { (bb) -> ComparisonResult? in
                let an = ab.count
                let bn = bb.count
                let aBase = ab.baseAddress!
                let bBase = bb.baseAddress!
                var i = 0
                var j = 0
                var tieBreak = 0
                while i < an && j < bn {
                    let ca = aBase[i]
                    let cb = bBase[j]
                    // Fast skip for identical bytes (including shared non-ASCII prefixes
                    // like "Café " in "Café 123" vs "Café 456", provided we aren't inside
                    // a digit run and don't leave a dangling combining mark).
                    if ca == cb && !(ca >= 0x30 && ca <= 0x39) {
                        if ca < 0x20 || ca >= 0x7F {
                            // Only skip identical UTF-8 multi-byte sequence when safe.
                            i += 1
                            j += 1
                            continue
                        }
                        if ca >= 0x41 && ca <= 0x5A {
                            // Exact same uppercase byte -> no case tiebreak change.
                            i += 1
                            j += 1
                            continue
                        }
                        i += 1
                        j += 1
                        continue
                    }
                    if ca < 0x20 || ca >= 0x7F || cb < 0x20 || cb >= 0x7F {
                        return nil
                    }
                    if ca >= 0x30 && ca <= 0x39 && cb >= 0x30 && cb <= 0x39 {
                        let i0 = i
                        let j0 = j
                        while i < an && aBase[i] == 0x30 { i += 1 }
                        while j < bn && bBase[j] == 0x30 { j += 1 }
                        let iSig = i
                        let jSig = j
                        while i < an && aBase[i] >= 0x30 && aBase[i] <= 0x39 { i += 1 }
                        while j < bn && bBase[j] >= 0x30 && bBase[j] <= 0x39 { j += 1 }
                        if (i < an && (aBase[i] < 0x20 || aBase[i] >= 0x7F))
                            || (j < bn && (bBase[j] < 0x20 || bBase[j] >= 0x7F))
                        {
                            return nil
                        }
                        let lenA = i - iSig
                        let lenB = j - jSig
                        // CoreFoundation's numeric comparator wraps/caps very long digit runs
                        // (e.g. 18446744073709551616 == 2^64 sorts before 1). Defer to ICU.
                        if lenA > 18 || lenB > 18 || (i - i0) > 18 || (j - j0) > 18 {
                            return nil
                        }
                        if lenA != lenB {
                            return lenA < lenB ? .orderedAscending : .orderedDescending
                        }
                        for k in 0..<lenA {
                            let da = aBase[iSig + k]
                            let db = bBase[jSig + k]
                            if da != db {
                                return da < db ? .orderedAscending : .orderedDescending
                            }
                        }
                        if tieBreak == 0 {
                            let rawA = i - i0
                            let rawB = j - j0
                            if rawA != rawB {
                                tieBreak = rawA < rawB ? -1 : 1
                            }
                        }
                        continue
                    }
                    // If we skipped identical non-ASCII bytes earlier, ensure the differing
                    // byte isn't preceded by a digit (safe because we stopped before digits)
                    // and isn't followed by a combining mark / non-ASCII byte.
                    let ra = baseRank[Int(ca)]
                    let rb = baseRank[Int(cb)]
                    if ra != rb {
                        if (i + 1 < an && (aBase[i + 1] < 0x20 || aBase[i + 1] >= 0x7F))
                            || (j + 1 < bn && (bBase[j + 1] < 0x20 || bBase[j + 1] >= 0x7F))
                        {
                            return nil
                        }
                        // Also bail out if the differing ASCII byte immediately follows a
                        // non-ASCII byte (could be a combining sequence / digraph tail).
                        if i > 0 && aBase[i - 1] >= 0x80 {
                            return nil
                        }
                        return ra < rb ? .orderedAscending : .orderedDescending
                    }
                    if tieBreak == 0 && ca != cb {
                        tieBreak = charRank[Int(ca)] < charRank[Int(cb)] ? -1 : 1
                    }
                    i += 1
                    j += 1
                }
                if i < an && (aBase[i] < 0x20 || aBase[i] >= 0x7F) { return nil }
                if j < bn && (bBase[j] < 0x20 || bBase[j] >= 0x7F) { return nil }
                if i != an || j != bn {
                    return i == an ? .orderedAscending : .orderedDescending
                }
                if tieBreak != 0 {
                    return tieBreak < 0 ? .orderedAscending : .orderedDescending
                }
                return .orderedSame
            }
            return inner ?? nil
        }
        return result ?? nil
    }

    @inline(__always)
    private static func compareASCIISafe(
        _ a: String,
        _ b: String,
        table: LocaleASCIITable
    ) -> ComparisonResult? {
        table.baseRank.withUnsafeBufferPointer { baseRank in
            table.charRank.withUnsafeBufferPointer { charRank in
                Self.compareASCIISafePtrs(
                    a,
                    b,
                    baseRank: baseRank.baseAddress!,
                    charRank: charRank.baseAddress!
                )
            }
        }
    }

    /// Encodes up to 8 printable non-digit ASCII bytes as `(baseRank + 1)` in
    /// big-endian order, with `0x00` for end-of-string and `0xFF` for sentinel
    /// (digit / non-ASCII / control / byte preceding non-ASCII).
    ///
    /// Property: if `keyA` and `keyB` first differ at byte `k`, and neither
    /// `byte(keyA, k)` nor `byte(keyB, k)` is `0xFF`, then `keyA < keyB` implies
    /// `a.localizedStandardCompare(b) == .orderedAscending` with 100% certainty.
    @inline(__always)
    private static func safePrefixKey(
        _ s: String,
        baseRank: UnsafeBufferPointer<UInt8>,
        allowDigits: Bool = false
    ) -> UInt64 {
        s.utf8.withContiguousStorageIfAvailable { buf in
            let n = buf.count
            guard n > 0 else { return 0 }
            let p = buf.baseAddress!
            var key: UInt64 = 0
            var shift = 56
            let limit = min(n, 8)
            var i = 0
            while i < limit {
                let c = p[i]
                if c < 0x20 || c >= 0x7F || (!allowDigits && c >= 0x30 && c <= 0x39) {
                    key |= UInt64(0xFF) << shift
                    return key
                }
                if i + 1 < n {
                    let next = p[i + 1]
                    if next < 0x20 || next >= 0x7F {
                        key |= UInt64(0xFF) << shift
                        return key
                    }
                }
                // `baseRank[c]` is in 0..<95, so `+ 1` is in 1...95 (never 0x00 or 0xFF).
                key |= UInt64(baseRank[Int(c)] &+ 1) << shift
                shift -= 8
                i += 1
            }
            return key
        } ?? 0xFF00_0000_0000_0000
    }

    /// Returns `.orderedAscending` / `.orderedDescending` when two `safePrefixKey`
    /// values unambiguously determine order before any `0xFF` sentinel byte;
    /// otherwise returns `nil`.
    @inline(__always)
    private static func comparePrefixKeys(_ ka: UInt64, _ kb: UInt64) -> ComparisonResult? {
        let diff = ka ^ kb
        guard diff != 0 else { return nil }
        // Index of the highest differing byte (0 = MSB, 7 = LSB).
        let byteIdx = diff.leadingZeroBitCount >> 3
        let shift = (7 - byteIdx) << 3
        let ba = UInt8((ka >> shift) & 0xFF)
        let bb = UInt8((kb >> shift) & 0xFF)
        if ba == 0xFF || bb == 0xFF {
            return nil
        }
        return ba < bb ? .orderedAscending : .orderedDescending
    }

    /// Compares two strings for `localizedCompare` (used by DuplicateReviewViewModel),
    /// delegating to `localizedStandardCompare` only when needed. Note: `localizedCompare`
    /// is NOT numeric and is case-sensitive on ties, so we use `localizedCompare` directly
    /// with a simple non-digit printable ASCII guard only if verified.
    static func sortStringsLocalizedStandard(_ strings: inout [String], table: LocaleASCIITable) {
        guard strings.count > 1 else { return }
        guard table.isValid else {
            strings.sort { $0.localizedStandardCompare($1) == .orderedAscending }
            return
        }
        let n = strings.count
        var indices = ContiguousArray<UInt32>(0..<UInt32(n))
        var prefixes = ContiguousArray<UInt64>()
        prefixes.reserveCapacity(n)
        table.baseRank.withUnsafeBufferPointer { baseRank in
            table.charRank.withUnsafeBufferPointer { charRank in
                let br = baseRank.baseAddress!
                let cr = charRank.baseAddress!
                for i in 0..<n {
                    prefixes.append(Self.safePrefixKey(strings[i], baseRank: baseRank))
                }
                prefixes.withUnsafeBufferPointer { pBuf in
                    strings.withUnsafeBufferPointer { sBuf in
                        indices.sort { lhs, rhs in
                            let li = Int(lhs), ri = Int(rhs)
                            if let decided = Self.comparePrefixKeys(pBuf[li], pBuf[ri]) {
                                return decided == .orderedAscending
                            }
                            let a = sBuf[li], b = sBuf[ri]
                            let cmp = Self.compareASCIISafePtrs(a, b, baseRank: br, charRank: cr)
                                ?? a.localizedStandardCompare(b)
                            return cmp == .orderedAscending
                        }
                    }
                }
            }
        }
        var out: [String] = []
        out.reserveCapacity(n)
        for idx in indices {
            out.append(strings[Int(idx)])
        }
        strings = out
    }

    // MARK: - Comparator decoding

    private enum ColumnSpec {
        case title
        case artistName
        case albumName
        case yearText
        case genre
        case fileFormat
        case composer
        case key
        case musicBrainzRecordingID
        case year
        case trackNumber
        case trackTotal
        case discNumber
        case discTotal
        case playCount
        case rating
        case bitrate
        case sampleRate
        case shuffleSortKey
        case lovedSortKey
        case bitDepth
        case channelCount
        case isLossless
        case skipCount
        case databaseID
        case addedAt
        case lastPlayedAt
        case fileSize
        case fileMtime
        case duration
        case bpm
    }

    private struct ResolvedSpec {
        let column: ColumnSpec
        let ascending: Bool
    }

    private static let allMatchers: [(column: ColumnSpec, make: (SortOrder) -> KeyPathComparator<TrackRow>)] = [
        (.title, { KeyPathComparator(\TrackRow.title, comparator: .localizedStandard, order: $0) }),
        (.artistName, { KeyPathComparator(\TrackRow.artistName, comparator: .localizedStandard, order: $0) }),
        (.albumName, { KeyPathComparator(\TrackRow.albumName, comparator: .localizedStandard, order: $0) }),
        (.yearText, { KeyPathComparator(\TrackRow.yearText, comparator: .localizedStandard, order: $0) }),
        (.genre, { KeyPathComparator(\TrackRow.genre, comparator: .localizedStandard, order: $0) }),
        (.fileFormat, { KeyPathComparator(\TrackRow.fileFormat, comparator: .localizedStandard, order: $0) }),
        (.composer, { KeyPathComparator(\TrackRow.composer, comparator: .localizedStandard, order: $0) }),
        (.key, { KeyPathComparator(\TrackRow.key, comparator: .localizedStandard, order: $0) }),
        (.musicBrainzRecordingID, { KeyPathComparator(\TrackRow.musicBrainzRecordingID, comparator: .localizedStandard, order: $0) }),
        (.trackNumber, { KeyPathComparator(\TrackRow.trackNumber, order: $0) }),
        (.trackTotal, { KeyPathComparator(\TrackRow.trackTotal, order: $0) }),
        (.discNumber, { KeyPathComparator(\TrackRow.discNumber, order: $0) }),
        (.discTotal, { KeyPathComparator(\TrackRow.discTotal, order: $0) }),
        (.year, { KeyPathComparator(\TrackRow.year, order: $0) }),
        (.playCount, { KeyPathComparator(\TrackRow.playCount, order: $0) }),
        (.rating, { KeyPathComparator(\TrackRow.rating, order: $0) }),
        (.bitrate, { KeyPathComparator(\TrackRow.bitrate, order: $0) }),
        (.sampleRate, { KeyPathComparator(\TrackRow.sampleRate, order: $0) }),
        (.shuffleSortKey, { KeyPathComparator(\TrackRow.shuffleSortKey, order: $0) }),
        (.lovedSortKey, { KeyPathComparator(\TrackRow.lovedSortKey, order: $0) }),
        (.bitDepth, { KeyPathComparator(\TrackRow.bitDepth, order: $0) }),
        (.channelCount, { KeyPathComparator(\TrackRow.channelCount, order: $0) }),
        (.isLossless, { KeyPathComparator(\TrackRow.isLossless, order: $0) }),
        (.skipCount, { KeyPathComparator(\TrackRow.skipCount, order: $0) }),
        (.databaseID, { KeyPathComparator(\TrackRow.databaseID, order: $0) }),
        (.addedAt, { KeyPathComparator(\TrackRow.addedAt, order: $0) }),
        (.lastPlayedAt, { KeyPathComparator(\TrackRow.lastPlayedAt, order: $0) }),
        (.fileSize, { KeyPathComparator(\TrackRow.fileSize, order: $0) }),
        (.fileMtime, { KeyPathComparator(\TrackRow.fileMtime, order: $0) }),
        (.duration, { KeyPathComparator(\TrackRow.duration, order: $0) }),
        (.bpm, { KeyPathComparator(\TrackRow.bpm, order: $0) }),
    ]

    private static func resolve(_ comparators: [KeyPathComparator<TrackRow>]) -> [ResolvedSpec]? {
        var specs: [ResolvedSpec] = []
        specs.reserveCapacity(comparators.count)
        for comp in comparators {
            let ord = comp.order
            guard let match = Self.allMatchers.first(where: { comp == $0.make(ord) }) else {
                return nil
            }
            specs.append(ResolvedSpec(column: match.column, ascending: ord == .forward))
        }
        return specs
    }

    // MARK: - Column key extraction

    private enum ColumnKeyBuffer {
        case rankedString(ContiguousArray<UInt32>)
        case rawString(ContiguousArray<String>, ContiguousArray<UInt64>)
        case int(ContiguousArray<Int>)
        case int64(ContiguousArray<Int64>)
        case double(ContiguousArray<Double>)
    }

    private static func buildStringRanks(
        _ rows: [TrackRow],
        extract: (TrackRow) -> String,
        table: LocaleASCIITable
    ) -> ColumnKeyBuffer {
        let n = rows.count
        var uniqueMap: [String: UInt32] = [:]
        uniqueMap.reserveCapacity(min(n, 1024))
        var uniqueList: [String] = []
        var rowToUnique = ContiguousArray<UInt32>()
        rowToUnique.reserveCapacity(n)
        // Only rank-compress if cardinality stays reasonable (<= max(64, n / 2));
        // otherwise skip dictionary overhead and use prefix-keyed raw strings.
        let maxUnique = max(64, n / 2)
        for row in rows {
            let s = extract(row)
            if let existing = uniqueMap[s] {
                rowToUnique.append(existing)
            } else {
                if uniqueList.count >= maxUnique {
                    return Self.buildRawStringBuffer(rows, extract: extract, table: table)
                }
                let idx = UInt32(uniqueList.count)
                uniqueMap[s] = idx
                uniqueList.append(s)
                rowToUnique.append(idx)
            }
        }
        // Sort unique strings and compute each unique ID's sorted rank.
        let k = uniqueList.count
        var orderIdx = ContiguousArray<UInt32>(0..<UInt32(k))
        if table.isValid {
            var prefixes = ContiguousArray<UInt64>()
            prefixes.reserveCapacity(k)
            table.baseRank.withUnsafeBufferPointer { baseRank in
                for s in uniqueList {
                    prefixes.append(Self.safePrefixKey(s, baseRank: baseRank))
                }
            }
            orderIdx.sort { lhs, rhs in
                if let decided = Self.comparePrefixKeys(prefixes[Int(lhs)], prefixes[Int(rhs)]) {
                    return decided == .orderedAscending
                }
                return Self.compareLocalizedStandard(uniqueList[Int(lhs)], uniqueList[Int(rhs)], table: table) == .orderedAscending
            }
        } else {
            orderIdx.sort {
                uniqueList[Int($0)].localizedStandardCompare(uniqueList[Int($1)]) == .orderedAscending
            }
        }
        var rankOfUnique = ContiguousArray<UInt32>(repeating: 0, count: k)
        for sortedRank in 0..<k {
            rankOfUnique[Int(orderIdx[sortedRank])] = UInt32(sortedRank)
        }
        for i in 0..<n {
            rowToUnique[i] = rankOfUnique[Int(rowToUnique[i])]
        }
        return .rankedString(rowToUnique)
    }

    private static func buildRawStringBuffer(
        _ rows: [TrackRow],
        extract: (TrackRow) -> String,
        table: LocaleASCIITable
    ) -> ColumnKeyBuffer {
        let n = rows.count
        var strs = ContiguousArray<String>()
        strs.reserveCapacity(n)
        var prefixes = ContiguousArray<UInt64>()
        prefixes.reserveCapacity(n)
        table.baseRank.withUnsafeBufferPointer { baseRank in
            for row in rows {
                let s = extract(row)
                strs.append(s)
                prefixes.append(table.isValid ? Self.safePrefixKey(s, baseRank: baseRank) : 0xFF00_0000_0000_0000)
            }
        }
        return .rawString(strs, prefixes)
    }

    private static func stringExtractor(for column: ColumnSpec) -> ((TrackRow) -> String)? {
        switch column {
        case .title: { $0.title }
        case .artistName: { $0.artistName }
        case .albumName: { $0.albumName }
        case .yearText: { $0.yearText }
        case .genre: { $0.genre }
        case .fileFormat: { $0.fileFormat }
        case .composer: { $0.composer }
        case .key: { $0.key }
        case .musicBrainzRecordingID: { $0.musicBrainzRecordingID }
        default: nil
        }
    }

    private static func intExtractor(for column: ColumnSpec) -> ((TrackRow) -> Int)? {
        switch column {
        case .trackNumber: { $0.trackNumber }
        case .trackTotal: { $0.trackTotal }
        case .discNumber: { $0.discNumber }
        case .discTotal: { $0.discTotal }
        case .year: { $0.year }
        case .playCount: { $0.playCount }
        case .rating: { $0.rating }
        case .bitrate: { $0.bitrate }
        case .sampleRate: { $0.sampleRate }
        case .shuffleSortKey: { $0.shuffleSortKey }
        case .lovedSortKey: { $0.lovedSortKey }
        case .bitDepth: { $0.bitDepth }
        case .channelCount: { $0.channelCount }
        case .isLossless: { $0.isLossless }
        case .skipCount: { $0.skipCount }
        default: nil
        }
    }

    private static func int64Extractor(for column: ColumnSpec) -> ((TrackRow) -> Int64)? {
        switch column {
        case .databaseID: { $0.databaseID }
        case .addedAt: { $0.addedAt }
        case .lastPlayedAt: { $0.lastPlayedAt }
        case .fileSize: { $0.fileSize }
        case .fileMtime: { $0.fileMtime }
        default: nil
        }
    }

    private static func doubleExtractor(for column: ColumnSpec) -> ((TrackRow) -> Double)? {
        switch column {
        case .duration: { $0.duration }
        case .bpm: { $0.bpm }
        default: nil
        }
    }

    // MARK: - Sorting

    /// Sorts `rows` in place with exact ordering parity to `rows.sort(using: comparators)`.
    static func sortRows(_ rows: inout [TrackRow], using comparators: [KeyPathComparator<TrackRow>]) {
        guard rows.count > 1, !comparators.isEmpty else { return }
        guard let specs = Self.resolve(comparators) else {
            rows.sort(using: comparators)
            return
        }
        let n = rows.count
        let table = Self.currentASCIITable()

        // Fast path 1: single numeric column.
        if specs.count == 1 {
            let spec = specs[0]
            let asc = spec.ascending
            if let ext = Self.intExtractor(for: spec.column) {
                var keys = ContiguousArray<(v: Int, idx: UInt32)>()
                keys.reserveCapacity(n)
                rows.withUnsafeBufferPointer { buf in
                    for i in 0..<n { keys.append((ext(buf[i]), UInt32(i))) }
                }
                if asc {
                    keys.sort { $0.v < $1.v }
                } else {
                    keys.sort { $0.v > $1.v }
                }
                var out: [TrackRow] = []
                out.reserveCapacity(n)
                for entry in keys { out.append(rows[Int(entry.idx)]) }
                rows = out
                return
            }
            if let ext = Self.int64Extractor(for: spec.column) {
                var keys = ContiguousArray<(v: Int64, idx: UInt32)>()
                keys.reserveCapacity(n)
                rows.withUnsafeBufferPointer { buf in
                    for i in 0..<n { keys.append((ext(buf[i]), UInt32(i))) }
                }
                if asc {
                    keys.sort { $0.v < $1.v }
                } else {
                    keys.sort { $0.v > $1.v }
                }
                var out: [TrackRow] = []
                out.reserveCapacity(n)
                for entry in keys { out.append(rows[Int(entry.idx)]) }
                rows = out
                return
            }
            if let ext = Self.doubleExtractor(for: spec.column) {
                var keys = ContiguousArray<(v: Double, idx: UInt32)>()
                keys.reserveCapacity(n)
                rows.withUnsafeBufferPointer { buf in
                    for i in 0..<n { keys.append((ext(buf[i]), UInt32(i))) }
                }
                if asc {
                    keys.sort { $0.v < $1.v }
                } else {
                    keys.sort { $0.v > $1.v }
                }
                var out: [TrackRow] = []
                out.reserveCapacity(n)
                for entry in keys { out.append(rows[Int(entry.idx)]) }
                rows = out
                return
            }
            if let ext = Self.stringExtractor(for: spec.column) {
                // Skip rank-compression dictionary on high-cardinality columns like title.
                let buf: ColumnKeyBuffer
                if (spec.column == .title || spec.column == .musicBrainzRecordingID) && n >= 256 {
                    buf = Self.buildRawStringBuffer(rows, extract: ext, table: table)
                } else {
                    buf = Self.buildStringRanks(rows, extract: ext, table: table)
                }
                var indices = ContiguousArray<UInt32>(0..<UInt32(n))
                switch buf {
                case let .rankedString(ranks):
                    if asc {
                        indices.sort { ranks[Int($0)] < ranks[Int($1)] }
                    } else {
                        indices.sort { ranks[Int($0)] > ranks[Int($1)] }
                    }
                case let .rawString(strs, prefixes):
                    if table.isValid {
                        table.baseRank.withUnsafeBufferPointer { baseRank in
                            table.charRank.withUnsafeBufferPointer { charRank in
                                let br = baseRank.baseAddress!
                                let cr = charRank.baseAddress!
                                prefixes.withUnsafeBufferPointer { pBuf in
                                    strs.withUnsafeBufferPointer { sBuf in
                                        if asc {
                                            indices.sort { lhs, rhs in
                                                let li = Int(lhs), ri = Int(rhs)
                                                if let decided = Self.comparePrefixKeys(pBuf[li], pBuf[ri]) {
                                                    return decided == .orderedAscending
                                                }
                                                let a = sBuf[li], b = sBuf[ri]
                                                let cmp = Self.compareASCIISafePtrs(a, b, baseRank: br, charRank: cr)
                                                    ?? a.localizedStandardCompare(b)
                                                return cmp == .orderedAscending
                                            }
                                        } else {
                                            indices.sort { lhs, rhs in
                                                let li = Int(lhs), ri = Int(rhs)
                                                if let decided = Self.comparePrefixKeys(pBuf[li], pBuf[ri]) {
                                                    return decided == .orderedDescending
                                                }
                                                let a = sBuf[li], b = sBuf[ri]
                                                let cmp = Self.compareASCIISafePtrs(a, b, baseRank: br, charRank: cr)
                                                    ?? a.localizedStandardCompare(b)
                                                return cmp == .orderedDescending
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    } else if asc {
                        indices.sort { strs[Int($0)].localizedStandardCompare(strs[Int($1)]) == .orderedAscending }
                    } else {
                        indices.sort { strs[Int($0)].localizedStandardCompare(strs[Int($1)]) == .orderedDescending }
                    }
                default:
                    break
                }
                Self.permute(&rows, indices: indices)
                return
            }
        }

        // Fast path 2: default 3-column (string, string, int) packed Schwartzian sort.
        if specs.count == 3,
           let ext0 = Self.stringExtractor(for: specs[0].column),
           let ext1 = Self.stringExtractor(for: specs[1].column),
           let ext2 = Self.intExtractor(for: specs[2].column),
           case let .rankedString(r0) = Self.buildStringRanks(rows, extract: ext0, table: table),
           case let .rankedString(r1) = Self.buildStringRanks(rows, extract: ext1, table: table)
        {
            let asc0 = specs[0].ascending
            let asc1 = specs[1].ascending
            let asc2 = specs[2].ascending
            var keys = ContiguousArray<(k0: UInt32, k1: UInt32, k2: Int, idx: UInt32)>()
            keys.reserveCapacity(n)
            for i in 0..<n {
                keys.append((r0[i], r1[i], ext2(rows[i]), UInt32(i)))
            }
            if asc0 && asc1 && asc2 {
                keys.sort { a, b in
                    if a.k0 != b.k0 { return a.k0 < b.k0 }
                    if a.k1 != b.k1 { return a.k1 < b.k1 }
                    return a.k2 < b.k2
                }
            } else {
                keys.sort { a, b in
                    if a.k0 != b.k0 { return asc0 ? (a.k0 < b.k0) : (a.k0 > b.k0) }
                    if a.k1 != b.k1 { return asc1 ? (a.k1 < b.k1) : (a.k1 > b.k1) }
                    return asc2 ? (a.k2 < b.k2) : (a.k2 > b.k2)
                }
            }
            var out: [TrackRow] = []
            out.reserveCapacity(n)
            for entry in keys {
                out.append(rows[Int(entry.idx)])
            }
            rows = out
            return
        }

        // General multi-column fast path (any 2..5 supported columns).
        var buffers: [ColumnKeyBuffer] = []
        buffers.reserveCapacity(specs.count)
        for spec in specs {
            if let ext = Self.stringExtractor(for: spec.column) {
                buffers.append(Self.buildStringRanks(rows, extract: ext, table: table))
            } else if let ext = Self.intExtractor(for: spec.column) {
                var arr = ContiguousArray<Int>()
                arr.reserveCapacity(n)
                for row in rows { arr.append(ext(row)) }
                buffers.append(.int(arr))
            } else if let ext = Self.int64Extractor(for: spec.column) {
                var arr = ContiguousArray<Int64>()
                arr.reserveCapacity(n)
                for row in rows { arr.append(ext(row)) }
                buffers.append(.int64(arr))
            } else if let ext = Self.doubleExtractor(for: spec.column) {
                var arr = ContiguousArray<Double>()
                arr.reserveCapacity(n)
                for row in rows { arr.append(ext(row)) }
                buffers.append(.double(arr))
            }
        }
        var indices = ContiguousArray<UInt32>(0..<UInt32(n))
        let ascFlags = specs.map(\.ascending)
        indices.sort { lhs, rhs in
            let li = Int(lhs), ri = Int(rhs)
            for col in 0..<buffers.count {
                let asc = ascFlags[col]
                switch buffers[col] {
                case let .rankedString(r):
                    let a = r[li], b = r[ri]
                    if a != b { return asc ? (a < b) : (a > b) }
                case let .rawString(s, p):
                    if let decided = Self.comparePrefixKeys(p[li], p[ri]) {
                        return asc ? (decided == .orderedAscending) : (decided == .orderedDescending)
                    }
                    let cmp = Self.compareLocalizedStandard(s[li], s[ri], table: table)
                    if cmp != .orderedSame {
                        return asc ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
                    }
                case let .int(v):
                    let a = v[li], b = v[ri]
                    if a != b { return asc ? (a < b) : (a > b) }
                case let .int64(v):
                    let a = v[li], b = v[ri]
                    if a != b { return asc ? (a < b) : (a > b) }
                case let .double(v):
                    let a = v[li], b = v[ri]
                    if a != b { return asc ? (a < b) : (a > b) }
                }
            }
            return false
        }
        Self.permute(&rows, indices: indices)
    }

    @inline(__always)
    private static func permute(_ rows: inout [TrackRow], indices: ContiguousArray<UInt32>) {
        var out: [TrackRow] = []
        out.reserveCapacity(rows.count)
        for idx in indices {
            out.append(rows[Int(idx)])
        }
        rows = out
    }

    @inline(__always)
    private static func permute(_ rows: inout [TrackRow], order: [UInt32]) {
        var out: [TrackRow] = []
        out.reserveCapacity(rows.count)
        for idx in order {
            out.append(rows[Int(idx)])
        }
        rows = out
    }

    // MARK: - Filtering

    /// Filters `rows` to those whose `title` contains `query` (case-insensitive),
    /// matching `row.title.lowercased().contains(query.lowercased())` with a
    /// zero-allocation single-pass UTF-8 ASCII fast path.
    static func filterRows(_ rows: [TrackRow], matching query: String) -> [TrackRow] {
        guard !query.isEmpty, !rows.isEmpty else { return rows }
        var needleBytes: [UInt8] = []
        var queryIsASCII = true
        for b in query.utf8 {
            if b >= 0x80 {
                queryIsASCII = false
                break
            }
            needleBytes.append((b >= 0x41 && b <= 0x5A) ? (b | 0x20) : b)
        }
        guard queryIsASCII else {
            let lowered = query.lowercased()
            return rows.filter { $0.title.lowercased().contains(lowered) }
        }
        var loweredFallback: String?
        let needleCount = needleBytes.count
        var matchIndices = ContiguousArray<Int>()
        matchIndices.reserveCapacity(rows.count / 4)
        needleBytes.withUnsafeBufferPointer { needle in
            let nBase = needle.baseAddress!
            let first = nBase[0]
            rows.withUnsafeBufferPointer { rBuf in
                let rCount = rBuf.count
                for rIdx in 0..<rCount {
                    let title = rBuf[rIdx].title
                    let matched: Bool?? = title.utf8.withContiguousStorageIfAvailable { (hay) -> Bool? in
                        let hCount = hay.count
                        guard hCount >= needleCount else { return false }
                        let hBase = hay.baseAddress!
                        let lastStart = hCount - needleCount
                        if needleCount == 1 {
                            for idx in 0..<hCount {
                                let c = hBase[idx]
                                if c >= 0x80 { return nil }
                                let lc = (c >= 0x41 && c <= 0x5A) ? (c | 0x20) : c
                                if lc == first { return true }
                            }
                            return false
                        }
                        var i = 0
                        while i <= lastStart {
                            let c = hBase[i]
                            if c >= 0x80 { return nil }
                            let lc = (c >= 0x41 && c <= 0x5A) ? (c | 0x20) : c
                            if lc == first {
                                var ok = true
                                var j = 1
                                while j < needleCount {
                                    let hc = hBase[i + j]
                                    if hc >= 0x80 { return nil }
                                    let lhc = (hc >= 0x41 && hc <= 0x5A) ? (hc | 0x20) : hc
                                    if lhc != nBase[j] {
                                        ok = false
                                        break
                                    }
                                    j += 1
                                }
                                if ok { return true }
                            }
                            i += 1
                        }
                        // Check remaining trailing bytes for non-ASCII only if we didn't match.
                        var k = lastStart + 1
                        while k < hCount {
                            if hBase[k] >= 0x80 { return nil }
                            k += 1
                        }
                        return false
                    }
                    if let matched = matched ?? nil {
                        if matched { matchIndices.append(rIdx) }
                    } else {
                        let lq = loweredFallback ?? query.lowercased()
                        loweredFallback = lq
                        if title.lowercased().contains(lq) {
                            matchIndices.append(rIdx)
                        }
                    }
                }
            }
        }
        if matchIndices.isEmpty { return [] }
        if matchIndices.count == rows.count { return rows }
        var result: [TrackRow] = []
        result.reserveCapacity(matchIndices.count)
        for idx in matchIndices {
            result.append(rows[idx])
        }
        return result
    }
}
