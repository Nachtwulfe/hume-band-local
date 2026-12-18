import Foundation

/// Wire values are Celsius (tenths of a degree); display is Fahrenheit.
public enum Temperature {
    public static func fahrenheit(_ celsius: Double) -> Double {
        celsius * 9.0 / 5.0 + 32.0
    }
}
