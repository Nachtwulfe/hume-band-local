import XCTest
import HumeCore

final class FrameTests: XCTestCase {

    private func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    func testCommandFrameIsSixteenBytesWithChecksum() {
        let packet = Frame.packet(opcode: 0x28, 1, 1, 0, 0)
        XCTAssertEqual(packet.count, 16)
        XCTAssertEqual(packet[0], 0x28)
        XCTAssertEqual(packet[1], 1)
        XCTAssertEqual(packet[2], 1)
        XCTAssertEqual(packet[3], 0)
        XCTAssertEqual(packet[4], 0)
        XCTAssertEqual(packet[15], 0x2A)
        var sum: UInt8 = 0
        for byte in packet.dropLast() { sum = sum &+ byte }
        XCTAssertEqual(packet[15], sum)
        XCTAssertTrue(Frame.isValid(packet))
    }

    func testChecksumMatchesAdditiveSum() {
        let packet = Frame.packet(opcode: 0x55, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        var sum: UInt8 = 0
        for byte in packet.dropLast() { sum = sum &+ byte }
        XCTAssertEqual(packet[15], sum)
        XCTAssertEqual(packet[15], 0x55)
        XCTAssertEqual(Frame.checksum(packet), 0x55)
    }

    func testKnownHexVectors() {
        // From the vendored Python client (tests/test_protocol.py).
        XCTAssertEqual(hex(Frame.packet(opcode: 0x28, 1, 1, 0, 0)),
                       "2801010000000000000000000000002a")
        XCTAssertEqual(hex(Frame.packet(opcode: 0x55, 0, 0, 0, 0, 0, 0, 0, 0, 0)),
                       "55000000000000000000000000000055")
        XCTAssertEqual(hex(Frame.packet(opcode: 0x55, 2, 0, 0, 0, 0, 0, 0, 0, 0)),
                       "55020000000000000000000000000057")
        XCTAssertEqual(hex(Frame.packet(opcode: 0x51, 0, 0, 0, 0, 0, 0, 0, 0, 0)),
                       "51000000000000000000000000000051")
    }

    func testArgumentsAreZeroPaddedAndCapped() {
        let packet = Frame.packet(opcode: 0x28, 1, 1, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12)
        XCTAssertEqual(packet.count, 16)
        XCTAssertEqual(packet[14], 12)
        XCTAssertEqual(packet[15], Frame.checksum(packet))
        XCTAssertTrue(Frame.isValid(packet))
        XCTAssertNil(Frame.argument(packet, 16))
        XCTAssertEqual(Frame.argument(packet, 0), 0x28)
    }

    func testTamperedFrameIsRejected() {
        var packet = Frame.packet(opcode: 0x28, 1, 0, 0, 0)
        packet[2] = 99
        XCTAssertFalse(Frame.isValid(packet))
        var truncated = packet
        truncated.removeLast()
        XCTAssertFalse(Frame.isValid(truncated))
        XCTAssertFalse(Frame.isValid(Data([0x28, 1])))
    }

    func testBCDRoundTripsEveryFieldValue() {
        for value in 0...99 {
            let encoded = BCD.encode(value)
            XCTAssertEqual(BCD.decode(encoded), value, "BCD round-trip failed for \(value)")
        }
        XCTAssertEqual(Int(BCD.encode(10)), 0x10)  // BCD 0x10 is decimal 10
        XCTAssertEqual(Int(BCD.encode(9)), 0x09)
        XCTAssertEqual(BCD.encode(26), 0x26)
        XCTAssertEqual(BCD.encode(12), 0x12)
        XCTAssertEqual(BCD.encode(7), 0x07)
        XCTAssertEqual(BCD.decode(0x26), 26)
        XCTAssertEqual(BCD.decode(0x07), 7)
    }

    func testBCDTimestampLayout() {
        let full = BCD.dateTime(year: 2026, month: 12, day: 11, hour: 14, minute: 30, second: 0)
        XCTAssertEqual(full, [0x26, 0x12, 0x11, 0x14, 0x30, 0x00])  // 30 -> BCD 0x30
        let date = BCD.date(year: 2026, month: 12, day: 10)
        XCTAssertEqual(date, [0x26, 0x12, 0x10])
    }

    func testHistoryStartFrameHasZeroDate() {
        XCTAssertEqual(hex(HistoryFrame.start(0x55)),
                       "55000000000000000000000000000055")
        XCTAssertEqual(HistoryFrame.start(0x51)[2], 0)
        XCTAssertEqual(HistoryFrame.start(0x51)[4], 0)
        XCTAssertEqual(HistoryFrame.start(0x51)[15], 0x51)
    }

    func testHistoryContinueFrameUsesModeTwo() {
        let frame = HistoryFrame.continueFrame(0x56)
        XCTAssertEqual(frame[0], 0x56)
        XCTAssertEqual(frame[1], 2)
        XCTAssertEqual(frame[2], 0)
        XCTAssertEqual(frame[15], 0x58)
        XCTAssertTrue(Frame.isValid(frame))
    }

    func testHistoryRequestWithDateEncodesBCD() {
        let date = HumeDate.date(year: 2026, month: 12, day: 11, hour: 14, minute: 30, second: 0)!
        let frame = HistoryFrame.request(opcode: 0x55, since: date)
        XCTAssertEqual(frame[0], 0x55)
        XCTAssertEqual(frame[1], 0)
        XCTAssertEqual(Array(frame[2...3]), [0, 0])
        XCTAssertEqual(Array(frame[4...6]), [0x26, 0x12, 0x11])
        XCTAssertEqual(Array(frame[7...9]), [0x14, 0x30, 0x00])
        XCTAssertTrue(Frame.isValid(frame))

        let dateOnly = HistoryFrame.request(opcode: 0x51, since: date, includeTime: false)
        XCTAssertEqual(Array(dateOnly[4...6]), [0x26, 0x12, 0x11])
        XCTAssertEqual(dateOnly[7], 0)
        XCTAssertEqual(dateOnly[10], 0)
        XCTAssertEqual(dateOnly.count, 16)
    }

    func testTerminatorBuilderAndSplit() {
        XCTAssertEqual(HistoryFrame.terminator(0x51), Data([0x51, 0xFF]))
        XCTAssertTrue(HistoryTerminator.isTerminator(Data([0x51, 0xFF]), opcode: 0x51))
        XCTAssertFalse(HistoryTerminator.isTerminator(Data([0x51, 0xFE]), opcode: 0x51))
        XCTAssertFalse(HistoryTerminator.isTerminator(Data([0x52, 0xFF]), opcode: 0x51))

        let standalone = HistoryTerminator.split(Data([0x55, 0xFF]), opcode: 0x55)
        XCTAssertTrue(standalone.completed)
        XCTAssertTrue(standalone.payload.isEmpty)

        let appended = HistoryTerminator.split(TestRecordFactory.hr() + Data([0x55, 0xFF]), opcode: 0x55)
        XCTAssertTrue(appended.completed)
        XCTAssertEqual(appended.payload.count, 10)

        let plain = HistoryTerminator.split(TestRecordFactory.hr(), opcode: 0x55)
        XCTAssertFalse(plain.completed)
        XCTAssertEqual(plain.payload.count, 10)
    }

    func testDeleteFrameUsesMode0x99() {
        let frame = HistoryFrame.delete(0x53)
        XCTAssertEqual(frame[1], 0x99)
        XCTAssertTrue(Frame.isValid(frame))
    }
}