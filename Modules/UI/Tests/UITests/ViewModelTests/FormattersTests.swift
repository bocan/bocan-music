import Darwin
import Foundation
import Testing
@testable import UI

// MARK: - Helpers

/// Runs `body` with the process timezone set to `identifier`, restoring the
/// previous timezone and notifying observers afterwards. `setenv` alone does not
/// update Foundation's current timezone, so reset the system timezone and post
/// the notification the caches watch.
private func withTimeZone(_ identifier: String, _ body: () throws -> Void) rethrows {
    let previous: String? = getenv("TZ").map { String(cString: $0) }
    _ = setenv("TZ", identifier, 1)
    tzset()
    NSTimeZone.resetSystemTimeZone()
    NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
    defer {
        if let previous {
            _ = setenv("TZ", previous, 1)
        } else {
            _ = unsetenv("TZ")
        }
        tzset()
        NSTimeZone.resetSystemTimeZone()
        NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
    }
    try body()
}

// MARK: - FormattersTests

@Suite("Formatters and log timestamps", .serialized)
struct FormattersTests {
    @Test("Duration formats minutes and hours")
    func durationFormatsMinutesAndHours() {
        #expect(Formatters.duration(0) == "0:00")
        #expect(Formatters.duration(5.99) == "0:05")
        #expect(Formatters.duration(59.9) == "0:59")
        #expect(Formatters.duration(60) == "1:00")
        #expect(Formatters.duration(183) == "3:03")
        #expect(Formatters.duration(3599) == "59:59")
        #expect(Formatters.duration(3600) == "1:00:00")
        #expect(Formatters.duration(3723) == "1:02:03")
        #expect(Formatters.duration(360_000) == "100:00:00")
    }

    @Test("Duration rejects negative and non-finite values")
    func durationRejectsInvalidValues() {
        #expect(Formatters.duration(-1) == "-:--")
        #expect(Formatters.duration(.nan) == "-:--")
        #expect(Formatters.duration(.infinity) == "-:--")
        #expect(Formatters.duration(-.infinity) == "-:--")
    }

    @Test("Bitrate and stars handle their documented inputs")
    func simpleFormatters() {
        #expect(Formatters.bitrate(320) == "320 kbps")
        #expect(Formatters.bitrate(nil).isEmpty)
        #expect(Formatters.stars(from: 0) == 0)
        #expect(Formatters.stars(from: 50) == 3)
        #expect(Formatters.stars(from: 100) == 5)
    }

    @Test("Cached date strings follow a timezone change")
    func dateCachesFollowTimeZoneChange() {
        // 2024-01-01T00:00:00Z: 1 January in UTC, 31 December in Los Angeles.
        let epoch: Int64 = 1_704_067_200
        withTimeZone("UTC") {
            let utcDate = Formatters.shortDate(epochSeconds: epoch)
            let utcDateTime = Formatters.shortDateTime(epochSeconds: epoch)
            // Warm both caches so a missing observer leaves stale values behind.
            #expect(Formatters.shortDate(epochSeconds: epoch) == utcDate)
            #expect(Formatters.shortDateTime(epochSeconds: epoch) == utcDateTime)
            withTimeZone("America/Los_Angeles") {
                #expect(Formatters.shortDate(epochSeconds: epoch) != utcDate)
                #expect(Formatters.shortDateTime(epochSeconds: epoch) != utcDateTime)
            }
        }
    }

    // MARK: - LogConsoleRow timestamp formatting

    @Test("Formats local time with rounding carry")
    func localTimeFormatting() {
        withTimeZone("UTC") {
            let midnight = Date(timeIntervalSince1970: 1_704_067_200)
            #expect(LogConsoleRow.format(midnight) == "00:00:00.000")
            #expect(LogConsoleRow.format(Date(timeIntervalSince1970: 1_704_067_200.0014)) == "00:00:00.001")
            #expect(LogConsoleRow.format(Date(timeIntervalSince1970: 1_704_067_200.9996)) == "00:00:01.000")
            #expect(LogConsoleRow.formatExportTimestamp(midnight) == "20240101-000000")
        }
    }

    @Test("Cached clock and export timestamps follow a timezone change")
    func timeZoneChangeInvalidatesCaches() {
        // 2024-01-01T00:00:00Z.
        let instant = Date(timeIntervalSince1970: 1_704_067_200)
        withTimeZone("UTC") {
            #expect(LogConsoleRow.format(instant) == "00:00:00.000")
            #expect(LogConsoleRow.formatExportTimestamp(instant) == "20240101-000000")
            // Warm the shared cache before switching zones.
            #expect(LogConsoleRow.format(instant) == "00:00:00.000")
            withTimeZone("America/Los_Angeles") {
                #expect(LogConsoleRow.format(instant) == "16:00:00.000")
                #expect(LogConsoleRow.formatExportTimestamp(instant) == "20231231-160000")
            }
            withTimeZone("Asia/Kathmandu") {
                #expect(LogConsoleRow.format(instant) == "05:45:00.000")
                #expect(LogConsoleRow.formatExportTimestamp(instant) == "20240101-054500")
            }
        }
    }
}
