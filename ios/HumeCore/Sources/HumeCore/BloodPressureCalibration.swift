import Foundation

/// Optional, user-controlled calibration for the band's cuffless BP estimate.
///
/// The firmware sends systolic/diastolic bytes directly; this cannot improve the
/// sensor's accuracy. It only (a) removes single-frame noise via a median and
/// (b) applies fixed offsets derived from one paired cuff reading, so the
/// displayed estimate is aligned to the user's own cuff. Raw stored data,
/// CSV export and the collector archive are never modified.
public struct BloodPressureCalibration: Codable, Equatable, Sendable {
    public var systolicOffset: Int
    public var diastolicOffset: Int

    /// Offsets larger than this are a sign the estimate and cuff were not
    /// paired, or that the two devices disagree too much to calibrate.
    public static let maxOffset = 40

    public static let zero = BloodPressureCalibration(systolicOffset: 0, diastolicOffset: 0)

    public init(systolicOffset: Int = 0, diastolicOffset: Int = 0) {
        self.systolicOffset = systolicOffset
        self.diastolicOffset = diastolicOffset
    }

    public var isActive: Bool { systolicOffset != 0 || diastolicOffset != 0 }

    public static func plausible(_ sys: Int, _ dia: Int) -> Bool {
        (70...250).contains(sys) && (40...150).contains(dia) && sys > dia
    }

    /// Derive offsets from a cuff reading taken at the same time as the band's
    /// estimate. Returns nil for implausible inputs or an implausibly large gap.
    public static func fromCuff(estimateSys: Int, estimateDia: Int,
                                cuffSys: Int, cuffDia: Int) -> BloodPressureCalibration? {
        guard plausible(estimateSys, estimateDia), plausible(cuffSys, cuffDia) else { return nil }
        let s = cuffSys - estimateSys
        let d = cuffDia - estimateDia
        guard abs(s) <= maxOffset, abs(d) <= maxOffset else { return nil }
        return BloodPressureCalibration(systolicOffset: s, diastolicOffset: d)
    }

    /// Independent medians for sys/dia: rejects isolated spikes in a 1 Hz stream.
    public static func median(_ samples: [(sys: Int, dia: Int)]) -> (sys: Int, dia: Int)? {
        let valid = samples.filter { plausible($0.sys, $0.dia) }
        guard !valid.isEmpty else { return nil }
        let s = valid.map(\.sys).sorted()
        let d = valid.map(\.dia).sorted()
        let mid = s.count / 2
        let sys = s.count % 2 == 0 ? Int((Double(s[mid - 1] + s[mid]) / 2).rounded()) : s[mid]
        let dia = d.count % 2 == 0 ? Int((Double(d[mid - 1] + d[mid]) / 2).rounded()) : d[mid]
        return (sys, dia)
    }

    public func apply(sys: Int, dia: Int) -> (sys: Int, dia: Int)? {
        let s = sys + systolicOffset
        let d = dia + diastolicOffset
        guard Self.plausible(s, d) else { return nil }
        return (s, d)
    }

    /// The value to show: median of recent samples, then offsets.
    public func display(_ samples: [(sys: Int, dia: Int)]) -> (sys: Int, dia: Int)? {
        guard let m = Self.median(samples) else { return nil }
        return apply(sys: m.sys, dia: m.dia)
    }
}
