import Foundation

enum BinaryReader {
    static func u16le(_ data: Data, _ offset: Int) -> Int {
        Int(data[offset]) | (Int(data[offset + 1]) << 8)
    }

    static func u32le(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}

enum HistoryTimestamp {
    /// Parses the BCD calendar bytes of a record.
    ///
    /// Full records carry yy mm dd HH MM SS at +3..+8; daily totals are
    /// date-only at +2..+4. Returns nil when the BCD is out of range (the
    /// reference implementation drops those rows from the dated results).
    static func parse(_ record: Data, dateOnly: Bool) -> String? {
        let start = dateOnly ? 2 : 3
        let end = start + 3
        guard record.count >= end else { return nil }
        let year = 2000 + BCD.decode(record[start])
        let month = BCD.decode(record[start + 1])
        let day = BCD.decode(record[start + 2])

        var hour = 0
        var minute = 0
        var second = 0
        if !dateOnly {
            guard record.count >= start + 6 else { return nil }
            hour = BCD.decode(record[start + 3])
            minute = BCD.decode(record[start + 4])
            second = BCD.decode(record[start + 5])
        }

        guard (1...12).contains(month),
              (1...31).contains(day),
              hour < 24, minute < 60, second < 60 else { return nil }

        if dateOnly {
            return String(format: "%04d-%02d-%02d", year, month, day)
        }
        return String(format: "%04d-%02d-%02dT%02d:%02d:%02d",
                      year, month, day, hour, minute, second)
    }
}

/// Daily totals (0x51): date-only at +2..+4, u32 steps at +5, u32 exercise
/// seconds at +9, u32 distance/100 at +13, u32 calories/100 at +17, goal at
/// +21 (u8 on a 26-byte record, u16 on a 27-byte record), active minutes as a
/// u32 at `stride - 4`.
public enum TotalsDecoder {
    /// Mirrors the vendored `totals_stride`: 26 when the length is a multiple
    /// of 26, else 27, with a trailing 2-byte terminator allowance.
    public static func stride(forPacket packet: Data) -> Int {
        let length = packet.count
        if length != 2 {
            if length % 26 == 0 { return 26 }
            if length % 27 == 0 { return 27 }
            if (length - 2) % 26 == 0 { return 26 }
        }
        return 27
    }

    public static func records(_ packet: Data, stride: Int? = nil) -> [HistoryRecord] {
        let packet = Data(packet)
        let stride = stride ?? TotalsDecoder.stride(forPacket: packet)
        guard stride > 0 else { return [] }
        var records: [HistoryRecord] = []
        var offset = 0
        while offset + stride <= packet.count {
            let record = Data(packet[offset..<(offset + stride)])
            if let timestamp = HistoryTimestamp.parse(record, dateOnly: true) {
                let steps = BinaryReader.u32le(record, 5)
                let exercise = BinaryReader.u32le(record, 9)
                let distance = Rounding.even(Double(BinaryReader.u32le(record, 13)) / 100.0, 2)
                let calories = Rounding.even(Double(BinaryReader.u32le(record, 17)) / 100.0, 2)
                let goal: UInt32 = stride == 26
                    ? UInt32(record[21])
                    : UInt32(BinaryReader.u16le(record, 21))
                let active = BinaryReader.u32le(record, stride - 4)
                records.append(HistoryRecord(
                    kind: .totals,
                    opcode: 0x51,
                    timestamp: timestamp,
                    dateOnly: true,
                    raw: Data(record),
                    steps: steps,
                    exerciseSeconds: exercise,
                    distanceKm: distance,
                    caloriesKcal: calories,
                    goal: goal,
                    activeMinutes: active
                ))
            }
            offset += stride
        }
        return records
    }
}

/// Detailed daily steps (0x52, stride 25): u16 steps at +9, u16 kcal/100 at
/// +11, u16 km/100 at +13, then ten sub-interval step counts at +15..+24.
public enum StepsDecoder {
    public static let stride = 25

    public static func records(_ packet: Data) -> [HistoryRecord] {
        let packet = Data(packet)
        var records: [HistoryRecord] = []
        var offset = 0
        while offset + stride <= packet.count {
            let record = Data(packet[offset..<(offset + stride)])
            if let timestamp = HistoryTimestamp.parse(record, dateOnly: false) {
                records.append(HistoryRecord(
                    kind: .steps,
                    opcode: 0x52,
                    timestamp: timestamp,
                    raw: Data(record),
                    steps: UInt32(BinaryReader.u16le(record, 9)),
                    distanceKm: Rounding.even(Double(BinaryReader.u16le(record, 13)) / 100.0, 2),
                    caloriesKcal: Rounding.even(Double(BinaryReader.u16le(record, 11)) / 100.0, 2),
                    stepSeries: Array(record[15..<25])
                ))
            }
            offset += stride
        }
        return records
    }
}

/// Heart rate (0x55, stride 10): one u8 bpm at +9.
public enum HeartRateDecoder {
    public static let stride = 10

    public static func records(_ packet: Data) -> [HistoryRecord] {
        ScalarHistoryDecoder.records(packet, kind: .hr, stride: HeartRateDecoder.stride)
    }
}

/// HRV hourly records (0x56, stride 15): hrv +9, vascular age +10, hr +11,
/// stress +12, systolic +13, diastolic +14.
public enum HRVDecoder {
    public static let stride = 15

    public static func records(_ packet: Data) -> [HistoryRecord] {
        let packet = Data(packet)
        var records: [HistoryRecord] = []
        var offset = 0
        while offset + stride <= packet.count {
            let record = Data(packet[offset..<(offset + stride)])
            if let timestamp = HistoryTimestamp.parse(record, dateOnly: false) {
                records.append(HistoryRecord(
                    kind: .hrv,
                    opcode: 0x56,
                    timestamp: timestamp,
                    raw: Data(record),
                    hrv: record[9],
                    vascularAge: record[10],
                    heartRate: record[11],
                    stress: record[12],
                    bpSys: record[13],
                    bpDia: record[14]
                ))
            }
            offset += stride
        }
        return records
    }
}

/// SpO2 (0x66, stride 10): one u8 percent at +9.
public enum SpO2Decoder {
    public static let stride = 10

    public static func records(_ packet: Data) -> [HistoryRecord] {
        ScalarHistoryDecoder.records(packet, kind: .spo2, stride: SpO2Decoder.stride)
    }
}

/// Axillary temperature (0x65, stride 11): u16 LE tenths of a degree at +9.
public enum TemperatureDecoder {
    public static let stride = 11

    public static func records(_ packet: Data) -> [HistoryRecord] {
        ScalarHistoryDecoder.records(packet, kind: .temperature, stride: TemperatureDecoder.stride)
    }
}

enum ScalarHistoryDecoder {
    static func records(_ packet: Data, kind: HistoryKind, stride: Int) -> [HistoryRecord] {
        let packet = Data(packet)
        guard stride > 0 else { return [] }
        var records: [HistoryRecord] = []
        var offset = 0
        while offset + stride <= packet.count {
            let record = Data(packet[offset..<(offset + stride)])
            guard let timestamp = HistoryTimestamp.parse(record, dateOnly: false) else {
                offset += stride
                continue
            }
            let value: UInt16 = kind == .temperature
                ? UInt16(BinaryReader.u16le(record, 9))
                : UInt16(record[9])
            records.append(HistoryRecord(
                kind: kind,
                opcode: kind.opcode,
                timestamp: timestamp,
                raw: Data(record),
                value: value
            ))
            offset += stride
        }
        return records
    }
}

/// Sleep (0x53): a 130-byte block, `[9]` = stage minute count, then one stage
/// byte per minute. Packets are 130 bytes; the decoder tolerates concatenated
/// blocks and ignores a trailing partial block.
public enum SleepDecoder {
    public static let blockSize = SleepBlock.blockSize

    public static func block(_ packet: Data) -> SleepBlock? {
        let packet = Data(packet)
        guard packet.count == blockSize else { return nil }
        let count = Int(packet[9])
        guard count <= blockSize - 10 else { return nil }
        let stages = Array(packet[10..<(10 + count)])
        guard let timestamp = HistoryTimestamp.parse(packet, dateOnly: false) else { return nil }
        return SleepBlock(timestamp: timestamp, count: count, stages: stages, raw: packet)
    }

    public static func records(_ packet: Data) -> [HistoryRecord] {
        let packet = Data(packet)
        guard packet.count >= blockSize else { return block(packet).map { [$0.asRecord] } ?? [] }
        var records: [HistoryRecord] = []
        var offset = 0
        while offset + blockSize <= packet.count {
            let chunk = Data(packet[offset..<(offset + blockSize)])
            if let block = block(chunk) {
                records.append(block.asRecord)
            }
            offset += blockSize
        }
        return records
    }
}

/// Dispatches a notification (after terminator stripping) to the right decoder.
public enum HistoryRecordDecoder {
    public static func records(_ packet: Data, opcode: UInt8) -> [HistoryRecord] {
        let packet = Data(packet)
        switch opcode {
        case 0x51: return TotalsDecoder.records(packet)
        case 0x52: return StepsDecoder.records(packet)
        case 0x53: return SleepDecoder.records(packet)
        case 0x55: return HeartRateDecoder.records(packet)
        case 0x56: return HRVDecoder.records(packet)
        case 0x66: return SpO2Decoder.records(packet)
        case 0x65: return TemperatureDecoder.records(packet)
        default: return []
        }
    }
}