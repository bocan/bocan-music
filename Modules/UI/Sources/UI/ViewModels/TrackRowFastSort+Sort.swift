import Foundation

// MARK: - Sorting & Filtering

extension TrackRowFastSort {
    private struct TripleKey {
        let k0: UInt32
        let k1: UInt32
        let k2: Int
        let idx: UInt32
    }

    /// Sorts `rows` in place with exact ordering parity to `rows.sort(using: comparators)`.
    static func sortRows(_ rows: inout [TrackRow], using comparators: [KeyPathComparator<TrackRow>]) {
        guard rows.count > 1, !comparators.isEmpty else { return }
        guard let specs = resolve(comparators) else {
            rows.sort(using: comparators)
            return
        }
        let table = Self.currentASCIITable()
        if specs.count == 1, Self.sortSingleColumn(&rows, spec: specs[0], table: table) {
            return
        }
        if specs.count == 3, Self.sortTriplePacked(&rows, specs: specs, table: table) {
            return
        }
        Self.sortMultiColumn(&rows, specs: specs, table: table)
    }

    private static func sortSingleColumn(
        _ rows: inout [TrackRow],
        spec: ResolvedSpec,
        table: LocaleASCIITable
    ) -> Bool {
        let asc = spec.ascending
        if let ext = Self.intExtractor(for: spec.column) {
            Self.sortNumericColumn(&rows, ascending: asc, extract: ext)
            return true
        }
        if let ext = Self.int64Extractor(for: spec.column) {
            Self.sortNumericColumn(&rows, ascending: asc, extract: ext)
            return true
        }
        if let ext = Self.doubleExtractor(for: spec.column) {
            Self.sortNumericColumn(&rows, ascending: asc, extract: ext)
            return true
        }
        if let ext = Self.stringExtractor(for: spec.column) {
            Self.sortSingleStringColumn(&rows, column: spec.column, ascending: asc, table: table, extract: ext)
            return true
        }
        return false
    }

    private static func sortNumericColumn<Value: Comparable>(
        _ rows: inout [TrackRow],
        ascending: Bool,
        extract: (TrackRow) -> Value
    ) {
        let count = rows.count
        var keys = ContiguousArray<(val: Value, idx: UInt32)>()
        keys.reserveCapacity(count)
        rows.withUnsafeBufferPointer { buf in
            for idx in 0 ..< count {
                keys.append((extract(buf[idx]), UInt32(idx)))
            }
        }
        if ascending {
            keys.sort { $0.val < $1.val }
        } else {
            keys.sort { $0.val > $1.val }
        }
        var out: [TrackRow] = []
        out.reserveCapacity(count)
        for entry in keys {
            out.append(rows[Int(entry.idx)])
        }
        rows = out
    }

    private static func sortSingleStringColumn(
        _ rows: inout [TrackRow],
        column: ColumnSpec,
        ascending: Bool,
        table: LocaleASCIITable,
        extract: (TrackRow) -> String
    ) {
        let count = rows.count
        let buf: ColumnKeyBuffer = if column == .title || column == .musicBrainzRecordingID, count >= 256 {
            Self.buildRawStringBuffer(rows, extract: extract, table: table)
        } else {
            Self.buildStringRanks(rows, extract: extract, table: table)
        }
        var indices = ContiguousArray<UInt32>(0 ..< UInt32(count))
        switch buf {
        case let .rankedString(ranks):
            indices.sort { ascending ? ranks[Int($0)] < ranks[Int($1)] : ranks[Int($0)] > ranks[Int($1)] }

        case let .rawString(strs, prefixes):
            Self.sortRawStringIndices(&indices, strs: strs, prefixes: prefixes, ascending: ascending, table: table)

        default:
            break
        }
        Self.permute(&rows, indices: indices)
    }

    private static func sortRawStringIndices(
        _ indices: inout ContiguousArray<UInt32>,
        strs: ContiguousArray<String>,
        prefixes: ContiguousArray<UInt64>,
        ascending: Bool,
        table: LocaleASCIITable
    ) {
        let wanted: ComparisonResult = ascending ? .orderedAscending : .orderedDescending
        guard table.isValid else {
            indices.sort { strs[Int($0)].localizedStandardCompare(strs[Int($1)]) == wanted }
            return
        }
        table.baseRank.withUnsafeBufferPointer { baseRank in
            table.charRank.withUnsafeBufferPointer { charRank in
                guard let brPtr = baseRank.baseAddress, let crPtr = charRank.baseAddress else { return }
                prefixes.withUnsafeBufferPointer { pBuf in
                    strs.withUnsafeBufferPointer { sBuf in
                        indices.sort { lhs, rhs in
                            let li = Int(lhs)
                            let ri = Int(rhs)
                            if let decided = Self.comparePrefixKeys(pBuf[li], pBuf[ri]) {
                                return decided == wanted
                            }
                            let strA = sBuf[li]
                            let strB = sBuf[ri]
                            let cmp = Self.compareASCIISafePtrs(strA, strB, baseRank: brPtr, charRank: crPtr)
                                ?? strA.localizedStandardCompare(strB)
                            return cmp == wanted
                        }
                    }
                }
            }
        }
    }

    private static func sortTriplePacked(
        _ rows: inout [TrackRow],
        specs: [ResolvedSpec],
        table: LocaleASCIITable
    ) -> Bool {
        guard let ext0 = stringExtractor(for: specs[0].column),
              let ext1 = stringExtractor(for: specs[1].column),
              let ext2 = intExtractor(for: specs[2].column),
              case let .rankedString(r0) = buildStringRanks(rows, extract: ext0, table: table),
              case let .rankedString(r1) = buildStringRanks(rows, extract: ext1, table: table) else {
            return false
        }
        let count = rows.count
        var keys = ContiguousArray<TripleKey>()
        keys.reserveCapacity(count)
        for idx in 0 ..< count {
            keys.append(TripleKey(k0: r0[idx], k1: r1[idx], k2: ext2(rows[idx]), idx: UInt32(idx)))
        }
        let asc0 = specs[0].ascending
        let asc1 = specs[1].ascending
        let asc2 = specs[2].ascending
        keys.sort { lhs, rhs in
            if lhs.k0 != rhs.k0 {
                return asc0 ? (lhs.k0 < rhs.k0) : (lhs.k0 > rhs.k0)
            }
            if lhs.k1 != rhs.k1 {
                return asc1 ? (lhs.k1 < rhs.k1) : (lhs.k1 > rhs.k1)
            }
            return asc2 ? (lhs.k2 < rhs.k2) : (lhs.k2 > rhs.k2)
        }
        var out: [TrackRow] = []
        out.reserveCapacity(count)
        for entry in keys {
            out.append(rows[Int(entry.idx)])
        }
        rows = out
        return true
    }

    private static func sortMultiColumn(
        _ rows: inout [TrackRow],
        specs: [ResolvedSpec],
        table: LocaleASCIITable
    ) {
        let count = rows.count
        let buffers = specs.compactMap { Self.buildColumnBuffer(rows, spec: $0, table: table) }
        var indices = ContiguousArray<UInt32>(0 ..< UInt32(count))
        let ascFlags = specs.map(\.ascending)
        indices.sort { lhs, rhs in
            Self.compareMultiColumn(
                li: Int(lhs),
                ri: Int(rhs),
                buffers: buffers,
                ascFlags: ascFlags,
                table: table
            )
        }
        Self.permute(&rows, indices: indices)
    }

    private static func buildColumnBuffer(
        _ rows: [TrackRow],
        spec: ResolvedSpec,
        table: LocaleASCIITable
    ) -> ColumnKeyBuffer? {
        if let ext = stringExtractor(for: spec.column) {
            return buildStringRanks(rows, extract: ext, table: table)
        }
        if let ext = Self.intExtractor(for: spec.column) {
            return .int(ContiguousArray(rows.map(ext)))
        }
        if let ext = Self.int64Extractor(for: spec.column) {
            return .int64(ContiguousArray(rows.map(ext)))
        }
        if let ext = Self.doubleExtractor(for: spec.column) {
            return .double(ContiguousArray(rows.map(ext)))
        }
        return nil
    }

    private static func compareMultiColumn(
        li: Int,
        ri: Int,
        buffers: [ColumnKeyBuffer],
        ascFlags: [Bool],
        table: LocaleASCIITable
    ) -> Bool {
        for col in buffers.indices {
            let asc = ascFlags[col]
            switch buffers[col] {
            case let .rankedString(ranks):
                let valA = ranks[li]
                let valB = ranks[ri]
                if valA != valB {
                    return asc ? (valA < valB) : (valA > valB)
                }

            case let .rawString(strs, prefixes):
                if let decided = Self.comparePrefixKeys(prefixes[li], prefixes[ri]) {
                    return asc ? (decided == .orderedAscending) : (decided == .orderedDescending)
                }
                let cmp = Self.compareLocalizedStandard(strs[li], strs[ri], table: table)
                if cmp != .orderedSame {
                    return asc ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
                }

            case let .int(vals):
                let valA = vals[li]
                let valB = vals[ri]
                if valA != valB {
                    return asc ? (valA < valB) : (valA > valB)
                }

            case let .int64(vals):
                let valA = vals[li]
                let valB = vals[ri]
                if valA != valB {
                    return asc ? (valA < valB) : (valA > valB)
                }

            case let .double(vals):
                let valA = vals[li]
                let valB = vals[ri]
                if valA != valB {
                    return asc ? (valA < valB) : (valA > valB)
                }
            }
        }
        return false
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

    // MARK: - Filtering

    static func filterRows(_ rows: [TrackRow], matching query: String) -> [TrackRow] {
        guard !query.isEmpty, !rows.isEmpty else { return rows }
        var needleBytes: [UInt8] = []
        for byte in query.utf8 {
            if byte >= 0x80 {
                let lowered = query.lowercased()
                return rows.filter { $0.title.lowercased().contains(lowered) }
            }
            needleBytes.append((byte >= 0x41 && byte <= 0x5A) ? (byte | 0x20) : byte)
        }
        let matchIndices = Self.collectMatchIndices(rows: rows, query: query, needleBytes: needleBytes)
        if matchIndices.isEmpty {
            return []
        }
        if matchIndices.count == rows.count {
            return rows
        }
        var result: [TrackRow] = []
        result.reserveCapacity(matchIndices.count)
        for idx in matchIndices {
            result.append(rows[idx])
        }
        return result
    }

    private static func collectMatchIndices(
        rows: [TrackRow],
        query: String,
        needleBytes: [UInt8]
    ) -> ContiguousArray<Int> {
        var loweredFallback: String?
        var matchIndices = ContiguousArray<Int>()
        matchIndices.reserveCapacity(rows.count / 4)
        needleBytes.withUnsafeBufferPointer { needle in
            guard let nBase = needle.baseAddress else { return }
            let nCount = needle.count
            for rIdx in rows.indices {
                let title = rows[rIdx].title
                if let matched = Self.matchASCIINeedle(in: title, needle: nBase, count: nCount) {
                    if matched {
                        matchIndices.append(rIdx)
                    }
                } else {
                    let lowered = loweredFallback ?? query.lowercased()
                    loweredFallback = lowered
                    if title.lowercased().contains(lowered) {
                        matchIndices.append(rIdx)
                    }
                }
            }
        }
        return matchIndices
    }

    @inline(__always)
    private static func matchASCIINeedle(
        in title: String,
        needle nBase: UnsafePointer<UInt8>,
        count needleCount: Int
    ) -> Bool? {
        let first = nBase[0]
        let outer: Bool?? = title.utf8.withContiguousStorageIfAvailable { hay -> Bool? in
            guard let hBase = hay.baseAddress else { return nil }
            let hCount = hay.count
            guard hCount >= needleCount else { return false }
            let lastStart = hCount - needleCount
            for idx in 0 ... lastStart {
                let byte = hBase[idx]
                if byte >= 0x80 {
                    return nil
                }
                let lower = (byte >= 0x41 && byte <= 0x5A) ? (byte | 0x20) : byte
                if lower == first, let found = Self.matchRemaining(hBase + idx, hCount: hCount, needle: nBase, count: needleCount) {
                    if found {
                        return true
                    }
                } else if lower == first {
                    return nil
                }
            }
            for tail in (lastStart + 1) ..< hCount where hBase[tail] >= 0x80 {
                return nil
            }
            return false
        }
        return outer.flatMap(\.self)
    }

    @inline(__always)
    private static func matchRemaining(
        _ hay: UnsafePointer<UInt8>,
        hCount _: Int,
        needle: UnsafePointer<UInt8>,
        count: Int
    ) -> Bool? {
        for offset in 1 ..< count {
            let hc = hay[offset]
            if hc >= 0x80 {
                return nil
            }
            let lhc = (hc >= 0x41 && hc <= 0x5A) ? (hc | 0x20) : hc
            if lhc != needle[offset] {
                return false
            }
        }
        return true
    }
}
