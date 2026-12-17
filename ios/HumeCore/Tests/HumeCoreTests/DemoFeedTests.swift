import XCTest
import HumeCore

final class DemoFeedTests: XCTestCase {

    func testLiveFrameLayoutAndDecoding() throws {
        let frame = DemoFeed.liveFrame(type: 3, heartRate: 68, spo2: 99, hrv: 50,
                                       stress: 25, systolic: 125, diastolic: 82,
                                       temperatureTenths: 360)
        XCTAssertEqual(Array(frame), [0x28, 3, 68, 99, 50, 25, 125, 82, 0x68, 0x01])
        let reading = try XCTUnwrap(LiveMeasurement.decode(frame))
        XCTAssertEqual(reading.type, 3)
        XCTAssertEqual(reading.typeName, "SpO2")
        XCTAssertEqual(reading.heartRate, 68)
        XCTAssertEqual(reading.spo2, 99)
        XCTAssertEqual(reading.hrv, 50)
        XCTAssertEqual(reading.stress, 25)
        XCTAssertEqual(reading.systolic, 125)
        XCTAssertEqual(reading.diastolic, 82)
        XCTAssertEqual(reading.temperatureTenths, 360)
        XCTAssertEqual(reading.temperatureC, 36.0, accuracy: 0.01)
    }

    func testLivePacketsAreDeterministic() {
        XCTAssertEqual(DemoFeed.livePackets(count: 100, seed: 77),
                       DemoFeed.livePackets(count: 100, seed: 77))
        XCTAssertNotEqual(DemoFeed.livePackets(count: 100, seed: 77),
                          DemoFeed.livePackets(count: 100, seed: 78))
        XCTAssertEqual(DemoFeed.livePackets(count: 100, seed: 77).count, 100)
        XCTAssertEqual(DemoFeed.livePackets(count: 0, seed: 77).count, 0)
    }

    func testLivePacketsCycleTypes() {
        let packets = DemoFeed.livePackets(count: 80, seed: 5)
        XCTAssertEqual(packets.count, 80)
        XCTAssertEqual(packets.map { $0[1] }.prefix(8), [2, 3, 4, 1, 2, 3, 4, 1])
        XCTAssertEqual(Set(packets.map { $0[1] }), [1, 2, 3, 4])
    }

    func testLiveReadingsMatchPackets() throws {
        let packets = DemoFeed.livePackets(count: 40, seed: 13)
        let readings = DemoFeed.liveReadings(count: 40, seed: 13)
        XCTAssertEqual(readings.count, packets.count)
        XCTAssertEqual(readings.map(\.raw), packets)
        for reading in readings {
            XCTAssertEqual(LiveMeasurement.decode(reading.raw), reading)
        }
        XCTAssertTrue(readings.contains { $0.isOffWrist })
    }

    func testDemoHistoryPacketsAreDeterministic() {
        let a = DemoFeed.packets(opcode: 0x55, days: 3, seed: 99)
        let b = DemoFeed.packets(opcode: 0x55, days: 3, seed: 99)
        let c = DemoFeed.packets(opcode: 0x55, days: 3, seed: 100)
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, c)
        XCTAssertEqual(a.count, DemoFeed.packets(opcode: 0x55, days: 3, seed: 99).count)
    }

    func testDemoRecordsAreDeterministic() {
        XCTAssertEqual(DemoFeed.records(opcode: 0x56, days: 4, seed: 123),
                       DemoFeed.records(opcode: 0x56, days: 4, seed: 123))
        XCTAssertNotEqual(DemoFeed.records(opcode: 0x56, days: 4, seed: 123),
                          DemoFeed.records(opcode: 0x56, days: 4, seed: 124))
        XCTAssertEqual(DemoFeed.records(opcode: 0x56, days: 4, seed: 123).count,
                       DemoFeed.records(opcode: 0x56, days: 4, seed: 123).count)
    }

    func testRoundTripEveryTypeWithSmallBatches() {
        let opcodes: [UInt8] = [0x51, 0x52, 0x53, 0x55, 0x56, 0x66, 0x65]
        for opcode in opcodes {
            for batch in [1, 7, 40] {
                let packets = DemoFeed.packets(opcode: opcode, days: 2, seed: 31,
                                               packetsPerBatch: batch)
                let download = HistoryDownloader.decode(packets: packets, opcode: opcode)
                let expected = DemoFeed.records(opcode: opcode, days: 2, seed: 31)
                XCTAssertTrue(download.completed, "opcode \(opcode) batch \(batch)")
                XCTAssertEqual(download.records.count, expected.count,
                               "opcode \(opcode) batch \(batch)")
                XCTAssertEqual(download.records.map(\.timestamp), expected.map(\.timestamp),
                               "opcode \(opcode) batch \(batch)")
            }
        }
    }

    func testTotalsBatchesUseRecordStride() {
        let packets = DemoFeed.packets(opcode: 0x51, days: 45, seed: 4, packetsPerBatch: 40)
        let dataPackets = packets.filter { $0.count != 2 || $0[1] != 0xFF }
        XCTAssertEqual(dataPackets.count, 2)  // 40 + 5, with the terminator appended
        XCTAssertEqual(dataPackets[0].count, 40 * 26)
        XCTAssertEqual(dataPackets[1].count, 5 * 26 + 2)
        XCTAssertEqual(dataPackets.last?.suffix(2), Data([0x51, 0xFF]))
    }

    func testHRBatchesUseStride10() {
        let packets = DemoFeed.packets(opcode: 0x55, days: 3, seed: 4, packetsPerBatch: 40)
        let dataPackets = packets.filter { $0.count != 2 || $0[1] != 0xFF }
        XCTAssertEqual(dataPackets.first?.count, 400)
        XCTAssertEqual(dataPackets.count, 11)  // 432 records / 40
        XCTAssertEqual(packets.last, Data([0x55, 0xFF]))  // standalone for non-totals
    }

    func testSleepPacketsAreSingleBlocks() {
        let packets = DemoFeed.packets(opcode: 0x53, days: 2, seed: 4)
        let dataPackets = packets.filter { $0.count != 2 || $0[1] != 0xFF }
        XCTAssertFalse(dataPackets.isEmpty)
        XCTAssertTrue(dataPackets.allSatisfy { $0.count == 130 })
        XCTAssertEqual(packets.last, Data([0x53, 0xFF]))
    }

    func testSleepOverrideProducesExactNight() {
        let records = DemoFeed.records(opcode: 0x53, days: 1, seed: 31, sleepMinutesToday: 480)
        XCTAssertEqual(records.count, 4)
        let nights = HistoryMetrics.sleepNights(records)
        XCTAssertEqual(nights.first?.totalMinutes, 480)
        XCTAssertEqual(nights.first?.blocks, 4)

        let download = HistoryDownloader.decode(
            packets: DemoFeed.packets(for: records),
            opcode: 0x53
        )
        XCTAssertEqual(download.records.count, 4)
    }

    func testEmptyRecordsProduceOnlyTerminator() {
        XCTAssertEqual(DemoFeed.packets(for: []), [Data([0x55, 0xFF])])
        XCTAssertEqual(DemoFeed.packets(for: [], terminatorPlacement: .appended),
                       [Data([0x55, 0xFF])])
    }

    func testAllRecordTypesArePresent() {
        let all = DemoFeed.allRecords(days: 3, seed: 17)
        XCTAssertEqual(all.keys.sorted(), [0x51, 0x52, 0x53, 0x55, 0x56, 0x65, 0x66])
        for opcode in all.keys {
            XCTAssertFalse(all[opcode]?.isEmpty ?? true, "opcode \(opcode) empty")
        }
        XCTAssertEqual(all[0x51]?.count, 3)  // one totals per day
        XCTAssertEqual(all[0x52]?.count, 12) // four step records per day
        XCTAssertGreaterThanOrEqual(all[0x53]?.count ?? 0, 4)
        XCTAssertTrue((all[0x53] ?? []).allSatisfy { ($0.stageCount ?? 0) <= 120 })
    }

    func testDifferentSeedsChangeTotals() {
        let a = DemoFeed.records(opcode: 0x51, days: 3, seed: 1)
        let b = DemoFeed.records(opcode: 0x51, days: 3, seed: 2)
        XCTAssertNotEqual(a.map(\.steps), b.map(\.steps))
        XCTAssertEqual(a.count, b.count)
    }

    func testDemoDownloadIsComplete() {
        let download = DemoFeed.download(opcode: 0x56, days: 3, seed: 8)
        XCTAssertTrue(download.completed)
        XCTAssertEqual(download.records.count, DemoFeed.records(opcode: 0x56, days: 3, seed: 8).count)
        XCTAssertEqual(download.dataPackets, DemoFeed.packets(opcode: 0x56, days: 3, seed: 8).count - 1)
    }

    func testDemoLiveOffWristMode() {
        let frames = DemoFeed.livePackets(count: 20, seed: 3, wearing: false)
        XCTAssertEqual(frames.count, 20)
        XCTAssertTrue(frames.allSatisfy { $0[2] == 0 && $0[3] == 0 && $0[4] == 0 })
        let readings = DemoFeed.liveReadings(count: 20, seed: 3, wearing: false)
        XCTAssertTrue(readings.allSatisfy { $0.isOffWrist })
        XCTAssertTrue(readings.allSatisfy { $0.isValid })
    }
}
