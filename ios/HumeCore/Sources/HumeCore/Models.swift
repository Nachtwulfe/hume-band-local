import Foundation

public enum HistoryKind: String, Sendable, CaseIterable, Codable {
    case totals
    case steps
    case sleep
    case hr
    case hrv
    case spo2
    case temperature

    /// Opcode that produces this record type.
    public var opcode: UInt8 {
        switch self {
        case .totals: return 0x51
        case .steps: return 0x52
        case .sleep: return 0x53
        case .hr: return 0x55
        case .hrv: return 0x56
        case .spo2: return 0x66
        case .temperature: return 0x65
        }
    }

    /// Daily totals are date-only (`0x51`); every other type is timestamped.
    public var isDateOnly: Bool { self == .totals }

    /// Record stride when fixed. Totals are 26 or 27 depending on the packet.
    public var stride: Int? {
        switch self {
        case .totals: return 26
        case .steps: return 25
        case .hr, .spo2: return 10
        case .hrv: return 15
        case .temperature: return 11
        case .sleep: return 130
        }
    }
}

/// One decoded history record. Fields are optional because each record type
/// only carries its own payload; this mirrors the flat dictionaries the Python
/// collector/metrics layer uses so the numbers line up exactly.
public struct HistoryRecord: Sendable, Equatable {
    public let kind: HistoryKind
    public let opcode: UInt8
    public let timestamp: String
    public let dateOnly: Bool
    public let raw: Data

    // Daily totals (0x51, date-only) and detailed steps (0x52).
    public let steps: UInt32?
    public let exerciseSeconds: UInt32?
    public let distanceKm: Double?
    public let caloriesKcal: Double?
    public let goal: UInt32?
    public let activeMinutes: UInt32?
    public let stepSeries: [UInt8]?

    // Scalar history: HR (0x55), SpO2 (0x66), temperature (0x65).
    // Temperature is stored in tenths of a degree; see `valueCelsius`.
    public let value: UInt16?

    // HRV hourly records (0x56). Blood pressure lives here and is zero when
    // the firmware sent nothing.
    public let hrv: UInt8?
    public let vascularAge: UInt8?
    public let heartRate: UInt8?
    public let stress: UInt8?
    public let bpSys: UInt8?
    public let bpDia: UInt8?

    // Sleep blocks (0x53).
    public let stageCount: Int?
    public let stages: [UInt8]?

    public init(
        kind: HistoryKind,
        opcode: UInt8,
        timestamp: String,
        dateOnly: Bool = false,
        raw: Data = Data(),
        steps: UInt32? = nil,
        exerciseSeconds: UInt32? = nil,
        distanceKm: Double? = nil,
        caloriesKcal: Double? = nil,
        goal: UInt32? = nil,
        activeMinutes: UInt32? = nil,
        stepSeries: [UInt8]? = nil,
        value: UInt16? = nil,
        hrv: UInt8? = nil,
        vascularAge: UInt8? = nil,
        heartRate: UInt8? = nil,
        stress: UInt8? = nil,
        bpSys: UInt8? = nil,
        bpDia: UInt8? = nil,
        stageCount: Int? = nil,
        stages: [UInt8]? = nil
    ) {
        self.kind = kind
        self.opcode = opcode
        self.timestamp = timestamp
        self.dateOnly = dateOnly
        self.raw = raw
        self.steps = steps
        self.exerciseSeconds = exerciseSeconds
        self.distanceKm = distanceKm
        self.caloriesKcal = caloriesKcal
        self.goal = goal
        self.activeMinutes = activeMinutes
        self.stepSeries = stepSeries
        self.value = value
        self.hrv = hrv
        self.vascularAge = vascularAge
        self.heartRate = heartRate
        self.stress = stress
        self.bpSys = bpSys
        self.bpDia = bpDia
        self.stageCount = stageCount
        self.stages = stages
    }

    /// Temperature in degrees Celsius (the wire value is tenths of a degree).
    public var valueCelsius: Double? {
        guard kind == .temperature, let value else { return nil }
        return Rounding.even(Double(value) / 10.0, 1)
    }

    public var deepMinutes: Int { stages?.filter { $0 == 1 }.count ?? 0 }
    public var lightMinutes: Int { stages?.filter { $0 == 2 }.count ?? 0 }
    public var remMinutes: Int { stages?.filter { $0 == 3 }.count ?? 0 }
    public var awakeMinutes: Int { stages?.filter { $0 == 5 }.count ?? 0 }
    public var asleepMinutes: Int { deepMinutes + lightMinutes + remMinutes }

    /// Non-zero blood pressure pair, or nil when the firmware sent nothing.
    public var bloodPressure: (sys: UInt8, dia: UInt8)? {
        guard let sys = bpSys, let dia = bpDia, sys > 0, dia > 0 else { return nil }
        return (sys, dia)
    }
}

/// A single 130-byte sleep block: `[9]` = stage minute count, then one stage
/// byte per minute (1 deep, 2 light, 3 REM, 5 awake).
public struct SleepBlock: Sendable, Equatable {
    public static let blockSize = 130

    public let timestamp: String
    public let count: Int
    public let stages: [UInt8]
    public let raw: Data

    public var deepMinutes: Int { stages.filter { $0 == 1 }.count }
    public var lightMinutes: Int { stages.filter { $0 == 2 }.count }
    public var remMinutes: Int { stages.filter { $0 == 3 }.count }
    public var awakeMinutes: Int { stages.filter { $0 == 5 }.count }
    public var asleepMinutes: Int { deepMinutes + lightMinutes + remMinutes }

    public init(timestamp: String, count: Int, stages: [UInt8], raw: Data) {
        self.timestamp = timestamp
        self.count = count
        self.stages = stages
        self.raw = raw
    }

    public var asRecord: HistoryRecord {
        HistoryRecord(kind: .sleep, opcode: 0x53, timestamp: timestamp,
                      raw: raw, stageCount: count, stages: stages)
    }
}

public enum SleepStage: Int, Sendable, Equatable {
    case deep = 1
    case light = 2
    case rem = 3
    case awake = 5

    public init?(code: Int) {
        self.init(rawValue: code)
    }

    public var name: String {
        switch self {
        case .deep: return "deep"
        case .light: return "light"
        case .rem: return "REM"
        case .awake: return "awake"
        }
    }

    public static func name(forCode code: Int) -> String? {
        SleepStage(rawValue: code)?.name
    }
}

/// One night of sleep, grouped by the date the band recorded it. `totalMinutes`
/// is asleep time (deep + light + REM); awake time is tracked separately and is
/// part of the efficiency denominator, matching the reference metrics.
public struct SleepNight: Sendable, Equatable, Identifiable {
    public var date: String
    public var deepMinutes: Int
    public var lightMinutes: Int
    public var remMinutes: Int
    public var awakeMinutes: Int
    public var blocks: Int

    public var totalMinutes: Int { deepMinutes + lightMinutes + remMinutes }

    public var efficiency: Double? {
        let denominator = totalMinutes + awakeMinutes
        guard denominator > 0 else { return nil }
        return Rounding.even(100.0 * Double(totalMinutes) / Double(denominator), 1)
    }

    public init(date: String, deep: Int = 0, light: Int = 0, rem: Int = 0,
                awake: Int = 0, blocks: Int = 1) {
        self.date = date
        self.deepMinutes = deep
        self.lightMinutes = light
        self.remMinutes = rem
        self.awakeMinutes = awake
        self.blocks = blocks
    }

    public var id: String { date }
}

public struct HRVBaseline: Sendable, Equatable {
    public let days: Int
    public let count: Int
    public let mean: Double
    public let standardDeviation: Double
}

public struct RecoveryWeights: Sendable, Equatable {
    public let hrv: Double
    public let restingHR: Double
    public let sleep: Double

    public static let standard = RecoveryWeights(hrv: 0.4, restingHR: 0.2, sleep: 0.4)

    public init(hrv: Double, restingHR: Double, sleep: Double) {
        self.hrv = hrv
        self.restingHR = restingHR
        self.sleep = sleep
    }
}

/// 0-100 recovery heuristic: HRV 40%, resting HR 20%, sleep 40% vs a 420 min
/// target. Not medical advice.
public struct RecoveryScore: Sendable, Equatable {
    public let date: String
    public let score: Int
    public let hrv: Double
    public let restingHR: Double
    public let sleep: Double
    public let weights: RecoveryWeights
    public let notes: [String]

    public var parts: [String: Double] {
        ["hrv": hrv, "rhr": restingHR, "sleep": sleep]
    }

    public init(date: String, score: Int, hrv: Double, restingHR: Double, sleep: Double,
                weights: RecoveryWeights = .standard, notes: [String] = []) {
        self.date = date
        self.score = score
        self.hrv = hrv
        self.restingHR = restingHR
        self.sleep = sleep
        self.weights = weights
        self.notes = notes
    }
}

/// Everything the band knows about one calendar day, shaped like the Python
/// `daily()` rollup. Missing data stays nil rather than becoming zero.
public struct DailySummary: Sendable, Equatable {
    public var date: String
    public var steps: UInt32?
    public var exerciseSeconds: UInt32?
    public var distanceKm: Double?
    public var caloriesKcal: Double?
    public var goal: UInt32?
    public var activeMinutes: UInt32?

    public var heartRateMin: Int?
    public var heartRateMax: Int?
    public var heartRateMean: Double?
    public var hrvMean: Double?
    public var stressMean: Double?

    public var bloodPressureReadings: Int?
    public var bpSysMean: Int?
    public var bpDiaMean: Int?
    public var bpSysMin: Int?
    public var bpSysMax: Int?
    public var bpDiaMin: Int?
    public var bpDiaMax: Int?

    public var spo2Mean: Double?
    public var temperatureMeanC: Double?
    public var sleep: SleepNight?

    /// Mean skin temperature in degrees Fahrenheit for display.
    public var temperatureMeanF: Double? {
        temperatureMeanC.map { Temperature.fahrenheit($0) }
    }

    public init(
        date: String = "",
        steps: UInt32? = nil,
        exerciseSeconds: UInt32? = nil,
        distanceKm: Double? = nil,
        caloriesKcal: Double? = nil,
        goal: UInt32? = nil,
        activeMinutes: UInt32? = nil,
        heartRateMin: Int? = nil,
        heartRateMax: Int? = nil,
        heartRateMean: Double? = nil,
        hrvMean: Double? = nil,
        stressMean: Double? = nil,
        bloodPressureReadings: Int? = nil,
        bpSysMean: Int? = nil,
        bpDiaMean: Int? = nil,
        bpSysMin: Int? = nil,
        bpSysMax: Int? = nil,
        bpDiaMin: Int? = nil,
        bpDiaMax: Int? = nil,
        spo2Mean: Double? = nil,
        temperatureMeanC: Double? = nil,
        sleep: SleepNight? = nil
    ) {
        self.date = date
        self.steps = steps
        self.exerciseSeconds = exerciseSeconds
        self.distanceKm = distanceKm
        self.caloriesKcal = caloriesKcal
        self.goal = goal
        self.activeMinutes = activeMinutes
        self.heartRateMin = heartRateMin
        self.heartRateMax = heartRateMax
        self.heartRateMean = heartRateMean
        self.hrvMean = hrvMean
        self.stressMean = stressMean
        self.bloodPressureReadings = bloodPressureReadings
        self.bpSysMean = bpSysMean
        self.bpDiaMean = bpDiaMean
        self.bpSysMin = bpSysMin
        self.bpSysMax = bpSysMax
        self.bpDiaMin = bpDiaMin
        self.bpDiaMax = bpDiaMax
        self.spo2Mean = spo2Mean
        self.temperatureMeanC = temperatureMeanC
        self.sleep = sleep
    }
}