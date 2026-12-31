import Foundation

// MARK: - LibraryStatsRepository zero-allocation helpers

/// Kahan-Babuska-Neumaier summation matching SQLite's floating `SUM`/`AVG`
/// accumulator more closely than naive Swift `+=`.
struct SQLiteSum {
    private var sum = 0.0
    private var correction = 0.0

    mutating func add(_ value: Double) {
        let next = self.sum + value
        if abs(self.sum) >= abs(value) {
            self.correction += (self.sum - next) + value
        } else {
            self.correction += (value - next) + self.sum
        }
        self.sum = next
    }

    var value: Double {
        self.sum + self.correction
    }
}

/// Zero-allocation byte interner keyed by ASCII-lowercased UTF-8 bytes
/// (matching SQLite's `LOWER()`). Returns dense integer IDs `0..<count`.
struct ASCIILowerInterner {
    private struct Entry {
        var offset = 0
        var length = 0
        var hash: UInt64 = 0
        var id: Int = -1
    }

    private var arena: [UInt8] = []
    private var slots: [Entry]
    private var mask: Int
    private(set) var strings: [String] = []

    init(initialBuckets: Int = 64) {
        var cap = 16
        while cap < initialBuckets {
            cap <<= 1
        }
        self.slots = Array(repeating: Entry(), count: cap)
        self.mask = cap - 1
    }

    var count: Int {
        self.strings.count
    }

    @inline(__always)
    mutating func intern(_ raw: UnsafeBufferPointer<UInt8>) -> Int {
        let hash = LibraryStatsRepository.fnv1aASCIILower(raw)
        var idx = Int(truncatingIfNeeded: hash) & self.mask
        while true {
            let entry = self.slots[idx]
            if entry.id == -1 {
                break
            }
            if entry.hash == hash, entry.length == raw.count, self.matches(entry, raw) {
                return entry.id
            }
            idx = (idx &+ 1) & self.mask
        }
        let newID = self.strings.count
        let offset = self.arena.count
        self.arena.reserveCapacity(offset + raw.count)
        for byte in raw {
            self.arena.append((byte >= 65 && byte <= 90) ? (byte &+ 32) : byte)
        }
        let str = raw.isEmpty ? "" : (String(bytes: self.arena[offset ..< (offset + raw.count)], encoding: .utf8) ?? "")
        self.strings.append(str)
        self.slots[idx] = Entry(offset: offset, length: raw.count, hash: hash, id: newID)
        if self.strings.count * 2 >= self.slots.count {
            self.grow()
        }
        return newID
    }

    @inline(__always)
    private func matches(_ entry: Entry, _ raw: UnsafeBufferPointer<UInt8>) -> Bool {
        self.arena.withUnsafeBufferPointer { buf in
            for idx in 0 ..< entry.length {
                let byte = raw[idx]
                let lower = (byte >= 65 && byte <= 90) ? (byte &+ 32) : byte
                if buf[entry.offset &+ idx] != lower {
                    return false
                }
            }
            return true
        }
    }

    private mutating func grow() {
        let newCap = self.slots.count << 1
        let newMask = newCap - 1
        var newSlots = Array(repeating: Entry(), count: newCap)
        for entry in self.slots where entry.id != -1 {
            var idx = Int(truncatingIfNeeded: entry.hash) & newMask
            while newSlots[idx].id != -1 {
                idx = (idx &+ 1) & newMask
            }
            newSlots[idx] = entry
        }
        self.slots = newSlots
        self.mask = newMask
    }
}

/// Fast local-time calendar bucketer matching SQLite's
/// `strftime(..., ts, 'unixepoch', 'localtime')`.
struct LocalTimeBucketer {
    struct Components {
        let year: Int
        let month: Int
        let weekday: Int // 0 = Sun ... 6 = Sat
        let hour: Int
    }

    private var dayCache: [Int64: Int32] = [:]
    var lastDay = Int64.min
    var lastOffset: Int32 = 0
    private static let flatBaseDay: Int64 = 16436 // 2015-01-01
    private static let flatDayCount = 6210
    private var flatDays: [Int32]

    init() {
        tzset()
        self.flatDays = Array(repeating: Int32.min, count: Self.flatDayCount)
    }

    @inline(__always)
    mutating func decompose(_ epoch: Int64) -> Components? {
        guard epoch >= 0, epoch <= 4_102_444_800 else {
            return self.decomposeSlow(epoch)
        }
        let day = epoch / 86400
        guard let offset = self.cachedOffset(forDay: day) else {
            return self.decomposeSlow(epoch)
        }
        let localEpoch = epoch + Int64(offset)
        let localDay = Self.floorDiv(localEpoch, 86400)
        let secOfDay = localEpoch - localDay * 86400
        let weekday = Int(((localDay + 4) % 7 + 7) % 7)
        let hour = Int(secOfDay / 3600)
        let (year, month) = Self.civilYearMonth(fromDays: localDay)
        return Components(year: year, month: month, weekday: weekday, hour: hour)
    }

    private mutating func cachedOffset(forDay day: Int64) -> Int32? {
        if day == self.lastDay {
            return self.lastOffset
        }
        let flatIdx = Int(day - Self.flatBaseDay)
        let resolved: Int32?
        if flatIdx >= 0, flatIdx < Self.flatDayCount {
            let cached = self.flatDays[flatIdx]
            if cached == Int32.max {
                return nil
            }
            if cached != Int32.min {
                resolved = cached
            } else if let off = self.resolveDayOffset(day) {
                self.flatDays[flatIdx] = off
                resolved = off
            } else {
                self.flatDays[flatIdx] = Int32.max
                return nil
            }
        } else {
            resolved = self.sparseOffset(forDay: day)
        }
        if let resolved {
            self.lastDay = day
            self.lastOffset = resolved
        }
        return resolved
    }

    private mutating func sparseOffset(forDay day: Int64) -> Int32? {
        if let cached = self.dayCache[day] {
            return cached == Int32.max ? nil : cached
        }
        guard let off = self.resolveDayOffset(day) else {
            self.dayCache[day] = Int32.max
            return nil
        }
        self.dayCache[day] = off
        return off
    }

    private func resolveDayOffset(_ day: Int64) -> Int32? {
        var t0 = time_t(day * 86400)
        var t1 = time_t(day * 86400 + 86399)
        var tm0 = tm()
        var tm1 = tm()
        localtime_r(&t0, &tm0)
        localtime_r(&t1, &tm1)
        return tm0.tm_gmtoff == tm1.tm_gmtoff ? Int32(tm0.tm_gmtoff) : nil
    }

    @inline(__always)
    mutating func year(of epoch: Int64) -> Int? {
        self.decompose(epoch)?.year
    }

    private func decomposeSlow(_ epoch: Int64) -> Components? {
        var timestamp = time_t(epoch)
        var out = tm()
        guard localtime_r(&timestamp, &out) != nil else { return nil }
        let year = Int(out.tm_year) + 1900
        guard year >= 0, year <= 9999 else { return nil }
        return Components(
            year: year,
            month: Int(out.tm_mon) + 1,
            weekday: Int(out.tm_wday),
            hour: Int(out.tm_hour)
        )
    }

    @inline(__always)
    private static func floorDiv(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let quotient = lhs / rhs
        let remainder = lhs % rhs
        return (remainder != 0 && (remainder < 0) != (rhs < 0)) ? (quotient - 1) : quotient
    }

    /// Howard Hinnant's proleptic Gregorian civil_from_days algorithm.
    @inline(__always)
    private static func civilYearMonth(fromDays zInput: Int64) -> (Int, Int) {
        let zVal = zInput + 719_468
        let era = (zVal >= 0 ? zVal : zVal - 146_096) / 146_097
        let doe = zVal - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        let yVal = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let month = mp < 10 ? mp + 3 : mp - 9
        let year = yVal + (month <= 2 ? 1 : 0)
        return (Int(year), Int(month))
    }
}
