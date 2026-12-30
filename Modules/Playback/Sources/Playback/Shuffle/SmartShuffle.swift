import Foundation

// MARK: - SmartShuffle

/// A weighted shuffle that favours loved and highly-rated tracks, spaces out same-album
/// clusters, and never surfaces tracks marked `excludedFromShuffle`.
///
/// Weight formula (higher = more likely to appear earlier):
///   base   = 1.0
///   +0.2 per rating point (0–100 rating → 0–20 bonus)
///   +3.0 if loved
///   +0.5 per play-count (log-scaled to cap influence)
///   −2.0 if played in the last 24 hours
///   Minimum weight: 0.001 (ensures all non-excluded tracks can appear)
///
/// Algorithm (O(N) expected and word-RAM worst case):
/// 1. Filter excluded items and precompute each weight ONCE in O(N).
/// 2. Compute Efraimidis-Spirakis exponential race keys `k_i = -ln(U_i) / w_i`
///    (strictly positive finite `Double`). Sorting ascending produces the exact
///    Plackett-Luce weighted-sampling-without-replacement distribution.
/// 3. Sort `(keyBits, srcIndex)` pairs without moving `QueueItem` structs:
///    standard sort for small queues (`N <= 256`), and an L1-resident LSD radix
///    sort over order-preserving non-negative IEEE-754 `UInt64` bit patterns
///    (8-bit, 2 KB histogram for `256 < N <= 2048`; 11-bit, 16 KB histogram
///    for `N > 2048`).
/// 4. Run a single O(N) bounded-lookahead pass to separate adjacent same-album
///    tracks, then gather `QueueItem` values in final order.
///
/// Excluded tracks are stripped from the result entirely.
public struct SmartShuffle: ShuffleStrategy {
    public init() {}

    public func shuffled(_ items: [QueueItem], seed: UInt64) -> [QueueItem] {
        self.shuffled(items, seed: seed, now: Int64(Date().timeIntervalSince1970))
    }

    /// Deterministic overload with an explicit `now` timestamp (epoch seconds)
    /// for repeatable tests and benchmarks.
    func shuffled(_ items: [QueueItem], seed: UInt64, now: Int64) -> [QueueItem] {
        var eligibleIndices: [UInt32] = []
        eligibleIndices.reserveCapacity(items.count)
        for index in items.indices where !items[index].excludedFromShuffle {
            eligibleIndices.append(UInt32(index))
        }

        let count = eligibleIndices.count
        guard count > 0 else { return [] }
        guard count > 1 else { return [items[Int(eligibleIndices[0])]] }

        var rng = Xoshiro256StarStar(seed: seed)
        let daySeconds: Int64 = 86400
        // Scale top 53 bits + 1 into (0, 1] so `log(u)` is always finite and <= 0.
        let invScale = 1.0 / Double(1 << 53)

        var keysA = [UInt64](repeating: 0, count: count)
        var indicesA = [UInt32](repeating: 0, count: count)
        keysA.withUnsafeMutableBufferPointer { kp in
            indicesA.withUnsafeMutableBufferPointer { ip in
                guard let keyPtr = kp.baseAddress, let idxPtr = ip.baseAddress else { return }
                for i in 0 ..< count {
                    let srcIdx = eligibleIndices[i]
                    let weight = Self.weight(for: items[Int(srcIdx)], now: now, daySeconds: daySeconds)
                    let uniform = Double((rng.next() >> 11) &+ 1) * invScale
                    // -ln(u) / w >= 0.0; IEEE-754 non-negative Doubles preserve
                    // total numeric order under unsigned UInt64 bit comparison.
                    // Normalize -0.0 to +0.0 so its sign bit cannot move it last.
                    let rawKey = -log(uniform) / weight
                    let key = rawKey == 0 ? 0.0 : rawKey
                    keyPtr[i] = key.bitPattern
                    idxPtr[i] = srcIdx
                }
            }
        }

        if count <= 256 {
            var order = Array(0 ..< count)
            order.sort { keysA[$0] < keysA[$1] }
            var sortedIndices = [UInt32]()
            sortedIndices.reserveCapacity(count)
            for idx in order {
                sortedIndices.append(indicesA[idx])
            }
            Self.decluster(&sortedIndices, items: items)
            return Self.gather(sortedIndices, from: items)
        }

        // L1-resident LSD radix sort: 8-bit (2 KB) up to 2048 items, 11-bit (16 KB) above.
        let bits = count <= 2048 ? 8 : 11
        Self.radixSort(keys: &keysA, indices: &indicesA, count: count, bits: bits)
        Self.decluster(&indicesA, items: items)
        return Self.gather(indicesA, from: items)
    }

    // MARK: - Private helpers

    @inline(__always)
    private static func weight(for item: QueueItem, now: Int64, daySeconds: Int64) -> Double {
        var weight = 1.0 + Double(item.rating) * 0.2 // rating 0-100 -> +0..20
        if item.loved {
            weight += 3.0
        }
        weight += 0.5 * log(Double(item.playCount) + 1.0) // log-scaled play count
        if let lastPlayed = item.lastPlayedAt,
           now - lastPlayed < daySeconds {
            weight -= 2.0
        } // played today penalty
        return max(0.001, weight)
    }

    /// Stable LSD radix sort over non-negative IEEE-754 `Double` bit patterns.
    /// Skips any digit pass where all keys share the same bucket.
    private static func radixSort(keys: inout [UInt64], indices: inout [UInt32], count: Int, bits: Int) {
        let buckets = 1 << bits
        let mask = UInt64(buckets - 1)
        let passes = (64 + bits - 1) / bits

        var keysScratch = [UInt64](repeating: 0, count: count)
        var indicesScratch = [UInt32](repeating: 0, count: count)

        withUnsafeTemporaryAllocation(of: Int.self, capacity: buckets) { countBuf in
            keys.withUnsafeMutableBufferPointer { ka in
                keysScratch.withUnsafeMutableBufferPointer { kb in
                    indices.withUnsafeMutableBufferPointer { ia in
                        indicesScratch.withUnsafeMutableBufferPointer { ib in
                            guard let cPtr = countBuf.baseAddress,
                                  let kaBase = ka.baseAddress,
                                  let kbBase = kb.baseAddress,
                                  let iaBase = ia.baseAddress,
                                  let ibBase = ib.baseAddress else { return }

                            var srcK = kaBase
                            var dstK = kbBase
                            var srcI = iaBase
                            var dstI = ibBase

                            for pass in 0 ..< passes {
                                let didSwap = Self.runRadixPass(
                                    countBuf: countBuf,
                                    srcKeys: srcK,
                                    dstKeys: dstK,
                                    srcIndices: srcI,
                                    dstIndices: dstI,
                                    count: count,
                                    shift: pass * bits,
                                    buckets: buckets,
                                    mask: mask
                                )
                                if didSwap {
                                    swap(&srcK, &dstK)
                                    swap(&srcI, &dstI)
                                }
                            }

                            if srcI != iaBase {
                                iaBase.update(from: srcI, count: count)
                            }
                        }
                    }
                }
            }
        }
    }

    // swiftlint:disable:next function_parameter_count
    private static func runRadixPass(
        countBuf: UnsafeMutableBufferPointer<Int>,
        srcKeys: UnsafeMutablePointer<UInt64>,
        dstKeys: UnsafeMutablePointer<UInt64>,
        srcIndices: UnsafeMutablePointer<UInt32>,
        dstIndices: UnsafeMutablePointer<UInt32>,
        count: Int,
        shift: Int,
        buckets: Int,
        mask: UInt64
    ) -> Bool {
        guard let cPtr = countBuf.baseAddress else { return false }
        countBuf.initialize(repeating: 0)
        for i in 0 ..< count {
            cPtr[Int((srcKeys[i] >> shift) & mask)] &+= 1
        }
        var sum = 0
        for b in 0 ..< buckets {
            let bucketCount = cPtr[b]
            if bucketCount == count {
                return false
            }
            cPtr[b] = sum
            sum &+= bucketCount
        }
        for i in 0 ..< count {
            let key = srcKeys[i]
            let bucket = Int((key >> shift) & mask)
            let pos = cPtr[bucket]
            cPtr[bucket] = pos &+ 1
            dstKeys[pos] = key
            dstIndices[pos] = srcIndices[i]
        }
        return true
    }

    /// Single-pass O(N) album de-clustering with bounded lookahead.
    /// Separates adjacent tracks from the same album without risking O(N^2)
    /// degradation when a queue consists mostly of a single album.
    private static func decluster(_ order: inout [UInt32], items: [QueueItem]) {
        let count = order.count
        guard count > 2 else { return }
        let maxLookahead = 64
        for i in 1 ..< count {
            guard let prevAlbum = items[Int(order[i - 1])].albumID,
                  items[Int(order[i])].albumID == prevAlbum else { continue }
            let limit = min(count, i + 1 + maxLookahead)
            for j in (i + 1) ..< limit where items[Int(order[j])].albumID != prevAlbum {
                order.swapAt(i, j)
                break
            }
        }
    }

    private static func gather(_ order: [UInt32], from items: [QueueItem]) -> [QueueItem] {
        var result: [QueueItem] = []
        result.reserveCapacity(order.count)
        for idx in order {
            result.append(items[Int(idx)])
        }
        return result
    }
}
