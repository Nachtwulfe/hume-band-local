import XCTest
import HumeCore

final class LiveDecoderTests: XCTestCase {

    private func decode(_ bytes: [UInt8]) throws -> LiveMeasurement {
        try XCTUnwrap(LiveMeasurement.decode(Data(bytes)))
    }

    private func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    func testDecodesFullHeartPanel() throws {
        let frame: [UInt8] = [0x28, 2, 78, 97, 42, 20, 118, 76, 0x55, 0x01]
        let reading = try decode(frame)
        XCTAssertEqual(reading.type, 2)
        XCTAssertEqual(reading.typeName, "heart")
        XCTAssertEqual(reading.heartRate, 78)
        XCTAssertEqual(reading.spo2, 97)
        XCTAssertEqual(reading.hrv, 42)
        XCTAssertEqual(reading.stress, 20)
        XCTAssertEqual(reading.systolic, 118)
        XCTAssertEqual(reading.diastolic, 76)
        XCTAssertEqual(reading.temperatureTenths, 341)
        XCTAssertEqual(reading.temperatureC, 34.1, accuracy: 0.01)
        XCTAssertEqual(reading.bloodPressure?.sys, 118)
        XCTAssertEqual(reading.bloodPressure?.dia, 76)
        XCTAssertTrue(reading.isValid)
        XCTAssertEqual(reading.raw.count, 10)
        XCTAssertEqual(reading.issues, [])
    }

    func testMatchesPythonFixtureBytes() throws {
        // tests/test_protocol.py builds exactly this frame.
        let frame = DemoFeed.liveFrame(type: 2, heartRate: 78, spo2: 97, hrv: 42,
                                       stress: 20, systolic: 118, diastolic: 76,
                                       temperatureTenths: 341)
        let reading = try XCTUnwrap(LiveMeasurement.decode(frame))
        XCTAssertEqual(reading.heartRate, 78)
        XCTAssertEqual(reading.spo2, 97)
        XCTAssertEqual(reading.hrv, 42)
        XCTAssertEqual(reading.temperatureC, 34.1, accuracy: 0.01)
        XCTAssertEqual(hex(frame), "28024e612a14764c5501")
    }

    func testAllFourLiveTypesDecodeTheSamePanel() throws {
        let expected: [(UInt8, String)] = [(1, "HRV"), (2, "heart"), (3, "SpO2"), (4, "temperature")]
        for (type, name) in expected {
            let frame = DemoFeed.liveFrame(type: type, heartRate: 70, spo2: 96,
                                          hrv: 40, stress: 30, systolic: 120, diastolic: 80,
                                          temperatureTenths: 362)
            let reading = try XCTUnwrap(LiveMeasurement.decode(frame))
            XCTAssertEqual(reading.type, type)
            XCTAssertEqual(reading.typeName, name)
            XCTAssertEqual(reading.heartRate, 70)
            XCTAssertEqual(reading.spo2, 96)
            XCTAssertEqual(reading.hrv, 40)
            XCTAssertEqual(reading.stress, 30)
            XCTAssertEqual(reading.systolic, 120)
            XCTAssertEqual(reading.diastolic, 80)
            XCTAssertEqual(reading.temperatureC, 36.2, accuracy: 0.01)
        }
    }

    func testOffWristZerosAreValidState() throws {
        let frame = DemoFeed.liveFrame(type: 2, heartRate: 0, spo2: 0, hrv: 0,
                                       stress: 0, systolic: 0, diastolic: 0,
                                       temperatureTenths: 0)
        let reading = try XCTUnwrap(LiveMeasurement.decode(frame))
        XCTAssertTrue(reading.isOffWrist)
        XCTAssertEqual(reading.heartRate, 0)
        XCTAssertEqual(reading.sanitizedHeartRate, 0)
        XCTAssertEqual(reading.sanitizedSpO2, 0)
        XCTAssertEqual(reading.sanitizedTemperatureC, 0.0)
        XCTAssertNil(reading.bloodPressure)
        XCTAssertTrue(reading.isValid)
        XCTAssertEqual(reading.issues, [.offWrist])
    }

    func testPartialZerosAreNotErrors() throws {
        let frame = DemoFeed.liveFrame(type: 3, heartRate: 64, spo2: 0, hrv: 0,
                                       stress: 0, systolic: 0, diastolic: 0,
                                       temperatureTenths: 0)
        let reading = try XCTUnwrap(LiveMeasurement.decode(frame))
        XCTAssertEqual(reading.heartRate, 64)
        XCTAssertEqual(reading.spo2, 0)
        XCTAssertNil(reading.bloodPressure)
        XCTAssertTrue(reading.isValid)
        XCTAssertEqual(reading.issues, [])
    }

    func testInvalidHeartRateIsFlaggedAndSanitized() throws {
        let frame = DemoFeed.liveFrame(type: 2, heartRate: 250, spo2: 97, hrv: 42,
                                       stress: 20, systolic: 118, diastolic: 76,
                                       temperatureTenths: 341)
        let reading = try XCTUnwrap(LiveMeasurement.decode(frame))
        XCTAssertEqual(reading.heartRate, 250)
        XCTAssertNil(reading.sanitizedHeartRate)
        XCTAssertFalse(reading.isValid)
        XCTAssertEqual(reading.issues, [.implausibleHeartRate])
    }

    func testInvalidSpO2IsFlagged() throws {
        let frame = DemoFeed.liveFrame(type: 3, heartRate: 70, spo2: 255, hrv: 40,
                                       stress: 20, systolic: 120, diastolic: 80,
                                       temperatureTenths: 360)
        let reading = try XCTUnwrap(LiveMeasurement.decode(frame))
        XCTAssertNil(reading.sanitizedSpO2)
        XCTAssertFalse(reading.isValid)
        XCTAssertEqual(reading.issues, [.implausibleSpO2])
    }

    func testInvalidHRVAndStressAreFlagged() throws {
        let frame = DemoFeed.liveFrame(type: 1, heartRate: 70, spo2: 98, hrv: 250,
                                       stress: 200, systolic: 120, diastolic: 80,
                                       temperatureTenths: 360)
        let reading = try XCTUnwrap(LiveMeasurement.decode(frame))
        XCTAssertNil(reading.sanitizedHRV)
        XCTAssertNil(reading.sanitizedStress)
        XCTAssertFalse(reading.isValid)
        XCTAssertEqual(reading.issues, [.implausibleHRV, .implausibleStress])
    }

    func testInvalidBloodPressureIsFlagged() throws {
        let sysHigh = DemoFeed.liveFrame(type: 2, heartRate: 70, spo2: 98, hrv: 40,
                                        stress: 20, systolic: 120, diastolic: 255,
                                        temperatureTenths: 360)
        let sysLow = DemoFeed.liveFrame(type: 2, heartRate: 70, spo2: 98, hrv: 40,
                                        stress: 20, systolic: 10, diastolic: 80,
                                        temperatureTenths: 360)
        let inverted = DemoFeed.liveFrame(type: 2, heartRate: 70, spo2: 98, hrv: 40,
                                         stress: 20, systolic: 100, diastolic: 120,
                                         temperatureTenths: 360)
        for frame in [sysHigh, sysLow, inverted] {
            let reading = try XCTUnwrap(LiveMeasurement.decode(frame))
            XCTAssertNil(reading.bloodPressure)
            XCTAssertFalse(reading.isValid)
            XCTAssertEqual(reading.issues, [.implausibleBloodPressure])
        }
    }

    func testInvalidTemperatureIsFlagged() throws {
        let frame = DemoFeed.liveFrame(type: 4, heartRate: 70, spo2: 98, hrv: 40,
                                       stress: 20, systolic: 120, diastolic: 80,
                                       temperatureTenths: 999)
        let reading = try XCTUnwrap(LiveMeasurement.decode(frame))
        XCTAssertEqual(reading.temperatureTenths, 999)
        XCTAssertNil(reading.sanitizedTemperatureC)
        XCTAssertFalse(reading.isValid)
        XCTAssertEqual(reading.issues, [.implausibleTemperature])
    }

    func testUnknownTypeIsFlagged() throws {
        for type in [UInt8]([0, 5, 6]) {
            let frame = DemoFeed.liveFrame(type: type, heartRate: 70, spo2: 98, hrv: 40,
                                           stress: 20, systolic: 120, diastolic: 80,
                                           temperatureTenths: 360)
            let reading = try XCTUnwrap(LiveMeasurement.decode(frame))
            XCTAssertEqual(reading.type, type)
            XCTAssertEqual(reading.typeName, "unknown")
            XCTAssertFalse(reading.isValid)
            XCTAssertEqual(reading.issues, [.unknownType])
        }
    }

    func testRejectionAndMalformedFramesReturnNil() {
        XCTAssertNil(LiveMeasurement.decode(Data([0x28, 0xFF, 0, 0, 0, 0, 0, 0, 0, 0])))
        XCTAssertNil(LiveMeasurement.decode(Data([0x28, 0, 0, 0, 0, 0, 0, 0, 0, 0]).dropLast(1)))
        XCTAssertNil(LiveMeasurement.decode(Data([0x29, 2, 78, 97, 42, 20, 118, 76, 0x55, 0x01])))
        XCTAssertNil(LiveMeasurement.decode(Data()))
        XCTAssertNil(LiveMeasurement.decode(Data([0x28, 2, 78])))
    }

    func testDecodingIsDeterministicAndKeepsRawBytes() throws {
        let frame = DemoFeed.liveFrame(type: 3, heartRate: 72, spo2: 99, hrv: 55,
                                       stress: 15, systolic: 125, diastolic: 82,
                                       temperatureTenths: 355)
        let first = try XCTUnwrap(LiveMeasurement.decode(frame))
        let second = try XCTUnwrap(LiveMeasurement.decode(frame))
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.raw, frame)
        XCTAssertEqual(first.temperatureC, 35.5, accuracy: 0.01)
    }

    func testTemperatureIsLittleEndian() throws {
        let high = try XCTUnwrap(LiveMeasurement.decode(
            Data([0x28, 2, 70, 98, 40, 20, 120, 80, 0xFF, 0x01])
        ))
        let low = try XCTUnwrap(LiveMeasurement.decode(
            Data([0x28, 2, 70, 98, 40, 20, 120, 80, 0x55, 0x01])
        ))
        XCTAssertEqual(high.temperatureTenths, 0x01FF)
        XCTAssertEqual(high.temperatureC, 51.1, accuracy: 0.1)
        XCTAssertEqual(low.temperatureTenths, 0x0155)
        XCTAssertEqual(low.temperatureC, 34.1, accuracy: 0.01)
    }

    func testDemoFeedLivePacketsAreDeterministic() {
        let first = DemoFeed.livePackets(count: 80, seed: 42)
        let second = DemoFeed.livePackets(count: 80, seed: 42)
        let other = DemoFeed.livePackets(count: 80, seed: 43)
        XCTAssertEqual(first, second)
        XCTAssertNotEqual(first, other)
        XCTAssertEqual(first.count, 80)
        XCTAssertEqual(DemoFeed.livePackets(count: 0, seed: 42).count, 0)
    }

    func testDemoFeedOffWristAndReadings() throws {
        let offWrist = DemoFeed.livePackets(count: 10, seed: 7, wearing: false)
        XCTAssertEqual(offWrist.count, 10)
        XCTAssertTrue(offWrist.allSatisfy { $0.count == 10 && $0[2] == 0 })
        let readings = try XCTUnwrap(DemoFeed.liveReadings(count: 50, seed: 9).first)
        XCTAssertEqual(readings.type, 2)
        let all = DemoFeed.liveReadings(count: 50, seed: 9)
        XCTAssertEqual(all.count, 50)
        XCTAssertTrue(all.allSatisfy { $0.raw.count == 10 })
        XCTAssertTrue(all.contains { $0.isOffWrist })
    }
}