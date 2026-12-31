import Foundation

// MARK: - String collation table & batch string sorting

extension TrackRowFastSort {
    static func sortedIndicesLocalized(_ strings: [String]) -> ContiguousArray<Int> {
        let count = strings.count
        var indices = ContiguousArray<Int>(0 ..< count)
        guard count > 1 else { return indices }
        let table = Self.currentASCIITable()
        guard table.isValid else {
            indices.sort { strings[$0].localizedCompare(strings[$1]) == .orderedAscending }
            return indices
        }
        var prefixes = ContiguousArray<UInt64>()
        prefixes.reserveCapacity(count)
        table.baseRank.withUnsafeBufferPointer { baseRank in
            table.charRank.withUnsafeBufferPointer { charRank in
                guard let brPtr = baseRank.baseAddress, let crPtr = charRank.baseAddress else { return }
                for str in strings {
                    prefixes.append(Self.safePrefixKey(str, baseRank: baseRank, allowDigits: true))
                }
                prefixes.withUnsafeBufferPointer { pBuf in
                    strings.withUnsafeBufferPointer { sBuf in
                        indices.sort { lhs, rhs in
                            if let decided = Self.comparePrefixKeys(pBuf[lhs], pBuf[rhs]) {
                                return decided == .orderedAscending
                            }
                            let strA = sBuf[lhs]
                            let strB = sBuf[rhs]
                            let cmp = Self.compareLocalizedASCIISafePtrs(strA, strB, baseRank: brPtr, charRank: crPtr)
                                ?? strA.localizedCompare(strB)
                            return cmp == .orderedAscending
                        }
                    }
                }
            }
        }
        return indices
    }

    static func sortStringsLocalizedStandard(_ strings: inout [String], table: LocaleASCIITable) {
        guard strings.count > 1 else { return }
        guard table.isValid else {
            strings.sort { $0.localizedStandardCompare($1) == .orderedAscending }
            return
        }
        let count = strings.count
        var indices = ContiguousArray<UInt32>(0 ..< UInt32(count))
        var prefixes = ContiguousArray<UInt64>()
        prefixes.reserveCapacity(count)
        table.baseRank.withUnsafeBufferPointer { baseRank in
            table.charRank.withUnsafeBufferPointer { charRank in
                guard let brPtr = baseRank.baseAddress, let crPtr = charRank.baseAddress else { return }
                for idx in 0 ..< count {
                    prefixes.append(Self.safePrefixKey(strings[idx], baseRank: baseRank))
                }
                prefixes.withUnsafeBufferPointer { pBuf in
                    strings.withUnsafeBufferPointer { sBuf in
                        indices.sort { lhs, rhs in
                            let li = Int(lhs)
                            let ri = Int(rhs)
                            if let decided = Self.comparePrefixKeys(pBuf[li], pBuf[ri]) {
                                return decided == .orderedAscending
                            }
                            let strA = sBuf[li]
                            let strB = sBuf[ri]
                            let cmp = Self.compareASCIISafePtrs(strA, strB, baseRank: brPtr, charRank: crPtr)
                                ?? strA.localizedStandardCompare(strB)
                            return cmp == .orderedAscending
                        }
                    }
                }
            }
        }
        var out: [String] = []
        out.reserveCapacity(count)
        for idx in indices {
            out.append(strings[Int(idx)])
        }
        strings = out
    }
}
