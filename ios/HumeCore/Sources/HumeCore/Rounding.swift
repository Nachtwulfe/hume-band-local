import Foundation

/// Rounding helpers.
public enum Rounding {
    /// Rounds half to even, matching Python's `round()` so values line up with
    /// the reference metrics implementation (and avoid 0.5 surprises).
    public static func even(_ value: Double, _ digits: Int = 0) -> Double {
        guard value.isFinite else { return value }
        let factor = pow(10, Double(digits))
        let scaled = value * factor
        let floor = scaled.rounded(.down)
        let fraction = scaled - floor
        let rounded: Double
        if fraction > 0.5 {
            rounded = floor + 1
        } else if fraction < 0.5 {
            rounded = floor
        } else {
            // Tie: round to the nearest even integer.
            rounded = floor.truncatingRemainder(dividingBy: 2) == 0 ? floor : floor + 1
        }
        return rounded / factor
    }
}