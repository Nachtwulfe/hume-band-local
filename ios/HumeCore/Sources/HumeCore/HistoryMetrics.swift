import Foundation

/// Pure metrics over decoded history records, mirroring `hume/metrics.py`.
///
/// The reference implementation reads SQLite rows; here the same input is an
/// array of `HistoryRecord`, so the functions are deterministic and testable
/// without a database. Field-for-field behaviour is intentionally the same:
///
/// - sleep: group by date, sum stage minutes, total = deep+light+REM,
///   efficiency = asleep / (asleep + awake), skipping the firmware epoch row;
/// - HRV baseline: trailing 14 days, non-zero HRV, population SD, needs >= 3;
/// - resting HR: lowest HR in 00:00-08:59, falling back to the day minimum;
/// - recovery: HRV 40%, resting HR 20%, sleep 40%, 420-minute sleep target,
///   each component a clamped z-score/linear score 0...100.
public enum HistoryMetrics {
    /// Observed firmware epoch row in daily totals; not a day the band was worn.
    public static let firmwareEpochDate = "2026-07-07"
    public static let sleepTargetMinutes: Double = 420
    public static let baselineDays = 14

    // MARK: - Sleep

    public static func sleepNights(_ records: [HistoryRecord]) -> [SleepNight] {
        var nights: [String: SleepNight] = [:]
        for record in records where record.kind == .sleep {
            // Group by calendar date: a night is one or more 130-byte blocks
            // that may share a 23:00 header, and the reference implementation
            // buckets on the first ten characters of the timestamp.
            let date = HumeDate.dayPrefix(record.timestamp)
            guard !date.isEmpty, date != firmwareEpochDate else { continue }
            let existing = nights[date]
            nights[date] = SleepNight(
                date: date,
                deep: (existing?.deepMinutes ?? 0) + record.deepMinutes,
                light: (existing?.lightMinutes ?? 0) + record.lightMinutes,
                rem: (existing?.remMinutes ?? 0) + record.remMinutes,
                awake: (existing?.awakeMinutes ?? 0) + record.awakeMinutes,
                blocks: (existing?.blocks ?? 0) + 1
            )
        }
        return nights.values.sorted { $0.date > $1.date }
    }

    /// Wall-clock times of the first and last sleep block recorded for a night.
    /// Facts from the band's own timestamps, not inferred bed/wake times.
    public static func sleepBlockTimes(_ records: [HistoryRecord], day: String) -> (first: String, last: String)? {
        let times = records
            .filter { $0.kind == .sleep && HumeDate.dayPrefix($0.timestamp) == day }
            .compactMap { HumeDate.parseTimestamp($0.timestamp) }
        guard let first = times.min(), let last = times.max() else { return nil }
        return (HumeDate.clock(first), HumeDate.clock(last))
    }

    // MARK: - Daily rollup

    public static func daily(_ records: [HistoryRecord], day: String) -> DailySummary {
        var summary = DailySummary(date: day)
        let todays = records.filter { inDay($0, day) }

        if let total = todays.first(where: { $0.kind == .totals }) {
            summary.steps = total.steps
            summary.exerciseSeconds = total.exerciseSeconds
            summary.distanceKm = total.distanceKm
            summary.caloriesKcal = total.caloriesKcal
            summary.goal = total.goal
            summary.activeMinutes = total.activeMinutes
        }

        // The band writes its cumulative daily total (0x51) only periodically;
        // while a day is in progress it can be stale. Detailed 0x52 records
        // sum to the same value on completed days (PROTOCOL.md validation) and
        // are fresher today, so take the larger of the two.
        let detailedSteps = todays.filter { $0.kind == .steps }
            .compactMap { $0.steps.map { Int($0) } }
            .reduce(0, +)
        if detailedSteps > 0 {
            summary.steps = UInt32(max(Int(summary.steps ?? 0), detailedSteps))
        }

        let heartRates = todays.filter { $0.kind == .hr }.compactMap { record -> Int? in
            guard let value = record.value, value > 0 else { return nil }
            return Int(value)
        }
        if !heartRates.isEmpty {
            summary.heartRateMin = heartRates.min()
            summary.heartRateMax = heartRates.max()
            summary.heartRateMean = Rounding.even(
                Double(heartRates.reduce(0, +)) / Double(heartRates.count), 1
            )
        }

        let hrvRecords = todays.filter { $0.kind == .hrv && ($0.hrv ?? 0) > 0 }
        if !hrvRecords.isEmpty {
            let values = hrvRecords.compactMap { record -> Double? in
                guard let hrv = record.hrv else { return nil }
                return Double(hrv)
            }
            summary.hrvMean = Rounding.even(values.reduce(0, +) / Double(values.count), 1)
            let stresses = hrvRecords.compactMap { $0.stress }.map { value in Double(value) }
            if !stresses.isEmpty {
                summary.stressMean = Rounding.even(stresses.reduce(0, +) / Double(stresses.count), 1)
            }
        }

        let bloodPressures = todays.filter { $0.kind == .hrv }.compactMap { record -> (Int, Int)? in
            guard let sys = record.bpSys, let dia = record.bpDia, sys > 0, dia > 0 else { return nil }
            return (Int(sys), Int(dia))
        }
        if !bloodPressures.isEmpty {
            summary.bloodPressureReadings = bloodPressures.count
            let systolic = bloodPressures.map { $0.0 }
            let diastolic = bloodPressures.map { $0.1 }
            summary.bpSysMean = Int(Rounding.even(Double(systolic.reduce(0, +)) / Double(systolic.count), 0))
            summary.bpDiaMean = Int(Rounding.even(Double(diastolic.reduce(0, +)) / Double(diastolic.count), 0))
            summary.bpSysMin = systolic.min()
            summary.bpSysMax = systolic.max()
            summary.bpDiaMin = diastolic.min()
            summary.bpDiaMax = diastolic.max()
        }

        let spo2Values = todays.filter { $0.kind == .spo2 }.compactMap { record -> Double? in
            guard let value = record.value, value > 0 else { return nil }
            return Double(value)
        }
        if !spo2Values.isEmpty {
            summary.spo2Mean = Rounding.even(spo2Values.reduce(0, +) / Double(spo2Values.count), 1)
        }

        let temperatures = todays.filter { $0.kind == .temperature }.compactMap { record -> Double? in
            guard let value = record.value, value > 0, let celsius = record.valueCelsius else { return nil }
            return celsius
        }
        if !temperatures.isEmpty {
            summary.temperatureMeanC = Rounding.even(temperatures.reduce(0, +) / Double(temperatures.count), 2)
        }

        summary.sleep = sleepNights(records).first { $0.date == day }
        return summary
    }

    // MARK: - Baselines

    public static func hrvBaseline(_ records: [HistoryRecord],
                                  days: Int = baselineDays,
                                  end: String) -> HRVBaseline? {
        guard days > 0, let start = HumeDate.addDays(end, -(days - 1)) else { return nil }
        let values = records.compactMap { record -> Double? in
            guard record.kind == .hrv, let hrv = record.hrv, hrv > 0 else { return nil }
            let day = HumeDate.dayPrefix(record.timestamp)
            guard day >= start, day <= end else { return nil }
            return Double(hrv)
        }
        guard values.count >= 3 else { return nil }
        let mean = values.reduce(0, +) / Double(values.count)
        let variance = values.reduce(0) { partial, value in
            partial + pow(value - mean, 2)
        } / Double(values.count)
        return HRVBaseline(
            days: days,
            count: values.count,
            mean: Rounding.even(mean, 1),
            standardDeviation: Rounding.even(sqrt(variance), 1)
        )
    }

    public static func restingHR(_ records: [HistoryRecord], day: String) -> Int? {
        let samples = records.compactMap { record -> (hour: Int, value: Int)? in
            guard record.kind == .hr, inDay(record, day),
                  let value = record.value, value > 0,
                  let hour = hour(from: record.timestamp) else { return nil }
            return (hour, Int(value))
        }
        let night = samples.filter { $0.hour < 9 }.map { $0.value }
        if !night.isEmpty { return night.min() }
        return samples.map { $0.value }.min()
    }

    /// Resting HR for each of the trailing `days` days (newest first), skipping
    /// days with no reading. The recovery heuristic needs >= 3 of these.
    public static func restingHRSeries(_ records: [HistoryRecord],
                                      days: Int,
                                      end: String) -> [Int] {
        guard days > 0 else { return [] }
        var values: [Int] = []
        for offset in 0..<days {
            guard let day = HumeDate.addDays(end, -offset),
                  let value = restingHR(records, day: day),
                  value != 0 else { continue }
            values.append(value)
        }
        return values
    }

    // MARK: - Recovery

    public static func recovery(_ records: [HistoryRecord],
                               day: String,
                               weights: RecoveryWeights = .standard) -> RecoveryScore {
        let baseline = hrvBaseline(records, days: baselineDays, end: day)
        let summary = daily(records, day: day)
        var parts: [String: Double] = [:]
        var notes: [String] = []

        if let baseline, summary.hrvMean != nil, baseline.standardDeviation > 0 {
            let hrvMean = summary.hrvMean!
            parts["hrv"] = clamp(50 + 50 * (hrvMean - baseline.mean) / baseline.standardDeviation)
        } else if summary.hrvMean != nil {
            parts["hrv"] = 50
            notes.append("no HRV baseline yet")
        } else {
            parts["hrv"] = 0
            notes.append("no HRV data for this day")
        }

        let rhr = restingHR(records, day: day)
        let baseRHR = restingHRSeries(records, days: baselineDays, end: day)
        if let rhr, baseRHR.count >= 3 {
            let mean = Double(baseRHR.reduce(0, +)) / Double(baseRHR.count)
            let variance = baseRHR.reduce(0) { partial, value in
                partial + pow(Double(value) - mean, 2)
            } / Double(baseRHR.count)
            let sd = max(sqrt(variance), 1)
            parts["rhr"] = clamp(50 - 50 * (Double(rhr) - mean) / sd)
        } else if rhr != nil {
            parts["rhr"] = 50
        } else {
            parts["rhr"] = 0
        }

        if let sleep = summary.sleep, sleep.totalMinutes > 0 {
            parts["sleep"] = clamp(100.0 * Double(sleep.totalMinutes) / sleepTargetMinutes)
        } else {
            parts["sleep"] = 0
            notes.append("no sleep recorded")
        }

        let rawScore = parts["hrv"]! * weights.hrv
            + parts["rhr"]! * weights.restingHR
            + parts["sleep"]! * weights.sleep

        return RecoveryScore(
            date: day,
            score: Int(Rounding.even(rawScore, 0)),
            hrv: Rounding.even(parts["hrv"]!, 1),
            restingHR: Rounding.even(parts["rhr"]!, 1),
            sleep: Rounding.even(parts["sleep"]!, 1),
            weights: weights,
            notes: notes
        )
    }

    // MARK: - Helpers

    static func inDay(_ record: HistoryRecord, _ day: String) -> Bool {
        record.timestamp == day || record.timestamp.hasPrefix(day + "T")
    }

    private static func hour(from timestamp: String) -> Int? {
        guard timestamp.count >= 13 else { return timestamp.isEmpty ? nil : 0 }
        let start = timestamp.index(timestamp.startIndex, offsetBy: 11)
        let end = timestamp.index(start, offsetBy: 2)
        return Int(timestamp[start..<end])
    }

    private static func clamp(_ value: Double) -> Double {
        min(100, max(0, value))
    }
}