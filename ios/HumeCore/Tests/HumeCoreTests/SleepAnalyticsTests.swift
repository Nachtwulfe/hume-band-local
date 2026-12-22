import XCTest
import HumeCore

final class SleepAnalyticsTests: XCTestCase {

    /// Build a decoded-equivalent sleep record without going through BCD, so
    /// timestamps (including second offsets) and stage lengths are explicit.
    private func block(_ timestamp: String, _ stages: [UInt8]) -> HistoryRecord {
        HistoryRecord(kind: .sleep, opcode: 0x53, timestamp: timestamp,
                      stageCount: stages.count, stages: stages)
    }

    private func stages(_ codes: [UInt8]) -> [UInt8] { codes }

    // MARK: - Timeline reconstruction

    func testDeduplicatesOverlappingBlocksFromRepeatedSyncs() throws {
        let night = Array(repeating: UInt8(2), count: 90)
            + Array(repeating: UInt8(3), count: 20)
            + Array(repeating: UInt8(5), count: 10)   // 120 minutes
        // Same night delivered again: overlapping prefix, identical values.
        let records = [
            block("2026-12-11T23:00:00", night),
            block("2026-12-11T23:00:00", Array(night.prefix(30))),
        ]
        let timeline = try XCTUnwrap(SleepAnalytics.timeline(records, day: "2026-12-11"))
        XCTAssertEqual(timeline.blockCount, 2)
        XCTAssertEqual(timeline.rawStageMinutes, 150)
        XCTAssertEqual(timeline.minutes.count, 120)
        XCTAssertEqual(timeline.duplicateMinutesRemoved, 30)
        XCTAssertEqual(timeline.stages, night)

        let detail = try XCTUnwrap(SleepAnalytics.detail(from: timeline))
        XCTAssertEqual(detail.asleepMinutes, 110)
        XCTAssertEqual(detail.awakeMinutes, 10)
        XCTAssertEqual(detail.remMinutes, 20)
        XCTAssertEqual(try XCTUnwrap(detail.efficiency), 91.7, accuracy: 0.05)
        XCTAssertEqual(detail.recordedStartClock, "23:00")
        XCTAssertEqual(detail.recordedEndClock, "00:59")
    }

    func testBlocksArePlacedInChronologicalOrder() throws {
        // Delivered out of order, as the real history sync does.
        let records = [
            block("2026-12-11T23:10:00", [3, 3]),
            block("2026-12-11T23:00:00", [1, 1]),
            block("2026-12-11T23:05:00", [2, 2]),
        ]
        let timeline = try XCTUnwrap(SleepAnalytics.timeline(records, day: "2026-12-11"))
        XCTAssertEqual(timeline.stages, [1, 1, 2, 2, 3, 3])
        XCTAssertEqual(timeline.sessions.count, 3)  // gaps at 23:02-23:04, 23:07-23:09
    }

    func testSecondOffsetsAlignToTheSameMinute() throws {
        let records = [
            block("2026-12-11T23:00:57", [2, 2, 2]),
            block("2026-12-11T23:00:00", [2, 2, 2]),  // same minutes, different seconds
        ]
        let timeline = try XCTUnwrap(SleepAnalytics.timeline(records, day: "2026-12-11"))
        XCTAssertEqual(timeline.minutes.count, 3)
        XCTAssertEqual(timeline.duplicateMinutesRemoved, 3)
        XCTAssertEqual(timeline.sessions.count, 1)
    }

    func testTimelineOnlyUsesBlocksStartingOnTheDay() throws {
        let records = [
            block("2026-12-11T23:00:00", [2, 2]),
            block("2026-12-12T01:00:00", [3, 3]),
        ]
        let timeline = try XCTUnwrap(SleepAnalytics.timeline(records, day: "2026-12-11"))
        XCTAssertEqual(timeline.stages, [2, 2])
        XCTAssertNil(SleepAnalytics.timeline(records, day: "2026-12-10"))
    }

    func testFirmwareEpochAndEmptyInputAreIgnored() {
        XCTAssertNil(SleepAnalytics.timeline([block("2026-07-07T23:00:00", [1, 2])], day: "2026-07-07"))
        XCTAssertNil(SleepAnalytics.timeline([], day: "2026-12-11"))
        XCTAssertNil(SleepAnalytics.detail([], day: "2026-12-11"))
    }

    // MARK: - Night detail

    func testAwakeningsAreWakeAfterSleepOnsetBouts() throws {
        // 2 min awake before sleep, a 3-min awakening, 2 min awake at the end.
        let codes: [UInt8] = [5, 5, 2, 2, 5, 5, 5, 2, 2, 3, 3, 3, 3, 3, 5, 5]
        let detail = try XCTUnwrap(SleepAnalytics.detail([block("2026-12-11T23:00:00", codes)], day: "2026-12-11"))
        XCTAssertEqual(detail.recordedMinutes, 16)
        XCTAssertEqual(detail.asleepMinutes, 9)
        XCTAssertEqual(detail.awakeMinutes, 7)
        XCTAssertEqual(detail.awakenings, 1)
        XCTAssertEqual(detail.longAwakenings, 0)
        XCTAssertEqual(detail.wakeAfterSleepOnsetMinutes, 3)
        XCTAssertEqual(detail.longestAwakeBoutMinutes, 3)
        XCTAssertEqual(detail.longestSleepStretchMinutes, 7)
        XCTAssertEqual(detail.remPeriods, 1)
        XCTAssertEqual(detail.remBouts, 1)
        XCTAssertEqual(detail.remLatencyMinutes, 7)
        XCTAssertEqual(detail.sleepOnsetClock, "23:02")
        XCTAssertEqual(detail.finalWakeClock, "23:13")
        XCTAssertEqual(try XCTUnwrap(detail.remShare), 55.6, accuracy: 0.05)
        XCTAssertEqual(try XCTUnwrap(detail.awakeShare), 43.8, accuracy: 0.05)
        XCTAssertEqual(try XCTUnwrap(detail.efficiency), 56.2, accuracy: 0.05)
    }

    func testLongAwakeningsNeedFiveMinutes() throws {
        let codes: [UInt8] = [2, 2] + Array(repeating: 5, count: 6) + [2, 2] + [5] + [2]
        let detail = try XCTUnwrap(SleepAnalytics.detail([block("2026-12-11T23:00:00", codes)], day: "2026-12-11"))
        XCTAssertEqual(detail.awakenings, 2)
        XCTAssertEqual(detail.longAwakenings, 1)
        XCTAssertEqual(detail.wakeAfterSleepOnsetMinutes, 7)
    }

    func testGapsNeverBecomeAwakeningsOrREMPeriods() throws {
        let records = [
            block("2026-12-11T23:00:00", [2, 2, 5, 5]),
            block("2026-12-12T03:00:00", [5, 5, 2, 2]),
        ]
        let detail = try XCTUnwrap(SleepAnalytics.detail(records, day: "2026-12-11"))
        XCTAssertEqual(detail.sessionCount, 1)  // second block belongs to the next day
        XCTAssertEqual(detail.awakenings, 0)
        XCTAssertEqual(detail.longestSleepStretchMinutes, 2)
        XCTAssertEqual(detail.recordedEndClock, "23:03")

        let sameDay = [
            block("2026-12-11T23:00:00", [2, 2, 5, 5]),
            block("2026-12-11T23:10:00", [5, 5, 2, 2]),
        ]
        let split = try XCTUnwrap(SleepAnalytics.detail(sameDay, day: "2026-12-11"))
        XCTAssertEqual(split.sessionCount, 2)
        XCTAssertEqual(split.awakenings, 0)
        XCTAssertEqual(split.wakeAfterSleepOnsetMinutes, 0)
    }

    func testREMPeriodsIgnoreSingleMinuteFlips() throws {
        let codes: [UInt8] = [2, 2, 2, 3, 2, 2, 3, 3, 3, 3, 3, 2]
        let detail = try XCTUnwrap(SleepAnalytics.detail([block("2026-12-11T23:00:00", codes)], day: "2026-12-11"))
        XCTAssertEqual(detail.remBouts, 2)
        XCTAssertEqual(detail.remPeriods, 1)
        XCTAssertEqual(detail.remMinutes, 6)
        XCTAssertEqual(detail.remLatencyMinutes, 3)
    }

    func testNoREMMeansNoLatencyAndNoPeriods() throws {
        let detail = try XCTUnwrap(SleepAnalytics.detail(
            [block("2026-12-11T23:00:00", [1, 2, 2, 5, 2])], day: "2026-12-11"))
        XCTAssertNil(detail.remLatencyMinutes)
        XCTAssertEqual(detail.remPeriods, 0)
        XCTAssertEqual(detail.remShare, 0)
        XCTAssertEqual(detail.deepMinutes, 1)
        XCTAssertEqual(detail.lightMinutes, 3)
        XCTAssertEqual(try XCTUnwrap(detail.deepShare), 25, accuracy: 0.01)
    }

    func testUnknownStageCodesAreCountedButNotAsleep() throws {
        let detail = try XCTUnwrap(SleepAnalytics.detail(
            [block("2026-12-11T23:00:00", [2, 0, 9, 5])], day: "2026-12-11"))
        XCTAssertEqual(detail.unknownMinutes, 2)
        XCTAssertEqual(detail.asleepMinutes, 1)
        XCTAssertEqual(detail.recordedMinutes, 4)
        XCTAssertEqual(try XCTUnwrap(detail.efficiency), 25, accuracy: 0.01)
    }

    func testDetailAgreesWithRawNightTotalsWhenThereAreNoDuplicates() throws {
        let codes: [UInt8] = [1, 1, 2, 2, 2, 3, 5, 5, 3, 2]
        let records = [block("2026-12-11T23:00:00", codes)]
        let night = try XCTUnwrap(HistoryMetrics.sleepNights(records).first)
        let detail = try XCTUnwrap(SleepAnalytics.detail(records, day: "2026-12-11"))
        XCTAssertEqual(detail.asleepMinutes, night.totalMinutes)
        XCTAssertEqual(detail.awakeMinutes, night.awakeMinutes)
        XCTAssertEqual(detail.deepMinutes, night.deepMinutes)
        XCTAssertEqual(detail.lightMinutes, night.lightMinutes)
        XCTAssertEqual(detail.remMinutes, night.remMinutes)
        XCTAssertEqual(detail.efficiency, night.efficiency)
        XCTAssertEqual(detail.duplicateMinutesRemoved, 0)
    }

    // MARK: - Formatting and averages

    func testDurationFormatting() {
        XCTAssertEqual(SleepAnalytics.duration(0), "0m")
        XCTAssertEqual(SleepAnalytics.duration(45), "45m")
        XCTAssertEqual(SleepAnalytics.duration(120), "2h")
        XCTAssertEqual(SleepAnalytics.duration(432), "7h 12m")
        XCTAssertEqual(SleepAnalytics.duration(-5), "0m")
    }

    func testAveragesSkipNightsWithoutSleep() throws {
        let a = try XCTUnwrap(SleepAnalytics.detail(
            [block("2026-12-11T23:00:00", [2, 2, 5, 2, 3, 3, 3, 3, 3, 2])], day: "2026-12-11"))
        let b = try XCTUnwrap(SleepAnalytics.detail(
            [block("2026-12-12T23:00:00", [1, 1, 1, 2, 2, 2, 2, 5, 5, 5, 2])], day: "2026-12-12"))
        let averages = try XCTUnwrap(SleepAnalytics.averages([a, b]))
        XCTAssertEqual(averages.nights, 2)
        XCTAssertEqual(averages.asleepMinutes, 8.5, accuracy: 0.01)
        XCTAssertEqual(averages.awakenings, 1, accuracy: 0.01)  // a: 1 bout, b: 1 bout -> 1
        XCTAssertEqual(try XCTUnwrap(averages.efficiency), 81.4, accuracy: 0.05)
        XCTAssertNil(SleepAnalytics.averages([]))
    }

    func testDemoFeedProducesUsableSleepDetails() throws {
        let sleepRecords = DemoFeed.allRecords(days: 7, seed: 4)[0x53] ?? []
        let nights = HistoryMetrics.sleepNights(sleepRecords)
        XCTAssertFalse(nights.isEmpty)
        let details = SleepAnalytics.details(sleepRecords, days: nights.map(\.date))
        XCTAssertEqual(details.count, nights.count)
        XCTAssertTrue(details.allSatisfy { $0.asleepMinutes > 0 && $0.recordedMinutes > 0 })
        XCTAssertNotNil(SleepAnalytics.averages(details))
        let single = sleepRecords.compactMap { SleepAnalytics.detail(sleepRecords, day: HumeDate.dayPrefix($0.timestamp)) }
        XCTAssertFalse(single.isEmpty)
    }
}
