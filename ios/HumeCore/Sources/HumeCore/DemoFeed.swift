import Foundation

/// Deterministic synthetic live frames and history packets for tests and UI.
///
/// Everything is seeded: the same seed always produces the same frames and
/// packets, which makes snapshot/UI tests reproducible. The history packets are
/// built by hand from the documented layouts and then decoded by the real
/// decoders, so the demo doubles as a round-trip fixture.
public enum DemoFeed {
    public static let defaultSeed: UInt64 = 0x4855_4D45_4445_4644
    public static let defaultEndDay = "2026-12-11"

    public enum TerminatorPlacement: Sendable {
        /// Standalone 2-byte `<op> FF` packet.
        case standalone
        /// `<op> FF` appended to the final data packet.
        case appended
        /// Appended for totals (0x51, which is what the firmware does) and
        /// standalone for every other type.
        case auto
    }

    // MARK: - Live

    public static func liveFrame(type: UInt8 = 2,
                                heartRate: UInt8 = 72,
                                spo2: UInt8 = 98,
                                hrv: UInt8 = 45,
                                stress: UInt8 = 20,
                                systolic: UInt8 = 118,
                                diastolic: UInt8 = 76,
                                temperatureTenths: UInt16 = 341) -> Data {
        var frame = Data(count: 10)
        frame[0] = 0x28
        frame[1] = type
        frame[2] = heartRate
        frame[3] = spo2
        frame[4] = hrv
        frame[5] = stress
        frame[6] = systolic
        frame[7] = diastolic
        frame[8] = UInt8(temperatureTenths & 0xFF)
        frame[9] = UInt8((temperatureTenths >> 8) & 0xFF)
        return frame
    }

    public static func livePackets(count: Int = 60,
                                   seed: UInt64 = defaultSeed,
                                   types: [UInt8] = [2, 3, 4, 1],
                                   wearing: Bool = true) -> [Data] {
        var random = DemoRandom(seed: seed)
        var frames: [Data] = []
        for index in 0..<max(0, count) {
            let type = types[index % types.count]
            let offWrist = !wearing || index % 41 == 37
            let heartRate: UInt8 = offWrist ? 0 : UInt8(55 + random.int(36))
            let spo2: UInt8 = offWrist ? 0 : UInt8(95 + random.int(6))
            let hrv: UInt8 = offWrist ? 0 : UInt8(25 + random.int(61))
            let stress: UInt8 = offWrist ? 0 : UInt8(5 + random.int(46))
            let systolic: UInt8 = offWrist ? 0 : UInt8(105 + random.int(31))
            let diastolic: UInt8 = offWrist ? 0 : UInt8(60 + random.int(26))
            let temperatureTenths: UInt16 = offWrist ? 0 : UInt16(330 + random.int(41))
            frames.append(liveFrame(type: type,
                                    heartRate: heartRate,
                                    spo2: spo2,
                                    hrv: hrv,
                                    stress: stress,
                                    systolic: systolic,
                                    diastolic: diastolic,
                                    temperatureTenths: temperatureTenths))
        }
        return frames
    }

    public static func liveReadings(count: Int = 60,
                                   seed: UInt64 = defaultSeed,
                                   types: [UInt8] = [2, 3, 4, 1],
                                   wearing: Bool = true) -> [LiveMeasurement] {
        livePackets(count: count, seed: seed, types: types, wearing: wearing)
            .compactMap { LiveMeasurement.decode($0) }
    }

    // MARK: - History records

    /// Decoded deterministic records for one history opcode.
    ///
    /// - Parameters:
    ///   - todayHRVBias: added to the final day's HRV values (for recovery tests).
    ///   - sleepMinutesToday: overrides the final night's total asleep minutes.
    public static func records(opcode: UInt8,
                               days: Int = 14,
                               seed: UInt64 = defaultSeed,
                               endDay: String = defaultEndDay,
                               todayHRVBias: Int = 0,
                               sleepMinutesToday: Int? = nil) -> [HistoryRecord] {
        let daysArray = makeDays(endDay: endDay, count: days)
        var random = DemoRandom(seed: seed)
        var result: [HistoryRecord] = []

        for day in daysArray {
            let isToday = day.string == endDay
            switch opcode {
            case 0x51:
                result.append(totalsRecord(day: day, random: &random))
            case 0x52:
                for index in 0..<4 {
                    result.append(stepsRecord(day: day, index: index, random: &random))
                }
            case 0x53:
                result.append(contentsOf: sleepBlocks(
                    day: day,
                    totalOverride: isToday ? sleepMinutesToday : nil,
                    random: &random
                ))
            case 0x55:
                var minuteOfDay = 0
                while minuteOfDay < 1440 {
                    result.append(heartRecord(day: day,
                                              hour: minuteOfDay / 60,
                                              minute: minuteOfDay % 60,
                                              random: &random))
                    minuteOfDay += 10
                }
            case 0x56:
                for hour in 0..<24 {
                    result.append(hrvRecord(day: day,
                                            hour: hour,
                                            minute: 0,
                                            random: &random,
                                            bias: isToday ? todayHRVBias : 0))
                }
            case 0x66:
                var minuteOfDay = 0
                while minuteOfDay < 1440 {
                    result.append(spo2Record(day: day,
                                             hour: minuteOfDay / 60,
                                             minute: minuteOfDay % 60,
                                             random: &random))
                    minuteOfDay += 30
                }
            case 0x65:
                var minuteOfDay = 0
                while minuteOfDay < 1440 {
                    result.append(temperatureRecord(day: day,
                                                    hour: minuteOfDay / 60,
                                                    minute: minuteOfDay % 60,
                                                    random: &random))
                    minuteOfDay += 5
                }
            default:
                break
            }
        }
        return result
    }

    /// Deterministic packets for one opcode, grouped into batches and terminated.
    public static func packets(opcode: UInt8,
                               days: Int = 14,
                               seed: UInt64 = defaultSeed,
                               endDay: String = defaultEndDay,
                               packetsPerBatch: Int = 40,
                               terminatorPlacement: TerminatorPlacement = .auto) -> [Data] {
        let records = DemoFeed.records(opcode: opcode,
                                       days: days,
                                       seed: seed,
                                       endDay: endDay)
        return packets(for: records,
                       packetsPerBatch: packetsPerBatch,
                       terminatorPlacement: terminatorPlacement)
    }

    /// Groups decoded records into wire packets (one 130-byte block per packet
    /// for sleep, fixed-count batches otherwise) and appends the terminator.
    public static func packets(for records: [HistoryRecord],
                               packetsPerBatch: Int = 40,
                               terminatorPlacement: TerminatorPlacement = .auto) -> [Data] {
        guard let first = records.first else {
            return [HistoryFrame.terminator(0x55)]
        }
        let opcode = first.opcode
        var packets: [Data] = []

        if first.kind == .sleep {
            for record in records where !record.raw.isEmpty {
                packets.append(record.raw)
            }
        } else {
            var batch: [Data] = []
            let batchSize = max(1, packetsPerBatch)
            for record in records where !record.raw.isEmpty {
                batch.append(record.raw)
                if batch.count == batchSize {
                    packets.append(Data(batch.joined()))
                    batch.removeAll(keepingCapacity: true)
                }
            }
            if !batch.isEmpty {
                packets.append(Data(batch.joined()))
            }
        }

        switch terminatorPlacement {
        case .standalone:
            packets.append(HistoryFrame.terminator(opcode))
        case .appended:
            if let last = packets.indices.last {
                packets[last] = packets[last] + HistoryFrame.terminator(opcode)
            }
        case .auto:
            if opcode == 0x51, let last = packets.indices.last {
                packets[last] = packets[last] + HistoryFrame.terminator(opcode)
            } else {
                packets.append(HistoryFrame.terminator(opcode))
            }
        }
        return packets
    }

    public static func download(opcode: UInt8,
                                days: Int = 14,
                                seed: UInt64 = defaultSeed,
                                endDay: String = defaultEndDay,
                                packetsPerBatch: Int = 40,
                                terminatorPlacement: TerminatorPlacement = .auto) -> HistoryDownload {
        let packets = DemoFeed.packets(opcode: opcode,
                                       days: days,
                                       seed: seed,
                                       endDay: endDay,
                                       packetsPerBatch: packetsPerBatch,
                                       terminatorPlacement: terminatorPlacement)
        return HistoryDownloader.decode(packets: packets, opcode: opcode)
    }

    public static func allRecords(days: Int = 14,
                                 seed: UInt64 = defaultSeed,
                                 endDay: String = defaultEndDay) -> [UInt8: [HistoryRecord]] {
        let opcodes: [UInt8] = [0x51, 0x52, 0x53, 0x55, 0x56, 0x66, 0x65]
        var result: [UInt8: [HistoryRecord]] = [:]
        for opcode in opcodes {
            result[opcode] = records(opcode: opcode, days: days, seed: seed, endDay: endDay)
        }
        return result
    }

    // MARK: - Generators

    private struct DemoDay {
        let year: Int
        let month: Int
        let day: Int
        let string: String
    }

    private struct DemoRandom {
        private var state: UInt64

        init(seed: UInt64) {
            state = seed
        }

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        mutating func int(_ range: Int) -> Int {
            guard range > 0 else { return 0 }
            return Int(next() % UInt64(range))
        }
    }

    private static func makeDays(endDay: String, count: Int) -> [DemoDay] {
        guard count > 0, HumeDate.parts(endDay) != nil else { return [] }
        var days: [DemoDay] = []
        for offset in stride(from: count - 1, through: 0, by: -1) {
            guard let dayString = HumeDate.addDays(endDay, -offset),
                  let parts = HumeDate.parts(dayString) else { break }
            days.append(DemoDay(year: parts.year,
                                month: parts.month,
                                day: parts.day,
                                string: dayString))
        }
        return days
    }

    private static func bcdDateTime(_ day: DemoDay, hour: Int, minute: Int, second: Int = 0) -> [UInt8] {
        BCD.dateTime(year: day.year, month: day.month, day: day.day,
                     hour: hour, minute: minute, second: second)
    }

    private static func writeU16(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt16) {
        bytes[offset] = UInt8(value & 0xFF)
        bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
    }

    private static func writeU32(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt32) {
        bytes[offset] = UInt8(value & 0xFF)
        bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 2] = UInt8((value >> 16) & 0xFF)
        bytes[offset + 3] = UInt8((value >> 24) & 0xFF)
    }

    private static func totalsRecord(day: DemoDay, random: inout DemoRandom) -> HistoryRecord {
        let steps = UInt32(3000 + random.int(9000))
        let activeMinutes = UInt32(15 + random.int(120))
        let distanceCm = UInt32(steps / 20)
        let calories = UInt32(1200 + steps / 10)
        let exerciseSeconds = activeMinutes * 60

        var bytes = [UInt8](repeating: 0, count: 26)
        bytes[0] = 0x51
        let date = BCD.date(year: day.year, month: day.month, day: day.day)
        bytes[2] = date[0]
        bytes[3] = date[1]
        bytes[4] = date[2]
        writeU32(&bytes, 5, steps)
        writeU32(&bytes, 9, exerciseSeconds)
        writeU32(&bytes, 13, distanceCm)
        writeU32(&bytes, 17, calories)
        bytes[21] = 100  // u8 goal at stride 26
        writeU32(&bytes, 22, activeMinutes)

        guard let record = TotalsDecoder.records(Data(bytes)).first else {
            return HistoryRecord(kind: .totals, opcode: 0x51, timestamp: day.string, dateOnly: true)
        }
        return record
    }

    private static func stepsRecord(day: DemoDay, index: Int, random: inout DemoRandom) -> HistoryRecord {
        let hours = [6, 12, 18, 21]
        let hour = hours[index % hours.count]
        let steps = UInt16(400 + random.int(3600))
        let kcal = UInt16(UInt32(steps) / 10 + 20)
        let km = UInt16(UInt32(steps) / 30)

        var bytes = [UInt8](repeating: 0, count: 25)
        bytes[0] = 0x52
        let date = bcdDateTime(day, hour: hour, minute: 0)
        for index in 0..<6 { bytes[3 + index] = date[index] }
        writeU16(&bytes, 9, steps)
        writeU16(&bytes, 11, kcal)
        writeU16(&bytes, 13, km)
        for index in 0..<10 { bytes[15 + index] = UInt8(random.int(120)) }

        guard let record = StepsDecoder.records(Data(bytes)).first else {
            return HistoryRecord(kind: .steps, opcode: 0x52, timestamp: day.string)
        }
        return record
    }

    private static func heartRecord(day: DemoDay, hour: Int, minute: Int, random: inout DemoRandom) -> HistoryRecord {
        var bytes = [UInt8](repeating: 0, count: 10)
        bytes[0] = 0x55
        let date = bcdDateTime(day, hour: hour, minute: minute)
        for index in 0..<6 { bytes[3 + index] = date[index] }
        bytes[9] = UInt8(55 + random.int(36))

        guard let record = HeartRateDecoder.records(Data(bytes)).first else {
            return HistoryRecord(kind: .hr, opcode: 0x55, timestamp: day.string)
        }
        return record
    }

    private static func hrvRecord(day: DemoDay,
                                 hour: Int,
                                 minute: Int,
                                 random: inout DemoRandom,
                                 bias: Int) -> HistoryRecord {
        var bytes = [UInt8](repeating: 0, count: 15)
        bytes[0] = 0x56
        let date = bcdDateTime(day, hour: hour, minute: minute)
        for index in 0..<6 { bytes[3 + index] = date[index] }

        let hrvValue = max(0, min(255, 35 + random.int(50) + bias))
        bytes[9] = UInt8(hrvValue)
        bytes[10] = UInt8(25 + random.int(10))   // vascular age
        bytes[11] = UInt8(55 + random.int(36))    // heart rate
        bytes[12] = UInt8(5 + random.int(46))     // stress
        if hour % 6 == 0 {
            bytes[13] = UInt8(105 + random.int(31))  // systolic
            bytes[14] = UInt8(60 + random.int(26))   // diastolic
        } else {
            bytes[13] = 0
            bytes[14] = 0
        }

        guard let record = HRVDecoder.records(Data(bytes)).first else {
            return HistoryRecord(kind: .hrv, opcode: 0x56, timestamp: day.string)
        }
        return record
    }

    private static func spo2Record(day: DemoDay, hour: Int, minute: Int, random: inout DemoRandom) -> HistoryRecord {
        var bytes = [UInt8](repeating: 0, count: 10)
        bytes[0] = 0x66
        let date = bcdDateTime(day, hour: hour, minute: minute)
        for index in 0..<6 { bytes[3 + index] = date[index] }
        bytes[9] = UInt8(95 + random.int(6))

        guard let record = SpO2Decoder.records(Data(bytes)).first else {
            return HistoryRecord(kind: .spo2, opcode: 0x66, timestamp: day.string)
        }
        return record
    }

    private static func temperatureRecord(day: DemoDay,
                                          hour: Int,
                                          minute: Int,
                                          random: inout DemoRandom) -> HistoryRecord {
        var bytes = [UInt8](repeating: 0, count: 11)
        bytes[0] = 0x65
        let date = bcdDateTime(day, hour: hour, minute: minute)
        for index in 0..<6 { bytes[3 + index] = date[index] }
        let tenths = UInt16(330 + random.int(41))
        bytes[9] = UInt8(tenths & 0xFF)
        bytes[10] = UInt8((tenths >> 8) & 0xFF)

        guard let record = TemperatureDecoder.records(Data(bytes)).first else {
            return HistoryRecord(kind: .temperature, opcode: 0x65, timestamp: day.string)
        }
        return record
    }

    private static func sleepBlocks(day: DemoDay,
                                    totalOverride: Int?,
                                    random: inout DemoRandom) -> [HistoryRecord] {
        let defaultTotal = 380 + random.int(120)
        let total = min(max(totalOverride ?? defaultTotal, 0), 1440)
        // An explicit override means "this many asleep minutes", so the
        // pattern contains no awake epochs; default nights include short bouts.
        let pattern: [UInt8] = totalOverride == nil
            ? [2, 2, 1, 1, 1, 2, 2, 3, 3, 2, 5, 2]
            : [2, 2, 1, 1, 1, 2, 2, 3, 3, 2, 2, 2]

        var stages: [UInt8] = []
        stages.reserveCapacity(total)
        for minute in 0..<total {
            stages.append(pattern[minute % pattern.count])
        }

        var records: [HistoryRecord] = []
        var offset = 0
        while offset < total {
            let end = min(offset + 120, total)
            let chunk = Array(stages[offset..<end])

            var bytes = [UInt8](repeating: 0, count: 130)
            bytes[0] = 0x53
            let date = bcdDateTime(day, hour: 23, minute: 0)
            for index in 0..<6 { bytes[3 + index] = date[index] }
            bytes[9] = UInt8(chunk.count)
            for (index, stage) in chunk.enumerated() {
                bytes[10 + index] = stage
            }

            if let block = SleepDecoder.block(Data(bytes)) {
                records.append(block.asRecord)
            }
            offset = end
        }
        return records
    }
}