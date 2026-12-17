import XCTest
import HumeCore

final class HistoryAccumulatorTests: XCTestCase {

    private func drain(_ packets: [Data], opcode: UInt8,
                       continueEvery: Int = 50) -> HistoryAccumulator {
        var accumulator = HistoryAccumulator(opcode: opcode, continueEvery: continueEvery)
        for packet in packets {
            _ = accumulator.feed(packet)
        }
        return accumulator
    }

    func testTotalsRoundTripFromDemoPackets() {
        let packets = DemoFeed.packets(opcode: 0x51, days: 3, seed: 5)
        let download = HistoryDownloader.decode(packets: packets, opcode: 0x51)
        let expected = DemoFeed.records(opcode: 0x51, days: 3, seed: 5)

        XCTAssertTrue(download.completed)
        XCTAssertEqual(download.records.count, expected.count)
        XCTAssertEqual(download.dataPackets, packets.count - 1)
        XCTAssertEqual(download.records.map(\.steps), expected.compactMap(\.steps))
        XCTAssertEqual(download.records.map(\.timestamp), expected.map(\.timestamp))
        XCTAssertEqual(try? XCTUnwrap(download.records.first)?.steps, expected.first?.steps)
    }

    func testRoundTripEveryHistoryType() {
        let opcodes: [UInt8] = [0x51, 0x52, 0x53, 0x55, 0x56, 0x66, 0x65]
        for opcode in opcodes {
            let packets = DemoFeed.packets(opcode: opcode, days: 2, seed: 11)
            let download = HistoryDownloader.decode(packets: packets, opcode: opcode)
            let expected = DemoFeed.records(opcode: opcode, days: 2, seed: 11)

            XCTAssertTrue(download.completed, "opcode \(opcode) should complete")
            XCTAssertEqual(download.records.count, expected.count,
                           "opcode \(opcode) record count")
            XCTAssertEqual(download.records.map(\.timestamp), expected.map(\.timestamp),
                           "opcode \(opcode) timestamps")
            XCTAssertEqual(download.records.first?.raw, expected.first?.raw,
                           "opcode \(opcode) first raw bytes")
        }
    }

    func testAppendedAndStandaloneTerminatorsAgree() {
        for opcode in [UInt8]([0x51, 0x52, 0x53, 0x55, 0x56, 0x66, 0x65]) {
            let appended = HistoryDownloader.decode(
                packets: DemoFeed.packets(opcode: opcode, days: 2, seed: 3,
                                         terminatorPlacement: .appended),
                opcode: opcode
            )
            let standalone = HistoryDownloader.decode(
                packets: DemoFeed.packets(opcode: opcode, days: 2, seed: 3,
                                         terminatorPlacement: .standalone),
                opcode: opcode
            )
            XCTAssertEqual(appended.records.count, standalone.records.count,
                           "opcode \(opcode) counts")
            XCTAssertEqual(appended.records.map { $0.raw }, standalone.records.map { $0.raw},
                           "opcode \(opcode) records")
            XCTAssertTrue(appended.completed)
            XCTAssertTrue(standalone.completed)
        }
    }

    func testTotalsDefaultTerminatorIsAppended() {
        let packets = DemoFeed.packets(opcode: 0x51, days: 1)
        XCTAssertEqual(packets.last?.suffix(2), Data([0x51, 0xFF]))
        let download = HistoryDownloader.decode(packets: packets, opcode: 0x51)
        XCTAssertTrue(download.completed)
        XCTAssertGreaterThan(download.records.count, 0)
    }

    func testContinueEveryFiftyDataPackets() {
        let packets = DemoFeed.packets(opcode: 0x55, days: 14, seed: 1, packetsPerBatch: 40)
        var accumulator = HistoryAccumulator(opcode: 0x55, continueEvery: 50)
        var prompts = 0

        for packet in packets {
            let result = accumulator.feed(packet)
            prompts += result.continueFrames.count
            if result.completed { break }
        }

        // 14 days x 144 ten-minute HR records = 2016 records -> 51 packets.
        XCTAssertEqual(accumulator.packetCount, 51)
        XCTAssertEqual(prompts, 1, "one prompt at packet 50")
        XCTAssertEqual(accumulator.continuesSent, 1)
        XCTAssertEqual(accumulator.records.count, DemoFeed.records(opcode: 0x55, days: 14, seed: 1).count)
        XCTAssertTrue(accumulator.isComplete)
    }

    func testContinueFrameIsModeTwoForTheOpcode() {
        let packets = DemoFeed.packets(opcode: 0x55, days: 2, seed: 1, packetsPerBatch: 1)
        var accumulator = HistoryAccumulator(opcode: 0x55, continueEvery: 1)
        var sawContinue: Data?

        for packet in packets {
            let result = accumulator.feed(packet)
            if let frame = result.continueFrames.first {
                sawContinue = frame
                XCTAssertEqual(frame[0], 0x55)
                XCTAssertEqual(frame[1], 2)
                break
            }
            if result.completed { break }
        }
        XCTAssertNotNil(sawContinue)
    }

    func testIdleCheckPromptsOnlyAfterTimeout() {
        var accumulator = HistoryAccumulator(opcode: 0x55, continueEvery: 50, idleTimeout: 1.5)
        let start = Date(timeIntervalSince1970: 1_000_000)

        _ = accumulator.feed(TestRecordFactory.hr(), now: start)
        XCTAssertNil(accumulator.idleCheck(now: start))
        XCTAssertNil(accumulator.idleCheck(now: start.addingTimeInterval(1.4)))

        let frame = accumulator.idleCheck(now: start.addingTimeInterval(1.5))
        XCTAssertNotNil(frame)
        XCTAssertEqual(frame?[0], 0x55)
        XCTAssertEqual(frame?[1], 2)
        XCTAssertEqual(accumulator.continuesSent, 1)

        XCTAssertNil(accumulator.idleCheck(now: start.addingTimeInterval(1.6)))
        XCTAssertNotNil(accumulator.idleCheck(now: start.addingTimeInterval(3.6)))
        XCTAssertEqual(accumulator.continuesSent, 2)
    }

    func testTerminatorCompletesAndIgnoresLaterPackets() {
        let packets = DemoFeed.packets(opcode: 0x55, days: 1, seed: 2)
        guard let terminatorIndex = packets.firstIndex(where: { $0.count == 2 && $0[1] == 0xFF }) else {
            return XCTFail("missing terminator")
        }

        var accumulator = HistoryAccumulator(opcode: 0x55)
        for packet in packets[..<terminatorIndex] {
            _ = accumulator.feed(packet)
        }
        XCTAssertFalse(accumulator.isComplete)

        let result = accumulator.feed(packets[terminatorIndex])
        XCTAssertTrue(result.completed)
        XCTAssertTrue(accumulator.isComplete)

        let before = accumulator.records.count
        let packetsBefore = accumulator.packetCount
        let lastRaw = accumulator.records.last?.raw
        let extra = accumulator.feed(TestRecordFactory.hr(99))
        XCTAssertTrue(extra.records.isEmpty)
        XCTAssertEqual(accumulator.records.count, before)
        XCTAssertEqual(accumulator.packetCount, packetsBefore)
        XCTAssertEqual(accumulator.records.last?.raw, lastRaw)
    }

    func testSinglePacketWithAppendedTerminator() throws {
        let packet = TestRecordFactory.hr(72) + Data([0x55, 0xFF])
        let download = HistoryDownloader.decode(packets: [packet], opcode: 0x55)
        XCTAssertTrue(download.completed)
        XCTAssertEqual(download.records.count, 1)
        XCTAssertEqual(try XCTUnwrap(download.records.first).value, 72)
        XCTAssertEqual(download.records.first?.timestamp, "2026-12-11T09:00:00")
    }

    func testForeignPacketsAreIgnored() {
        var accumulator = HistoryAccumulator(opcode: 0x55)
        _ = accumulator.feed(TestRecordFactory.hrv())  // 0x56, not 0x55
        XCTAssertEqual(accumulator.droppedPacketCount, 1)
        XCTAssertTrue(accumulator.records.isEmpty)
        XCTAssertFalse(accumulator.isComplete)

        _ = accumulator.feed(TestRecordFactory.hr(70))
        XCTAssertEqual(accumulator.records.count, 1)
        XCTAssertEqual(accumulator.records.first?.value, 70)
    }

    func testEmptyTerminatorOnlyCompletesWithNoRecords() {
        let download = HistoryDownloader.decode(packets: [Data([0x55, 0xFF])], opcode: 0x55)
        XCTAssertTrue(download.completed)
        XCTAssertTrue(download.records.isEmpty)
        XCTAssertEqual(download.dataPackets, 0)
    }

    func testMissingTerminatorLeavesDownloadIncomplete() {
        let packets = DemoFeed.packets(opcode: 0x55, days: 2, seed: 4)
            .filter { $0.count != 2 || $0[1] != 0xFF }
        let download = HistoryDownloader.decode(packets: packets, opcode: 0x55)
        XCTAssertFalse(download.completed)
        XCTAssertGreaterThan(download.records.count, 0)
    }

    func testResetClearsAccumulatorState() {
        var accumulator = HistoryAccumulator(opcode: 0x55, continueEvery: 1)
        for packet in DemoFeed.packets(opcode: 0x55, days: 1, seed: 8, packetsPerBatch: 5) {
            _ = accumulator.feed(packet)
        }
        XCTAssertGreaterThan(accumulator.records.count, 0)
        XCTAssertGreaterThan(accumulator.continuesSent, 0)

        accumulator.reset()
        XCTAssertTrue(accumulator.records.isEmpty)
        XCTAssertEqual(accumulator.packetCount, 0)
        XCTAssertEqual(accumulator.continuesSent, 0)
        XCTAssertFalse(accumulator.isComplete)
    }

    func testSleepPacketsAreIndividualBlocks() throws {
        let packets = DemoFeed.packets(opcode: 0x53, days: 2, seed: 6)
        let dataPackets = packets.filter { $0.count != 2 || $0[1] != 0xFF }
        XCTAssertFalse(dataPackets.isEmpty)
        XCTAssertTrue(dataPackets.allSatisfy { $0.count == 130 })
        let download = HistoryDownloader.decode(packets: packets, opcode: 0x53)
        XCTAssertTrue(download.completed)
        XCTAssertEqual(download.records.count, DemoFeed.records(opcode: 0x53, days: 2, seed: 6).count)
    }

    func testDemoSleepNightSumsBlocksAndHonoursOverride() {
        let records = DemoFeed.records(opcode: 0x53, days: 1, seed: 21, sleepMinutesToday: 480)
        XCTAssertEqual(records.count, 4)  // four 120-minute blocks
        XCTAssertTrue(records.allSatisfy { $0.stageCount == 120 })
        XCTAssertTrue(records.allSatisfy { ($0.stages?.count ?? 0) == 120 })
        let nights = HistoryMetrics.sleepNights(records)
        XCTAssertEqual(nights.count, 1)
        XCTAssertEqual(nights.first?.totalMinutes, 480)
        XCTAssertEqual(nights.first?.blocks, 4)
        XCTAssertEqual(nights.first?.date, "2026-12-11")
    }

    func testDemoSleepStagesAreKnownCodes() {
        let records = DemoFeed.records(opcode: 0x53, days: 2, seed: 22)
        let stages = records.compactMap { $0.stages }.flatMap { $0 }
        XCTAssertFalse(stages.isEmpty)
        XCTAssertTrue(stages.allSatisfy { [1, 2, 3, 5].contains($0) })
        let nights = HistoryMetrics.sleepNights(records)
        XCTAssertEqual(nights.count, 2)
        for night in nights {
            XCTAssertEqual(night.totalMinutes,
                           night.deepMinutes + night.lightMinutes + night.remMinutes)
            XCTAssertGreaterThan(night.totalMinutes, 0)
            XCTAssertLessThanOrEqual(night.totalMinutes, night.blocks * 120)
            XCTAssertGreaterThanOrEqual(night.awakeMinutes, 0)
        }
    }
}