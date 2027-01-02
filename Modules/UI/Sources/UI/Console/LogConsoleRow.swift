import Darwin
import Foundation
import Observability
import SwiftUI
import Synchronization

// MARK: - LogConsoleRow

/// A single row in the in-app log console.
///
/// Displays timestamp, level badge, category, and message in a fixed-width monospaced
/// layout. The level badge always shows text (never color alone) so users with
/// "Differentiate Without Color" enabled can still distinguish severity.
public struct LogConsoleRow: View {
    let entry: LogEntry

    @Environment(\.accessibilityDifferentiateWithoutColor)
    private var differentiateWithoutColor

    public init(entry: LogEntry) {
        self.entry = entry
    }

    // MARK: - Body

    public var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Text(verbatim: Self.format(self.entry.timestamp))
                .frame(width: 88, alignment: .leading)
                .foregroundStyle(Color.textTertiary)

            Text(verbatim: self.entry.level.label)
                .frame(width: 58, alignment: .leading)
                .foregroundStyle(self.differentiateWithoutColor ? Color.textPrimary : self.levelColor)

            Text(verbatim: self.entry.category.rawValue)
                .frame(width: 76, alignment: .leading)
                .foregroundStyle(Color.textSecondary)

            Text(verbatim: self.entry.message)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(Color.textPrimary)
                .textSelection(.enabled)
        }
        .font(.system(.caption, design: .monospaced))
        .padding(.vertical, 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(self.entry.level.label), \(self.entry.category.rawValue), \(self.entry.message)"))
    }

    // MARK: - Level colour

    private var levelColor: Color {
        switch self.entry.level {
        case .trace, .debug:
            Color.textSecondary

        case .info:
            Color.textPrimary

        case .notice:
            Color.blue

        case .warning:
            Color.warningTint

        case .error, .fault:
            Color.red
        }
    }

    // MARK: - Timestamp formatting

    private struct LocalTimeCacheState: Sendable {
        var quarterHour = Int64.min
        var gmtoff: Int64 = 0
        var lastSecond = Int64.min
        var lastHour = 0
        var lastMinute = 0
        var lastSecOfMin = 0
    }

    /// `Mutex` state is thread-safe. `nonisolated` lets the timezone observer,
    /// a `@Sendable` closure, reset it from any thread.
    private nonisolated static let localTimeCache = Mutex(LocalTimeCacheState())

    /// Clears the cached UTC offset when the system timezone changes. The cache
    /// is keyed by 15-minute buckets, so without this reset the current bucket
    /// would keep the old offset until the next bucket.
    private static let timeZoneObserver: Void = {
        NotificationCenter.default.addObserver(
            forName: .NSSystemTimeZoneDidChange,
            object: nil,
            queue: nil
        ) { _ in
            Self.localTimeCache.withLock { $0 = LocalTimeCacheState() }
        }
    }()

    /// Returns `(hour, minute, second)` in local time for integer epoch `whole`,
    /// caching `tm_gmtoff` per 15-minute bucket (exact across all global DST/TZ
    /// offsets including 15-min and 30-min zones) and caching the last formatted second.
    struct ClockComponents {
        let hour: Int
        let minute: Int
        let second: Int
    }

    @inline(__always)
    static func localClockComponents(for whole: Int64) -> ClockComponents {
        _ = self.timeZoneObserver
        let qh = whole >= 0 ? whole / 900 : (whole - 899) / 900
        return self.localTimeCache.withLock { state in
            if state.lastSecond == whole {
                return ClockComponents(hour: state.lastHour, minute: state.lastMinute, second: state.lastSecOfMin)
            }
            if state.quarterHour != qh {
                var t = time_t(whole)
                var tmVal = tm()
                localtime_r(&t, &tmVal)
                state.gmtoff = Int64(tmVal.tm_gmtoff)
                state.quarterHour = qh
                state.lastSecond = whole
                state.lastHour = Int(tmVal.tm_hour)
                state.lastMinute = Int(tmVal.tm_min)
                state.lastSecOfMin = Int(tmVal.tm_sec)
                return ClockComponents(hour: state.lastHour, minute: state.lastMinute, second: state.lastSecOfMin)
            }
            let local = whole + state.gmtoff
            let secOfDay = Int(((local % 86400) + 86400) % 86400)
            let hour = secOfDay / 3600
            let rem = secOfDay % 3600
            let minute = rem / 60
            let second = rem % 60
            state.lastSecond = whole
            state.lastHour = hour
            state.lastMinute = minute
            state.lastSecOfMin = second
            return ClockComponents(hour: hour, minute: minute, second: second)
        }
    }

    /// Formats `date` as `HH:mm:ss.SSS` in the local timezone without `DateFormatter`.
    static func format(_ date: Date) -> String {
        let epoch = date.timeIntervalSince1970
        var whole = Int64(floor(epoch))
        var millis = Int(((epoch - Double(whole)) * 1000.0).rounded())
        if millis >= 1000 {
            millis -= 1000
            whole += 1
        }
        let clampedMS = max(0, millis)
        let clock = Self.localClockComponents(for: whole)

        return String(unsafeUninitializedCapacity: 12) { dst in
            dst[0] = UInt8(0x30 + clock.hour / 10)
            dst[1] = UInt8(0x30 + clock.hour % 10)
            dst[2] = 0x3A // :
            dst[3] = UInt8(0x30 + clock.minute / 10)
            dst[4] = UInt8(0x30 + clock.minute % 10)
            dst[5] = 0x3A // :
            dst[6] = UInt8(0x30 + clock.second / 10)
            dst[7] = UInt8(0x30 + clock.second % 10)
            dst[8] = 0x2E // .
            dst[9] = UInt8(0x30 + clampedMS / 100)
            dst[10] = UInt8(0x30 + (clampedMS / 10) % 10)
            dst[11] = UInt8(0x30 + clampedMS % 10)
            return 12
        }
    }

    /// Formats `date` as `yyyyMMdd-HHmmss` in the local timezone without `DateFormatter`.
    static func formatExportTimestamp(_ date: Date) -> String {
        let whole = Int64(floor(date.timeIntervalSince1970))
        let local = whole + Self.cachedGMTOffset(for: whole)
        let days = local >= 0 ? local / 86400 : (local - 86399) / 86400
        let secOfDay = Int(local - days * 86400)
        // Howard Hinnant civil_from_days
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        var y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = Int(doy - (153 * mp + 2) / 5 + 1)
        let month = Int(mp + (mp < 10 ? 3 : -9))
        if month <= 2 {
            y += 1
        }
        let year = Int(y)
        let hour = secOfDay / 3600
        let rem = secOfDay % 3600
        let minute = rem / 60
        let second = rem % 60

        return String(unsafeUninitializedCapacity: 15) { dst in
            dst[0] = UInt8(0x30 + (year / 1000) % 10)
            dst[1] = UInt8(0x30 + (year / 100) % 10)
            dst[2] = UInt8(0x30 + (year / 10) % 10)
            dst[3] = UInt8(0x30 + year % 10)
            dst[4] = UInt8(0x30 + month / 10)
            dst[5] = UInt8(0x30 + month % 10)
            dst[6] = UInt8(0x30 + day / 10)
            dst[7] = UInt8(0x30 + day % 10)
            dst[8] = 0x2D // -
            dst[9] = UInt8(0x30 + hour / 10)
            dst[10] = UInt8(0x30 + hour % 10)
            dst[11] = UInt8(0x30 + minute / 10)
            dst[12] = UInt8(0x30 + minute % 10)
            dst[13] = UInt8(0x30 + second / 10)
            dst[14] = UInt8(0x30 + second % 10)
            return 15
        }
    }

    private static func cachedGMTOffset(for whole: Int64) -> Int64 {
        _ = self.timeZoneObserver
        let qh = whole >= 0 ? whole / 900 : (whole - 899) / 900
        return self.localTimeCache.withLock { state -> Int64 in
            if state.quarterHour != qh {
                var t = time_t(whole)
                var tmVal = tm()
                localtime_r(&t, &tmVal)
                state.gmtoff = Int64(tmVal.tm_gmtoff)
                state.quarterHour = qh
                state.lastSecond = whole
                state.lastHour = Int(tmVal.tm_hour)
                state.lastMinute = Int(tmVal.tm_min)
                state.lastSecOfMin = Int(tmVal.tm_sec)
            }
            return state.gmtoff
        }
    }
}
