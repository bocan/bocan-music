import Darwin
import Foundation
import Synchronization

/// Formatters for track metadata display.
public enum Formatters {
    // MARK: - Duration

    /// Formats a playback duration in seconds as `m:ss` or `h:mm:ss`.
    ///
    ///     Formatters.duration(183)   // "3:03"
    ///     Formatters.duration(3723)  // "1:02:03"
    public static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "-:--" }
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let s = total % 60

        if hours > 0 {
            let hDigits = Self.digitCount(hours)
            return String(unsafeUninitializedCapacity: hDigits + 6) { dst in
                var pos = Self.writeInt(hours, digits: hDigits, into: dst, at: 0)
                dst[pos] = 0x3A
                pos += 1 // :
                dst[pos] = UInt8(0x30 + minutes / 10)
                dst[pos + 1] = UInt8(0x30 + minutes % 10)
                pos += 2
                dst[pos] = 0x3A
                pos += 1 // :
                dst[pos] = UInt8(0x30 + s / 10)
                dst[pos + 1] = UInt8(0x30 + s % 10)
                pos += 2
                return pos
            }
        } else {
            let mDigits = Self.digitCount(minutes)
            return String(unsafeUninitializedCapacity: mDigits + 3) { dst in
                var pos = Self.writeInt(minutes, digits: mDigits, into: dst, at: 0)
                dst[pos] = 0x3A
                pos += 1 // :
                dst[pos] = UInt8(0x30 + s / 10)
                dst[pos + 1] = UInt8(0x30 + s % 10)
                pos += 2
                return pos
            }
        }
    }

    /// The width a transport time label needs to show `duration(_:)` output
    /// for content up to `longest` seconds, at caption size.
    ///
    ///     Formatters.timeLabelWidth(longest: 331)   // 36, fits "5:31"
    ///     Formatters.timeLabelWidth(longest: 3723)  // 48, fits "1:02:03"
    ///
    /// The labels either side of the scrubber are fixed-width, so the slider
    /// does not shift as the clock ticks. A slot sized for `m:ss` is too narrow
    /// for `h:mm:ss`: at caption size "1:02:03" measures 38.25 pt against the
    /// 36 pt slot, and SwiftUI wraps the last digit onto a second line rather
    /// than overflow it (#563). "10:02:03" measures 44.67 pt, so the wide slot
    /// carries a ten-hour audiobook too.
    ///
    /// Pass the longest value the label will show, not the current position:
    /// sizing on the total keeps the slot still as playback crosses an hour.
    /// Live sources report no duration, so their elapsed time is the longest
    /// value and the slot widens once, an hour in.
    public static func timeLabelWidth(longest seconds: Double) -> Double {
        guard seconds.isFinite, seconds >= 3600 else { return 36 }
        return 48
    }

    // MARK: - Bitrate

    /// Formats a bitrate in kbps.
    ///
    ///     Formatters.bitrate(320) // "320 kbps"
    public static func bitrate(_ kbps: Int?) -> String {
        guard let kbps else { return "" }
        return "\(kbps) kbps"
    }

    // MARK: - File size

    /// Formats a file size in bytes as a human-readable string.
    ///
    ///     Formatters.fileSize(3_145_728) // "3 MB"
    public static func fileSize(_ bytes: Int64) -> String {
        self.bytesFormatter.string(fromByteCount: bytes)
    }

    // MARK: - Rating

    /// Converts a 0-100 integer rating to a 0-5 star count.
    public static func stars(from rating: Int) -> Int {
        Int((Double(rating) / 100.0 * 5).rounded())
    }

    /// Formats an epoch timestamp as a short date string.
    public static func shortDate(epochSeconds: Int64) -> String {
        _ = self._invalidationTokens
        let qh = epochSeconds >= 0 ? epochSeconds / 900 : (epochSeconds - 899) / 900
        if let cached = Self.shortDateQHCache.withLock({ $0.entries[qh] }) {
            return cached
        }
        let dayKey = Self.localDayKey(for: epochSeconds, qh: qh)
        let formatted: String
        if let dayCached = Self.shortDateCache.withLock({ $0.entries[dayKey] }) {
            formatted = dayCached
        } else {
            formatted = Self.shortDateFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(epochSeconds)))
            Self.shortDateCache.withLock { state in
                if state.entries.count >= 1024 {
                    state.entries.removeAll(keepingCapacity: true)
                }
                state.entries[dayKey] = formatted
            }
        }
        Self.shortDateQHCache.withLock { state in
            if state.entries.count >= 2048 {
                state.entries.removeAll(keepingCapacity: true)
            }
            state.entries[qh] = formatted
        }
        return formatted
    }

    /// Formats an epoch timestamp as a short date with the time of day, for a
    /// list where the same day appears many times (the play history).
    public static func shortDateTime(epochSeconds: Int64) -> String {
        _ = self._invalidationTokens
        let minuteKey = epochSeconds >= 0 ? epochSeconds / 60 : (epochSeconds - 59) / 60
        if let cached = Self.shortDateTimeCache.withLock({ $0.entries[minuteKey] }) {
            return cached
        }
        let formatted = Self.shortDateTimeFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(epochSeconds)))
        Self.shortDateTimeCache.withLock { state in
            if state.entries.count >= 1024 {
                state.entries.removeAll(keepingCapacity: true)
            }
            state.entries[minuteKey] = formatted
        }
        return formatted
    }

    // MARK: - Private

    @inline(__always)
    private static func localDayKey(for epochSeconds: Int64, qh: Int64) -> Int64 {
        let gmtoff = Self.gmtoffCache.withLock { state -> Int64 in
            if state.quarterHour != qh {
                var t = time_t(epochSeconds)
                var tmVal = tm()
                localtime_r(&t, &tmVal)
                state.gmtoff = Int64(tmVal.tm_gmtoff)
                state.quarterHour = qh
            }
            return state.gmtoff
        }
        let local = epochSeconds + gmtoff
        return local >= 0 ? local / 86400 : (local - 86399) / 86400
    }

    private struct GMTOffsetState: Sendable {
        var quarterHour = Int64.min
        var gmtoff: Int64 = 0
    }

    private static let gmtoffCache = Mutex(GMTOffsetState())
    private static let shortDateQHCache = Mutex(DateCacheState())

    /// Invalidates cached formatted strings when locale or timezone changes.
    private static let _invalidationTokens: Void = {
        let nc = NotificationCenter.default
        nc.addObserver(forName: NSLocale.currentLocaleDidChangeNotification, object: nil, queue: nil) { _ in
            Self.shortDateQHCache.withLock { $0.entries.removeAll(keepingCapacity: true) }
            Self.shortDateCache.withLock { $0.entries.removeAll(keepingCapacity: true) }
            Self.shortDateTimeCache.withLock { $0.entries.removeAll(keepingCapacity: true) }
        }
        nc.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: nil) { _ in
            Self.gmtoffCache.withLock { $0.quarterHour = Int64.min }
            Self.shortDateQHCache.withLock { $0.entries.removeAll(keepingCapacity: true) }
            Self.shortDateCache.withLock { $0.entries.removeAll(keepingCapacity: true) }
            Self.shortDateTimeCache.withLock { $0.entries.removeAll(keepingCapacity: true) }
        }
    }()

    @inline(__always)
    private static func digitCount(_ value: Int) -> Int {
        if value < 10 {
            return 1
        }
        if value < 100 {
            return 2
        }
        if value < 1000 {
            return 3
        }
        var remaining = value
        var count = 0
        while remaining > 0 {
            remaining /= 10
            count += 1
        }
        return max(1, count)
    }

    @inline(__always)
    private static func writeInt(
        _ value: Int,
        digits: Int,
        into dst: UnsafeMutableBufferPointer<UInt8>,
        at start: Int
    ) -> Int {
        var remaining = value
        var i = start + digits - 1
        while i >= start {
            dst[i] = UInt8(0x30 + (remaining % 10))
            remaining /= 10
            i -= 1
        }
        return start + digits
    }

    private struct DateCacheState: Sendable {
        var localeID = ""
        var entries: [Int64: String] = [:]
    }

    private static let shortDateCache = Mutex(DateCacheState())
    private static let shortDateTimeCache = Mutex(DateCacheState())

    /// These formatters are created once and accessed from the main actor only.
    /// `nonisolated(unsafe)` suppresses the strict-concurrency warning for the
    /// static lazy initialiser, which is safe here because all callers are @MainActor.
    private nonisolated(unsafe) static let bytesFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.allowedUnits = [.useKB, .useMB, .useGB]
        f.countStyle = .file
        return f
    }()

    private static let shortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = .autoupdatingCurrent
        f.timeZone = .autoupdatingCurrent
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()

    private static let shortDateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = .autoupdatingCurrent
        f.timeZone = .autoupdatingCurrent
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()
}
