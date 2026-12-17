import Foundation
import HumeCore

/// Builds raw history records straight from the documented layouts so the
/// decoders can be tested independently of the demo feed.
enum TestRecordFactory {
    static func timestampBytes(year: Int = 2026, month: Int = 12, day: Int = 11,
                               hour: Int = 9, minute: Int = 0, second: Int = 0) -> [UInt8] {
        BCD.dateTime(year: year, month: month, day: day,
                     hour: hour, minute: minute, second: second)
    }

    static func dateBytes(year: Int = 2026, month: Int = 12, day: Int = 10) -> [UInt8] {
        BCD.date(year: year, month: month, day: day)
    }

    static func writeU16(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt16) {
        bytes[offset] = UInt8(value & 0xFF)
        bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
    }

    static func writeU32(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt32) {
        bytes[offset] = UInt8(value & 0xFF)
        bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 2] = UInt8((value >> 16) & 0xFF)
        bytes[offset + 3] = UInt8((value >> 24) & 0xFF)
    }

    static func totals(steps: UInt32 = 8123,
                       exercise: UInt32 = 3600,
                       distance: UInt32 = 567,
                       calories: UInt32 = 2150,
                       goal: UInt32 = 100,
                       active: UInt32 = 45,
                       stride: Int = 26,
                       year: Int = 2026,
                       month: Int = 12,
                       day: Int = 10) -> Data {
        var bytes = [UInt8](repeating: 0, count: stride)
        bytes[0] = 0x51
        let date = dateBytes(year: year, month: month, day: day)
        bytes[2] = date[0]
        bytes[3] = date[1]
        bytes[4] = date[2]

        writeU32(&bytes, 5, steps)
        writeU32(&bytes, 9, exercise)
        writeU32(&bytes, 13, distance)
        writeU32(&bytes, 17, calories)
        if stride == 26 {
            bytes[21] = UInt8(goal & 0xFF)
        } else {
            bytes[21] = UInt8(goal & 0xFF)
            bytes[22] = UInt8((goal >> 8) & 0xFF)
        }
        let activeOffset = stride == 26 ? 22 : 23
        writeU32(&bytes, activeOffset, active)
        return Data(bytes)
    }

    static func steps(steps: UInt16 = 1234,
                      kcal: UInt16 = 2150,
                      km: UInt16 = 567,
                      series: [UInt8] = Array(0..<10).map { UInt8($0) },
                      year: Int = 2026,
                      month: Int = 12,
                      day: Int = 11,
                      hour: Int = 9,
                      minute: Int = 0) -> Data {
        var bytes = [UInt8](repeating: 0, count: 25)
        bytes[0] = 0x52
        let date = timestampBytes(year: year, month: month, day: day, hour: hour, minute: minute)
        for index in 0..<6 { bytes[3 + index] = date[index] }
        writeU16(&bytes, 9, steps)
        writeU16(&bytes, 11, kcal)
        writeU16(&bytes, 13, km)
        for index in 0..<10 { bytes[15 + index] = series[index] }
        return Data(bytes)
    }

    static func hr(_ value: UInt8 = 61,
                   year: Int = 2026,
                   month: Int = 12,
                   day: Int = 11,
                   hour: Int = 9,
                   minute: Int = 0) -> Data {
        var bytes = [UInt8](repeating: 0, count: 10)
        bytes[0] = 0x55
        let date = timestampBytes(year: year, month: month, day: day, hour: hour, minute: minute)
        for index in 0..<6 { bytes[3 + index] = date[index] }
        bytes[9] = value
        return Data(bytes)
    }

    static func hrv(hrv: UInt8 = 45,
                    vascularAge: UInt8 = 30,
                    heartRate: UInt8 = 66,
                    stress: UInt8 = 12,
                    sys: UInt8 = 119,
                    dia: UInt8 = 77,
                    year: Int = 2026,
                    month: Int = 12,
                    day: Int = 11,
                    hour: Int = 8,
                    minute: Int = 0) -> Data {
        var bytes = [UInt8](repeating: 0, count: 15)
        bytes[0] = 0x56
        let date = timestampBytes(year: year, month: month, day: day, hour: hour, minute: minute)
        for index in 0..<6 { bytes[3 + index] = date[index] }
        bytes[9] = hrv
        bytes[10] = vascularAge
        bytes[11] = heartRate
        bytes[12] = stress
        bytes[13] = sys
        bytes[14] = dia
        return Data(bytes)
    }

    static func spo2(_ value: UInt8 = 98,
                     year: Int = 2026,
                     month: Int = 12,
                     day: Int = 11,
                     hour: Int = 9,
                     minute: Int = 0) -> Data {
        var bytes = [UInt8](repeating: 0, count: 10)
        bytes[0] = 0x66
        let date = timestampBytes(year: year, month: month, day: day, hour: hour, minute: minute)
        for index in 0..<6 { bytes[3 + index] = date[index] }
        bytes[9] = value
        return Data(bytes)
    }

    static func temp(_ tenths: UInt16 = 341,
                     year: Int = 2026,
                     month: Int = 12,
                     day: Int = 11,
                     hour: Int = 9,
                     minute: Int = 0) -> Data {
        var bytes = [UInt8](repeating: 0, count: 11)
        bytes[0] = 0x65
        let date = timestampBytes(year: year, month: month, day: day, hour: hour, minute: minute)
        for index in 0..<6 { bytes[3 + index] = date[index] }
        bytes[9] = UInt8(tenths & 0xFF)
        bytes[10] = UInt8((tenths >> 8) & 0xFF)
        return Data(bytes)
    }

    static func sleepBlock(stages: [UInt8],
                           year: Int = 2026,
                           month: Int = 12,
                           day: Int = 11,
                           hour: Int = 23,
                           minute: Int = 0) -> Data {
        var bytes = [UInt8](repeating: 0, count: 130)
        bytes[0] = 0x53
        let date = timestampBytes(year: year, month: month, day: day, hour: hour, minute: minute)
        for index in 0..<6 { bytes[3 + index] = date[index] }
        bytes[9] = UInt8(min(stages.count, 120))
        for (index, stage) in stages.prefix(120).enumerated() {
            bytes[10 + index] = stage
        }
        return Data(bytes)
    }

    static func concat(_ records: Data...) -> Data {
        var result = Data()
        for record in records { result.append(record) }
        return result
    }
}