import Foundation

/// Packed BCD (binary coded decimal) helpers for J2208 calendar fields.
///
/// The firmware stores one decimal digit pair per byte, e.g. 26 -> 0x26 and
/// 12 -> 0x12. This matches the vendored helper `int(str(value), 16)` for every
/// valid 0...99 field (including single digits, which are 0x07 rather than 0x7).
public enum BCD {
    /// Encodes a decimal field 0...99 as two BCD nibbles.
    public static func encode(_ value: Int) -> UInt8 {
        precondition((0...99).contains(value), "BCD field out of range: \(value)")
        return UInt8((value / 10) << 4 | (value % 10))
    }

    /// Decodes one BCD byte into its decimal value.
    public static func decode(_ byte: UInt8) -> Int {
        Int(((byte >> 4) & 0x0F) * 10 + (byte & 0x0F))
    }

    /// Six bytes: yy mm dd HH MM SS (the full history-record timestamp).
    public static func dateTime(year: Int, month: Int, day: Int,
                                hour: Int, minute: Int, second: Int) -> [UInt8] {
        [
            encode(year % 100),
            encode(month),
            encode(day),
            encode(hour),
            encode(minute),
            encode(second),
        ]
    }

    /// Three bytes: yy mm dd (the daily-total timestamp).
    public static func date(year: Int, month: Int, day: Int) -> [UInt8] {
        [encode(year % 100), encode(month), encode(day)]
    }
}