import Foundation

/// Calendar helpers for the naive "yyyy-MM-dd" / "yyyy-MM-ddTHH:mm:ss" timestamps
/// used by J2208 history records. All arithmetic is UTC so results do not depend
/// on the device's time zone or the current date.
public enum HumeDate {
    public static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }()

    private static let utc = TimeZone(secondsFromGMT: 0)!

    public static func parts(_ dayString: String) -> (year: Int, month: Int, day: Int)? {
        let pieces = dayString.split(separator: "-", omittingEmptySubsequences: false)
        guard pieces.count == 3,
              let year = Int(pieces[0]),
              let month = Int(pieces[1]),
              let day = Int(pieces[2]) else { return nil }
        return (year, month, day)
    }

    public static func date(from dayString: String) -> Date? {
        guard let parts = parts(dayString) else { return nil }
        return calendar.date(from: DateComponents(calendar: calendar, timeZone: utc,
                                                 year: parts.year, month: parts.month, day: parts.day))
    }

    public static func addDays(_ dayString: String, _ days: Int) -> String? {
        guard let date = date(from: dayString),
              let shifted = calendar.date(byAdding: .day, value: days, to: date) else { return nil }
        return string(shifted)
    }

    public static func string(_ date: Date) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d",
                      components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }

    /// First ten characters of an ISO-ish timestamp, i.e. the calendar day.
    public static func dayPrefix(_ timestamp: String) -> String {
        String(timestamp.prefix(10))
    }

    public static func date(year: Int, month: Int, day: Int,
                           hour: Int = 0, minute: Int = 0, second: Int = 0) -> Date? {
        calendar.date(from: DateComponents(calendar: calendar, timeZone: utc,
                                           year: year, month: month, day: day,
                                           hour: hour, minute: minute, second: second))
    }

    public static func timestamp(year: Int, month: Int, day: Int,
                                hour: Int, minute: Int, second: Int) -> String {
        String(format: "%04d-%02d-%02dT%02d:%02d:%02d",
               year, month, day, hour, minute, second)
    }

    /// Parse a naive "yyyy-MM-ddTHH:mm:ss" band timestamp as a UTC-wall-clock
    /// Date (the band stores local clock time with no timezone).
    public static func parseTimestamp(_ value: String) -> Date? {
        let halves = value.split(separator: "T", omittingEmptySubsequences: false)
        guard halves.count == 2, let d = parts(String(halves[0])) else { return nil }
        let t = halves[1].split(separator: ":", omittingEmptySubsequences: false)
        guard t.count >= 2, let h = Int(t[0]), let m = Int(t[1]) else { return nil }
        let s = t.count > 2 ? Int(t[2]) ?? 0 : 0
        return date(year: d.year, month: d.month, day: d.day, hour: h, minute: m, second: s)
    }

    /// Drop seconds so stage blocks whose headers differ only by seconds can be
    /// aligned to the same per-minute timeline.
    public static func floorToMinute(_ date: Date) -> Date? {
        calendar.dateInterval(of: .minute, for: date)?.start
    }

    /// Wall-clock "HH:MM" for a band timestamp-derived Date.
    public static func clock(_ date: Date) -> String {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }
}