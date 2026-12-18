import XCTest
@testable import HumeCore

final class BloodPressureCalibrationTests: XCTestCase {
    func testOffsetsDerivedFromPairedCuffReading() {
        let c = BloodPressureCalibration.fromCuff(estimateSys: 127, estimateDia: 77,
                                                  cuffSys: 118, cuffDia: 74)
        XCTAssertEqual(c?.systolicOffset, -9)
        XCTAssertEqual(c?.diastolicOffset, -3)
        XCTAssertEqual(c?.isActive, true)
    }

    func testZeroCalibrationIsIdentity() {
        let c = BloodPressureCalibration.zero
        XCTAssertFalse(c.isActive)
        XCTAssertEqual(c.apply(sys: 127, dia: 77)?.sys, 127)
        XCTAssertEqual(c.apply(sys: 127, dia: 77)?.dia, 77)
    }

    func testRejectsImplausibleOrUnpairedReadings() {
        XCTAssertNil(BloodPressureCalibration.fromCuff(estimateSys: 0, estimateDia: 0,
                                                       cuffSys: 120, cuffDia: 80))
        XCTAssertNil(BloodPressureCalibration.fromCuff(estimateSys: 127, estimateDia: 77,
                                                       cuffSys: 80, cuffDia: 120))
        XCTAssertNil(BloodPressureCalibration.fromCuff(estimateSys: 127, estimateDia: 77,
                                                       cuffSys: 200, cuffDia: 80))  // > maxOffset
    }

    func testMedianRejectsSpikes() {
        let samples: [(sys: Int, dia: Int)] = [(120, 80), (121, 81), (200, 78),
                                               (119, 79), (122, 82)]
        let m = BloodPressureCalibration.median(samples)
        XCTAssertEqual(m?.sys, 121)
        XCTAssertEqual(m?.dia, 80)
    }

    func testMedianIgnoresImplausiblePairs() {
        let samples: [(sys: Int, dia: Int)] = [(0, 0), (300, 20), (120, 80), (118, 76)]
        let m = BloodPressureCalibration.median(samples)
        XCTAssertEqual(m?.sys, 119)
        XCTAssertEqual(m?.dia, 78)
    }

    func testDisplayCombinesSmoothingAndCalibration() {
        let c = BloodPressureCalibration(systolicOffset: -10, diastolicOffset: -4)
        let samples: [(sys: Int, dia: Int)] = [(130, 84), (131, 85), (129, 83)]
        let shown = c.display(samples)
        XCTAssertEqual(shown?.sys, 120)
        XCTAssertEqual(shown?.dia, 80)
    }

    func testApplyRejectsImplausibleResult() {
        let c = BloodPressureCalibration(systolicOffset: 40, diastolicOffset: -40)
        XCTAssertNil(c.apply(sys: 240, dia: 90))
    }

    func testCelsiusToFahrenheit() {
        XCTAssertEqual(Temperature.fahrenheit(36.0), 96.8, accuracy: 0.001)
        XCTAssertEqual(Temperature.fahrenheit(34.1), 93.38, accuracy: 0.001)
        XCTAssertEqual(Temperature.fahrenheit(0), 32.0, accuracy: 0.001)
    }

    func testLiveMeasurementExposesFahrenheit() {
        let reading = LiveMeasurement(type: 2, heartRate: 70, spo2: 98, hrv: 45,
                                      stress: 20, systolic: 120, diastolic: 80,
                                      temperatureTenths: 360, temperatureC: 36.0,
                                      raw: Data([0x28, 2]))
        XCTAssertEqual(reading.sanitizedTemperatureF ?? 0, 96.8, accuracy: 0.001)
    }

    func testDailySummaryExposesFahrenheit() {
        let day = DailySummary(date: "2026-12-18", temperatureMeanC: 34.55)
        XCTAssertEqual(day.temperatureMeanF ?? 0, 94.19, accuracy: 0.001)
    }
}
