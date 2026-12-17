import XCTest
import HumeCore

final class HistoryDecoderTests: XCTestCase {

    // MARK: - Daily totals

    func testTotalsStride26ParsesAllFields() throws {
        let packet = TestRecordFactory.totals(steps: 8123, exercise: 3600, distance: 567,
                                              calories: 2150, goal: 100, active: 45,
                                              stride: 26)
        let records = TotalsDecoder.records(packet)
        XCTAssertEqual(records.count, 1)
        let record = try XCTUnwrap(records.first)
        XCTAssertEqual(record.kind, .totals)
        XCTAssertEqual(record.opcode, 0x51)
        XCTAssertTrue(record.dateOnly)
        XCTAssertEqual(record.timestamp, "2026-12-10")
        XCTAssertEqual(record.steps, 8123)
        XCTAssertEqual(record.exerciseSeconds, 3600)
        XCTAssertEqual(try XCTUnwrap(record.distanceKm), 5.67, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(record.caloriesKcal), 21.5, accuracy: 0.001)
        XCTAssertEqual(record.goal, 100)
        XCTAssertEqual(record.activeMinutes, 45)
        XCTAssertEqual(record.raw, packet)
    }

    func testTotalsStride27UsesU16GoalAndShiftedActiveMinutes() throws {
        let packet = TestRecordFactory.totals(steps: 8123, exercise: 3600, distance: 567,
                                              calories: 2150, goal: 2000, active: 45,
                                              stride: 27)
        XCTAssertEqual(packet.count, 27)
        let records = TotalsDecoder.records(packet)
        XCTAssertEqual(records.count, 1)
        let record = try XCTUnwrap(records.first)
        XCTAssertEqual(record.goal, 2000)
        XCTAssertEqual(record.activeMinutes, 45)
        XCTAssertEqual(record.steps, 8123)
        XCTAssertEqual(try XCTUnwrap(record.distanceKm), 5.67, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(record.caloriesKcal), 21.5, accuracy: 0.001)
    }

    func testTotalsStrideInferenceMatchesVendorRule() {
        XCTAssertEqual(TotalsDecoder.stride(forPacket: Data(count: 26)), 26)
        XCTAssertEqual(TotalsDecoder.stride(forPacket: Data(count: 27)), 27)
        XCTAssertEqual(TotalsDecoder.stride(forPacket: Data(count: 52)), 26)
        XCTAssertEqual(TotalsDecoder.stride(forPacket: Data(count: 54)), 27)
        XCTAssertEqual(TotalsDecoder.stride(forPacket: Data(count: 78)), 26)
        XCTAssertEqual(TotalsDecoder.stride(forPacket: Data(count: 53)), 27)  // 53 is not a multiple of 26
        XCTAssertEqual(TotalsDecoder.stride(forPacket: Data(count: 27 * 5)), 27)
    }

    func testTotalsPacketWithTwoRecords() throws {
        let packet = TestRecordFactory.concat(
            TestRecordFactory.totals(steps: 1000, stride: 26, day: 10),
            TestRecordFactory.totals(steps: 2000, stride: 26, day: 11)
        )
        XCTAssertEqual(packet.count, 52)
        let records = TotalsDecoder.records(packet)
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records.compactMap(\.steps), [1000, 2000])
        XCTAssertEqual(records.map(\.timestamp), ["2026-12-10", "2026-12-11"])
    }

    // MARK: - Steps

    func testStepsStride25ParsesSeriesAndValues() throws {
        let series: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]
        let packet = TestRecordFactory.steps(steps: 1234, kcal: 2150, km: 567, series: series)
        let records = StepsDecoder.records(packet)
        XCTAssertEqual(records.count, 1)
        let record = try XCTUnwrap(records.first)
        XCTAssertEqual(record.kind, .steps)
        XCTAssertEqual(record.opcode, 0x52)
        XCTAssertEqual(record.timestamp, "2026-12-11T09:00:00")
        XCTAssertEqual(record.steps, 1234)
        XCTAssertEqual(try XCTUnwrap(record.caloriesKcal), 21.5, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(record.distanceKm), 5.67, accuracy: 0.001)
        XCTAssertEqual(record.stepSeries, series)
        XCTAssertEqual(record.stepSeries?.count, 10)
    }

    // MARK: - HR / HRV / SpO2 / temperature

    func testHeartRateStride10() throws {
        let packet = TestRecordFactory.concat(
            TestRecordFactory.hr(61, hour: 9),
            TestRecordFactory.hr(62, hour: 9, minute: 10),
            TestRecordFactory.hr(60, hour: 9, minute: 20)
        )
        let records = HeartRateDecoder.records(packet)
        XCTAssertEqual(records.count, 3)
        XCTAssertEqual(records.map { $0.value }, [61, 62, 60])
        XCTAssertEqual(records.map(\.timestamp), [
            "2026-12-11T09:00:00",
            "2026-12-11T09:10:00",
            "2026-12-11T09:20:00",
        ])
        XCTAssertTrue(records.allSatisfy { $0.kind == .hr && $0.opcode == 0x55 })
    }

    func testHRVStride15ParsesAllFields() throws {
        let packet = TestRecordFactory.hrv(hrv: 45, vascularAge: 30, heartRate: 66,
                                           stress: 12, sys: 119, dia: 77)
        let records = HRVDecoder.records(packet)
        XCTAssertEqual(records.count, 1)
        let record = try XCTUnwrap(records.first)
        XCTAssertEqual(record.kind, .hrv)
        XCTAssertEqual(record.opcode, 0x56)
        XCTAssertEqual(record.hrv, 45)
        XCTAssertEqual(record.vascularAge, 30)
        XCTAssertEqual(record.heartRate, 66)
        XCTAssertEqual(record.stress, 12)
        XCTAssertEqual(record.bpSys, 119)
        XCTAssertEqual(record.bpDia, 77)
        XCTAssertEqual(record.bloodPressure?.sys, 119)
        XCTAssertEqual(record.timestamp, "2026-12-11T08:00:00")
    }

    func testHRVZeroBloodPressureIsSkippedByTheModel() throws {
        let record = try XCTUnwrap(HRVDecoder.records(
            TestRecordFactory.hrv(hrv: 45, sys: 0, dia: 0)
        ).first)
        XCTAssertEqual(record.bpSys, 0)  // raw zero = firmware sent nothing
        XCTAssertEqual(record.bpDia, 0)
        XCTAssertNil(record.bloodPressure)  // the model skips zero pairs
    }

    func testSpO2Stride10() throws {
        let packet = TestRecordFactory.concat(
            TestRecordFactory.spo2(98),
            TestRecordFactory.spo2(97, hour: 9, minute: 30),
            TestRecordFactory.spo2(99, hour: 10)
        )
        let records = SpO2Decoder.records(packet)
        XCTAssertEqual(records.count, 3)
        XCTAssertEqual(records.map { $0.value }, [98, 97, 99])
        XCTAssertEqual(records.map(\.timestamp).last, "2026-12-11T10:00:00")
        XCTAssertTrue(records.allSatisfy { $0.kind == .spo2 })
    }

    func testTemperatureStride11UsesLittleEndianTenths() throws {
        let packet = TestRecordFactory.concat(
            TestRecordFactory.temp(341),
            TestRecordFactory.temp(350, hour: 10),
            TestRecordFactory.temp(333, hour: 10, minute: 5)
        )
        let records = TemperatureDecoder.records(packet)
        XCTAssertEqual(records.count, 3)
        XCTAssertEqual(records.map { $0.value }, [341, 350, 333])
        XCTAssertEqual(records.map(\.valueCelsius), [34.1, 35.0, 33.3])
        XCTAssertEqual(records.map(\.timestamp).last, "2026-12-11T10:05:00")
        XCTAssertTrue(records.allSatisfy { $0.kind == .temperature && $0.opcode == 0x65 })
    }

    // MARK: - Sleep

    func testSleepBlockCountsStages() throws {
        let stages: [UInt8] = [2, 2, 1, 1, 3, 3, 5, 2, 2, 1]
        let packet = TestRecordFactory.sleepBlock(stages: stages)
        XCTAssertEqual(packet.count, 130)

        let block = try XCTUnwrap(SleepDecoder.block(packet))
        XCTAssertEqual(block.count, 10)
        XCTAssertEqual(block.stages, stages)
        XCTAssertEqual(block.deepMinutes, 3)
        XCTAssertEqual(block.lightMinutes, 4)
        XCTAssertEqual(block.remMinutes, 2)
        XCTAssertEqual(block.awakeMinutes, 1)
        XCTAssertEqual(block.asleepMinutes, 9)
        XCTAssertEqual(block.timestamp, "2026-12-11T23:00:00")

        let record = try XCTUnwrap(SleepDecoder.records(packet).first)
        XCTAssertEqual(record.kind, .sleep)
        XCTAssertEqual(record.stageCount, 10)
        XCTAssertEqual(record.deepMinutes, 3)
        XCTAssertEqual(record.lightMinutes, 4)
        XCTAssertEqual(record.remMinutes, 2)
        XCTAssertEqual(record.awakeMinutes, 1)
        XCTAssertEqual(record.raw, packet)
    }

    func testSleepBlockRequiresExactly130Bytes() {
        XCTAssertNil(SleepDecoder.block(Data(count: 129)))
        XCTAssertNil(SleepDecoder.block(Data(count: 131)))
        XCTAssertNil(SleepDecoder.block(Data(count: 0)))
    }

    func testSleepBlockRejectsImpossibleStageCount() {
        var packet = TestRecordFactory.sleepBlock(stages: Array(repeating: 2, count: 10))
        packet[9] = 200
        XCTAssertNil(SleepDecoder.block(packet))
    }

    func testSleepConcatenatedBlocksInOnePacket() throws {
        let first = TestRecordFactory.sleepBlock(stages: Array(repeating: 2, count: 5), day: 11)
        let second = TestRecordFactory.sleepBlock(
            stages: [1, 1, 3, 5, 2],
            day: 11,
            hour: 23
        )
        let records = SleepDecoder.records(TestRecordFactory.concat(first, second))
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records.map(\.deepMinutes), [0, 2])
        XCTAssertEqual(records.map(\.remMinutes), [0, 1])
        XCTAssertEqual(records.map(\.awakeMinutes), [0, 1])
    }

    // MARK: - Timestamps / dispatcher

    func testInvalidBCDTimestampIsDropped() {
        var bytes = [UInt8](repeating: 0, count: 10)
        bytes[0] = 0x55
        bytes[3] = 0x26       // 2026
        bytes[4] = 0xFF       // invalid month
        bytes[5] = 0x0B       // 11
        bytes[6] = 0x09
        bytes[7] = 0x00
        bytes[8] = 0x00
        bytes[9] = 70
        XCTAssertTrue(HeartRateDecoder.records(Data(bytes)).isEmpty)
        XCTAssertNil(SleepDecoder.block(Data(bytes)))
    }

    func testDispatcherRoutesByOpcode() throws {
        let hr = TestRecordFactory.hr(72)
        let hrv = TestRecordFactory.hrv()
        let spo2 = TestRecordFactory.spo2(99)
        let temp = TestRecordFactory.temp(341)
        let steps = TestRecordFactory.steps()
        let totals = TestRecordFactory.totals()

        XCTAssertEqual(HistoryRecordDecoder.records(hr, opcode: 0x55).count, 1)
        XCTAssertEqual(HistoryRecordDecoder.records(hrv, opcode: 0x56).count, 1)
        XCTAssertEqual(HistoryRecordDecoder.records(spo2, opcode: 0x66).count, 1)
        XCTAssertEqual(HistoryRecordDecoder.records(temp, opcode: 0x65).count, 1)
        XCTAssertEqual(HistoryRecordDecoder.records(steps, opcode: 0x52).count, 1)
        XCTAssertEqual(HistoryRecordDecoder.records(totals, opcode: 0x51).count, 1)
        XCTAssertEqual(HistoryRecordDecoder.records(hr, opcode: 0x56).count, 0)
        XCTAssertEqual(HistoryRecordDecoder.records(Data([0x99, 1, 2, 3]), opcode: 0x99).count, 0)
    }

    func testSleepDispatcherSplitsConcatenatedBlocks() throws {
        let packet = TestRecordFactory.concat(
            TestRecordFactory.sleepBlock(stages: Array(repeating: 1, count: 120)),
            TestRecordFactory.sleepBlock(stages: Array(repeating: 3, count: 7))
        )
        let records = try XCTUnwrap(HistoryRecordDecoder.records(packet, opcode: 0x53))
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records.map(\.deepMinutes), [120, 0])
        XCTAssertEqual(records.map(\.remMinutes), [0, 7])
    }
}