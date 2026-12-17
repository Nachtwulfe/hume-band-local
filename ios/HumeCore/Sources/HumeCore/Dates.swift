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
}