import Foundation
import Synchronization

/// 128-byte padding matching Apple Silicon's L1/L2 cache line size
/// (`hw.cachelinesize = 128` on arm64 Macs) to keep SPSC producer and consumer
/// atomics on separate cache lines and avoid false sharing.
private struct CacheLinePad {
    let p0: UInt64 = 0
    let p1: UInt64 = 0
    let p2: UInt64 = 0
    let p3: UInt64 = 0
    let p4: UInt64 = 0
    let p5: UInt64 = 0
    let p6: UInt64 = 0
    let p7: UInt64 = 0
    let p8: UInt64 = 0
    let p9: UInt64 = 0
    let p10: UInt64 = 0
    let p11: UInt64 = 0
    let p12: UInt64 = 0
    let p13: UInt64 = 0
    let p14: UInt64 = 0
    let p15: UInt64 = 0
}

/// A lock-free, single-producer / single-consumer ring buffer of `Float` samples.
///
/// Used by `FFmpegDecoder` to bridge the blocking C decode calls into the
/// async `read(into:)` interface without extra allocations per frame.
///
/// Thread-safety: safe for one writer and one reader operating concurrently.
/// `writeHead` and `readHead` use acquire/release `Synchronization.Atomic`
/// (`ldar`/`stlr` via ARMv8.3/9.2 `FEAT_LRCPC2`) separated by a 128-byte
/// cache-line pad, and bulk transfers copy in at most two contiguous `memcpy`
/// segments instead of an element-by-element masked loop.
public final class RingBuffer: @unchecked Sendable {
    // MARK: - Properties

    private let capacity: Int
    private let storage: UnsafeMutableBufferPointer<Float>
    private let padBeforeWrite = CacheLinePad()
    private let writeHead = Atomic<Int>(0)
    private let padBetweenHeads = CacheLinePad()
    private let readHead = Atomic<Int>(0)

    // MARK: - Computed properties

    /// Number of samples currently available to read.
    public var availableToRead: Int {
        let writeIdx = self.writeHead.load(ordering: .acquiring)
        let r = self.readHead.load(ordering: .acquiring)
        return (writeIdx - r + self.capacity) & (self.capacity - 1)
    }

    /// Number of additional samples that can be written.
    public var availableToWrite: Int {
        self.capacity - 1 - self.availableToRead
    }

    // MARK: - Init / deinit

    public init(capacity: Int) {
        // Round capacity up to the next power of two for fast modulo via bit-mask.
        var size = 1
        while size < capacity {
            size <<= 1
        }
        self.capacity = size
        self.storage = .allocate(capacity: size)
        self.storage.initialize(repeating: 0)
    }

    // swiftlint:disable:next type_contents_order
    deinit {
        storage.deallocate()
    }

    // MARK: - API

    /// Write `count` floats from `source`. Returns number actually written.
    @discardableResult
    public func write(_ source: UnsafeBufferPointer<Float>, count: Int) -> Int {
        let writeIdx = self.writeHead.load(ordering: .relaxed)
        let r = self.readHead.load(ordering: .acquiring)
        let mask = self.capacity - 1
        let used = (writeIdx - r + self.capacity) & mask
        let free = self.capacity - 1 - used
        let toWrite = min(count, free)
        guard toWrite > 0,
              let src = source.baseAddress,
              let dst = self.storage.baseAddress else { return 0 }

        let first = min(toWrite, self.capacity - writeIdx)
        dst.advanced(by: writeIdx).update(from: src, count: first)
        let second = toWrite - first
        if second > 0 {
            dst.update(from: src.advanced(by: first), count: second)
        }
        self.writeHead.store((writeIdx + toWrite) & mask, ordering: .releasing)
        return toWrite
    }

    /// Read `count` floats into `dest`. Returns number actually read.
    @discardableResult
    public func read(_ dest: UnsafeMutableBufferPointer<Float>, count: Int) -> Int {
        let r = self.readHead.load(ordering: .relaxed)
        let writeIdx = self.writeHead.load(ordering: .acquiring)
        let mask = self.capacity - 1
        let available = (writeIdx - r + self.capacity) & mask
        let toRead = min(count, available)
        guard toRead > 0,
              let src = self.storage.baseAddress,
              let dst = dest.baseAddress else { return 0 }

        let first = min(toRead, self.capacity - r)
        dst.update(from: src.advanced(by: r), count: first)
        let second = toRead - first
        if second > 0 {
            dst.advanced(by: first).update(from: src, count: second)
        }
        self.readHead.store((r + toRead) & mask, ordering: .releasing)
        return toRead
    }

    /// Remove all pending samples.
    public func clear() {
        let writeIdx = self.writeHead.load(ordering: .acquiring)
        self.readHead.store(writeIdx, ordering: .releasing)
    }
}
