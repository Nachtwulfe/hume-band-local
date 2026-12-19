import XCTest
import HumeCore

final class HistoryMetricsTests: XCTestCase {

    private static let endDay = "2026-12-11"

    private func parts(_ day: String) -> (year: Int, month: Int, day: Int) {
        let pieces = day.split(separator: "-").compactMap { Int($0) }
        return (pieces[0], pieces[1], pieces[2])
    }

    private func hrv(_ day: String, _ hour: Int, _ value: UInt8,
                     sys: UInt8 = 0, dia: UInt8 = 0, stress: UInt8 = 20) -> HistoryRecord {
        let p = parts(day)
        let record = TestRecordFactory.hrv(hrv: value, stress: stress, sys: sys, dia: dia,
                                          year: p.year, month: p.month, day: p.day, hour: hour)
        return try! XCTUnwrap(HRVDecoder.records(record).first)
    }

    private func hr(_ day: String, _ hour: Int, _ minute: Int, _ value: UInt8) -> HistoryRecord {
        let p = parts(day)
        let record = TestRecordFactory.hr(value, year: p.year, month: p.month, day: p.day,
                                         hour: hour, minute: minute)
        return try! XCTUnwrap(HeartRateDecoder.records(record).first)
    }

    private func sleep(_ day: String, stages: [UInt8]) -> HistoryRecord {
        let p = parts(day)
        let record = TestRecordFactory.sleepBlock(stages: stages, year: p.year,
                                                  month: p.month, day: p.day, hour: 23)
        return try! XCTUnwrap(SleepDecoder.records(record).first)
    }

    /// Builds a night's worth of 130-byte blocks (the firmware sends the night
    /// as one or more blocks) with a single repeating stage.
    private func sleepN(_ day: String, minutes: Int, stage: UInt8 = 2) -> [HistoryRecord] {
        guard minutes > 0 else { return [] }
        let p = parts(day)
        var result: [HistoryRecord] = []
        var remaining = minutes
        while remaining > 0 {
            let count = min(remaining, 120)
            let record = TestRecordFactory.sleepBlock(
                stages: Array(repeating: stage, count: count),
                year: p.year, month: p.month, day: p.day, hour: 23
            )
            result.append(try! XCTUnwrap(SleepDecoder.records(record).first))
            remaining -= count
        }
        return result
    }

    private func totals(_ day: String, steps: UInt32 = 8000, active: UInt32 = 60) -> HistoryRecord {
        let p = parts(day)
        let record = TestRecordFactory.totals(steps: steps, active: active,
                                              year: p.year, month: p.month, day: p.day)
        return try! XCTUnwrap(TotalsDecoder.records(record).first)
    }

    private func spo2(_ day: String, _ value: UInt8) -> HistoryRecord {
        let p = parts(day)
        let record = TestRecordFactory.spo2(value, year: p.year, month: p.month, day: p.day, hour: 6)
        return try! XCTUnwrap(SpO2Decoder.records(record).first)
    }

    private func temp(_ day: String, _ tenths: UInt16) -> HistoryRecord {
        let p = parts(day)
        let record = TestRecordFactory.temp(tenths, year: p.year, month: p.month, day: p.day, hour: 22)
        return try! XCTUnwrap(TemperatureDecoder.records(record).first)
    }

    // MARK: - Sleep nights

    func testSleepNightsGroupAndSumByDate() throws {
        let records = [
            sleep("2026-12-10", stages: [1, 1, 1, 2, 2, 2, 3, 3, 5]),  // 3/3/2/1
            sleep("2026-12-10", stages: [2, 2, 2, 2]),                   // 0/4/0/0
        ]
        let nights = HistoryMetrics.sleepNights(records)
        XCTAssertEqual(nights.count, 1)
        let night = try? XCTUnwrap(nights.first)
        XCTAssertEqual(night?.date, "2026-12-10")
        XCTAssertEqual(night?.deepMinutes, 3)
        XCTAssertEqual(night?.lightMinutes, 7)
        XCTAssertEqual(night?.remMinutes, 2)
        XCTAssertEqual(night?.awakeMinutes, 1)
        XCTAssertEqual(night?.blocks, 2)
        XCTAssertEqual(night?.totalMinutes, 12)  // deep + light + REM, excludes awake
        XCTAssertEqual(try XCTUnwrap(night?.efficiency), 12.0 / 13.0 * 100, accuracy: 0.1)
    }

    func testSleepNightsSortNewestFirst() {
        let records = [
            sleep("2026-12-09", stages: Array(repeating: 2, count: 10)),
            sleep("2026-12-11", stages: Array(repeating: 3, count: 10)),
            sleep("2026-12-10", stages: Array(repeating: 1, count: 10)),
        ]
        let nights = HistoryMetrics.sleepNights(records)
        XCTAssertEqual(nights.map(\.date), ["2026-12-11", "2026-12-10", "2026-12-09"])
    }

    func testSleepNightsSkipFirmwareEpoch() {
        let records = [
            sleep("2026-07-07", stages: Array(repeating: 1, count: 100)),
            sleep("2026-12-11", stages: Array(repeating: 2, count: 100)),
        ]
        let nights = HistoryMetrics.sleepNights(records)
        XCTAssertEqual(nights.count, 1)
        XCTAssertEqual(nights.first?.date, "2026-12-11")
    }

    func testSleepNightEfficiencyIsNilWhenDenominatorIsZero() {
        let records = [sleep("2026-12-11", stages: [])]
        let night = try? XCTUnwrap(HistoryMetrics.sleepNights(records).first)
        XCTAssertEqual(night?.totalMinutes, 0)
        XCTAssertNil(night?.efficiency)
    }

    // MARK: - Daily rollup

    func testDailyRollsUpTotalsAndAllSensors() throws {
        let records: [HistoryRecord] = [
            totals("2026-12-11", steps: 9000, active: 55),
            hr("2026-12-11", 0, 0, 70),
            hr("2026-12-11", 12, 0, 90),
            hr("2026-12-11", 18, 0, 80),
            hrv("2026-12-11", 0, 45, sys: 118, dia: 76),
            hrv("2026-12-11", 1, 55, sys: 124, dia: 80),
            hrv("2026-12-11", 2, 0, sys: 0, dia: 0),    // zero HRV = not measured
            hrv("2026-12-11", 3, 65, sys: 0, dia: 0),    // zero BP = nothing sent
            spo2("2026-12-11", 98),
            spo2("2026-12-11", 97),
            temp("2026-12-11", 341),
            temp("2026-12-11", 350),
            sleep("2026-12-11", stages: [1, 1, 2, 3, 5]),
        ]

        let daily = HistoryMetrics.daily(records, day: "2026-12-11")
        XCTAssertEqual(daily.steps, 9000)
        XCTAssertEqual(daily.activeMinutes, 55)
        XCTAssertEqual(daily.heartRateMin, 70)
        XCTAssertEqual(daily.heartRateMax, 90)
        XCTAssertEqual(try XCTUnwrap(daily.heartRateMean), 80.0, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(daily.hrvMean), 55.0, accuracy: 0.01)  // zero-HRV record excluded
        XCTAssertEqual(try XCTUnwrap(daily.stressMean), 20.0, accuracy: 0.01)
        XCTAssertEqual(daily.bloodPressureReadings, 2)
        XCTAssertEqual(daily.bpSysMean, 121)
        XCTAssertEqual(daily.bpDiaMean, 78)
        XCTAssertEqual(daily.bpSysMin, 118)
        XCTAssertEqual(daily.bpSysMax, 124)
        XCTAssertEqual(daily.bpDiaMin, 76)
        XCTAssertEqual(daily.bpDiaMax, 80)
        XCTAssertEqual(try XCTUnwrap(daily.spo2Mean), 97.5, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(daily.temperatureMeanC), 34.55, accuracy: 0.01)
        XCTAssertEqual(daily.sleep?.totalMinutes, 4)  // 2 deep + 1 light + 1 REM
        XCTAssertEqual(daily.sleep?.awakeMinutes, 1)
    }

    func testDailySkipsZeroBloodPressureAndExcludesZeroHR() throws {
        let records: [HistoryRecord] = [
            hrv("2026-12-11", 0, 45, sys: 118, dia: 76),
            hrv("2026-12-11", 1, 46, sys: 124, dia: 80),
            hrv("2026-12-11", 2, 47, sys: 0, dia: 0),
            hr("2026-12-11", 0, 0, 0),
            hr("2026-12-11", 1, 0, 0),
            hr("2026-12-11", 2, 0, 64),
        ]
        let daily = HistoryMetrics.daily(records, day: "2026-12-11")
        XCTAssertEqual(daily.bloodPressureReadings, 2)
        XCTAssertEqual(daily.bpSysMean, 121)
        XCTAssertEqual(daily.bpDiaMean, 78)
        XCTAssertEqual(daily.bpSysMin, 118)
        XCTAssertEqual(daily.bpSysMax, 124)
        XCTAssertEqual(daily.heartRateMin, 64)
        XCTAssertEqual(daily.heartRateMax, 64)
        XCTAssertEqual(try XCTUnwrap(daily.heartRateMean), 64.0, accuracy: 0.01)
    }

    func testSleepBlockTimesUseRecordedTimestamps() throws {
        let p = parts("2026-12-11")
        let a = TestRecordFactory.sleepBlock(stages: [1, 2], year: p.year, month: p.month,
                                             day: p.day, hour: 23, minute: 15)
        let b = TestRecordFactory.sleepBlock(stages: [2, 3], year: p.year, month: p.month,
                                             day: p.day, hour: 23, minute: 55)
        let records = [a, b].compactMap { SleepDecoder.records($0).first }
        let window = HistoryMetrics.sleepBlockTimes(records, day: "2026-12-11")
        XCTAssertEqual(window?.first, "23:15")
        XCTAssertEqual(window?.last, "23:55")
        XCTAssertNil(HistoryMetrics.sleepBlockTimes(records, day: "2026-12-10"))
    }

    func testDailyStepsUsesFreshDetailedRecordsWhenTotalIsStale() throws {
        // The band's in-progress 0x51 total can be stale; 0x52 records are fresher.
        let stale = totals("2026-12-11", steps: 11)
        let a = try XCTUnwrap(StepsDecoder.records(TestRecordFactory.steps(steps: 30, hour: 9)).first)
        let b = try XCTUnwrap(StepsDecoder.records(TestRecordFactory.steps(steps: 16, hour: 10)).first)
        let daily = HistoryMetrics.daily([stale, a, b], day: "2026-12-11")
        XCTAssertEqual(daily.steps, 46)
    }

    func testDailyStepsKeepsLargerCompletedTotal() {
        let completed = totals("2026-12-11", steps: 9000)
        let detail = StepsDecoder.records(TestRecordFactory.steps(steps: 30)).first!
        XCTAssertEqual(HistoryMetrics.daily([completed, detail], day: "2026-12-11").steps, 9000)
    }

    func testDailyWithNoDataIsEmpty() {
        let daily = HistoryMetrics.daily([], day: "2026-12-11")
        XCTAssertEqual(daily.date, "2026-12-11")
        XCTAssertNil(daily.steps)
        XCTAssertNil(daily.heartRateMin)
        XCTAssertNil(daily.hrvMean)
        XCTAssertNil(daily.bloodPressureReadings)
        XCTAssertNil(daily.spo2Mean)
        XCTAssertNil(daily.temperatureMeanC)
        XCTAssertNil(daily.sleep)
    }

    // MARK: - HRV baseline

    func testHRVBaselineMeanAndPopulationSD() throws {
        let records = [40, 50, 60].enumerated().compactMap { index, value -> HistoryRecord? in
            let day = "2026-12-\(11 - index)"
            return hrv(day, 0, UInt8(value))
        }
        let baseline = try? XCTUnwrap(HistoryMetrics.hrvBaseline(records, days: 14, end: Self.endDay))
        XCTAssertEqual(baseline?.count, 3)
        XCTAssertEqual(try XCTUnwrap(baseline?.mean), 50.0, accuracy: 0.01)
        // Population SD of [40, 50, 60] is sqrt(200/3) ~= 8.165.
        XCTAssertEqual(try XCTUnwrap(baseline?.standardDeviation), 8.2, accuracy: 0.05)
    }

    func testHRVBaselineRequiresThreeValues() {
        let records = [hrv("2026-12-10", 0, 40), hrv("2026-12-11", 0, 50)]
        XCTAssertNil(HistoryMetrics.hrvBaseline(records, days: 14, end: Self.endDay))
    }

    func testHRVBaselineExcludesZeroValuesAndOutOfRangeDays() throws {
        let records = [
            hrv("2026-12-11", 0, 0),   // zero = not measured, excluded
            hrv("2026-12-11", 1, 0),   // zero
            hrv("2026-12-11", 2, 50),
            hrv("2026-12-10", 0, 50),
            hrv("2026-12-09", 0, 60),
            hrv("2026-11-01", 0, 90),  // outside the 14-day window
        ]
        let baseline = try? XCTUnwrap(HistoryMetrics.hrvBaseline(records, days: 14, end: Self.endDay))
        XCTAssertEqual(baseline?.count, 3)
        XCTAssertEqual(try XCTUnwrap(baseline?.mean), 53.3, accuracy: 0.1)
        XCTAssertEqual(try XCTUnwrap(baseline?.standardDeviation), 4.7, accuracy: 0.1)
    }

    func testHRVBaselineRespectsDayRange() throws {
        let records = [
            hrv("2026-12-01", 0, 30),
            hrv("2026-12-10", 0, 80),
            hrv("2026-12-11", 0, 70),
            hrv("2026-12-11", 1, 90),
        ]
        let week = try? XCTUnwrap(HistoryMetrics.hrvBaseline(records, days: 7, end: Self.endDay))
        XCTAssertEqual(week?.count, 3)
        XCTAssertEqual(try XCTUnwrap(week?.mean), 80.0, accuracy: 0.01)

        let month = try? XCTUnwrap(HistoryMetrics.hrvBaseline(records, days: 14, end: Self.endDay))
        XCTAssertEqual(month?.count, 4)
        XCTAssertEqual(try XCTUnwrap(month?.mean), 67.5, accuracy: 0.1)
    }

    // MARK: - Resting HR

    func testRestingHRUsesNightMinimum() {
        let records = [
            hr("2026-12-11", 2, 0, 62),
            hr("2026-12-11", 5, 0, 58),
            hr("2026-12-11", 8, 59, 64),
            hr("2026-12-11", 12, 0, 100),
            hr("2026-12-11", 20, 0, 90),
        ]
        XCTAssertEqual(HistoryMetrics.restingHR(records, day: "2026-12-11"), 58)
    }

    func testRestingHRFallsBackToDayMinimum() {
        let records = [
            hr("2026-12-11", 10, 0, 70),
            hr("2026-12-11", 23, 0, 66),
        ]
        XCTAssertEqual(HistoryMetrics.restingHR(records, day: "2026-12-11"), 66)
    }

    func testRestingHRReturnsNilWithoutData() {
        XCTAssertNil(HistoryMetrics.restingHR([], day: "2026-12-11"))
        XCTAssertNil(HistoryMetrics.restingHR([hrv("2026-12-11", 0, 40)], day: "2026-12-11"))
    }

    // MARK: - Recovery

    func testRecoveryWeightsAreFortyTwentyForty() {
        XCTAssertEqual(RecoveryWeights.standard.hrv, 0.4)
        XCTAssertEqual(RecoveryWeights.standard.restingHR, 0.2)
        XCTAssertEqual(RecoveryWeights.standard.sleep, 0.4)
    }

    private func baselinePlusToday(todayValue: UInt8, days: Int = 14) -> [HistoryRecord] {
        var records: [HistoryRecord] = []
        for offset in 0..<days {
            guard let day = HumeDate.addDays(Self.endDay, -offset) else { continue }
            let value: UInt8 = offset == 0 ? todayValue : 45
            for hour in 0..<24 {
                records.append(hrv(day, hour, value))
            }
        }
        return records
    }

    func testRecoveryElevatedHRVLiftsComponent() {
        let score = HistoryMetrics.recovery(baselinePlusToday(todayValue: 60), day: Self.endDay)
        XCTAssertGreaterThan(score.hrv, 50)
        XCTAssertEqual(score.weights.hrv, 0.4)
        XCTAssertEqual(score.weights.restingHR, 0.2)
        XCTAssertEqual(score.weights.sleep, 0.4)
        XCTAssertLessThanOrEqual(score.score, 100)
        XCTAssertGreaterThanOrEqual(score.score, 0)
    }

    func testRecoverySleepComponentUses420MinuteTarget() {
        var records = baselinePlusToday(todayValue: 45)
        records.removeAll { $0.kind == .sleep }

        records.append(contentsOf: sleepN(Self.endDay, minutes: 420))
        XCTAssertEqual(HistoryMetrics.recovery(records, day: Self.endDay).sleep, 100)

        records.removeAll { $0.kind == .sleep }
        records.append(contentsOf: sleepN(Self.endDay, minutes: 210))
        XCTAssertEqual(HistoryMetrics.recovery(records, day: Self.endDay).sleep, 50)

        records.removeAll { $0.kind == .sleep }
        records.append(contentsOf: sleepN(Self.endDay, minutes: 600))
        XCTAssertEqual(HistoryMetrics.recovery(records, day: Self.endDay).sleep, 100)

        records.removeAll { $0.kind == .sleep }
        XCTAssertEqual(HistoryMetrics.recovery(records, day: Self.endDay).sleep, 0)
    }

    func testRecoveryWithoutSleepAddsNote() {
        let records = baselinePlusToday(todayValue: 45)
        let score = HistoryMetrics.recovery(records, day: Self.endDay)
        XCTAssertEqual(score.sleep, 0)
        XCTAssertTrue(score.notes.contains("no sleep recorded"))
    }

    func testRecoveryWithoutAnyDataIsZeroAndExplained() {
        let score = HistoryMetrics.recovery([], day: Self.endDay)
        XCTAssertEqual(score.score, 0)
        XCTAssertEqual(score.hrv, 0)
        XCTAssertEqual(score.restingHR, 0)
        XCTAssertEqual(score.sleep, 0)
        XCTAssertTrue(score.notes.contains("no HRV data for this day"))
        XCTAssertTrue(score.notes.contains("no sleep recorded"))
    }

    func testRecoveryWithInsufficientBaselineUsesFifty() {
        let records = [hrv(Self.endDay, 0, 60), hrv("2026-12-10", 0, 40)]
        let score = HistoryMetrics.recovery(records, day: Self.endDay)
        XCTAssertEqual(score.hrv, 50)
        XCTAssertTrue(score.notes.contains("no HRV baseline yet"))
    }

    func testRecoveryScoreMatchesWeightedSum() {
        var records = baselinePlusToday(todayValue: 55)
        records.append(contentsOf: sleepN(Self.endDay, minutes: 300))
        records.append(hr(Self.endDay, 3, 0, 55))
        records.append(hr(Self.endDay, 10, 0, 60))

        let score = HistoryMetrics.recovery(records, day: Self.endDay)
        let weighted = score.hrv * 0.4 + score.restingHR * 0.2 + score.sleep * 0.4
        XCTAssertEqual(Double(score.score), weighted, accuracy: 1.01)
        XCTAssertTrue(score.score >= 0 && score.score <= 100)
    }

    func testRecoveryCustomWeights() {
        let records = baselinePlusToday(todayValue: 70) + sleepN(Self.endDay, minutes: 420)
        let score = HistoryMetrics.recovery(records, day: Self.endDay,
                                            weights: RecoveryWeights(hrv: 1, restingHR: 0, sleep: 0))
        XCTAssertEqual(Double(score.score), score.hrv, accuracy: 1.01)
    }

    func testRecoveryIsDeterministic() {
        let records = DemoFeed.allRecords(days: 7, seed: 3)[0x56] ?? []
        let first = HistoryMetrics.recovery(records, day: Self.endDay)
        let second = HistoryMetrics.recovery(records, day: Self.endDay)
        XCTAssertEqual(first, second)
    }

    func testDemoFeedProducesUsableRecovery() {
        let all = DemoFeed.allRecords(days: 14, seed: 12)
        let records = Array(all.values).flatMap { $0 }
        let score = HistoryMetrics.recovery(records, day: DemoFeed.defaultEndDay)
        XCTAssertTrue(score.score >= 0 && score.score <= 100)
        XCTAssertTrue(score.hrv >= 0 && score.hrv <= 100)
        XCTAssertTrue(score.restingHR >= 0 && score.restingHR <= 100)
        XCTAssertTrue(score.sleep >= 0 && score.sleep <= 100)
        XCTAssertFalse(score.notes.contains("no HRV data for this day"))
        XCTAssertNotNil(HistoryMetrics.daily(records, day: DemoFeed.defaultEndDay).sleep)
    }
}