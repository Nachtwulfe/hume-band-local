import Foundation

/// The `0x28` live measurement notification.
///
/// `[1]=type (1 HRV, 2 heart, 3 SpO2, 4 temp), [2]=HR, [3]=SpO2, [4]=HRV,
/// [5]=stress, [6]=sys, [7]=dia, [8..9]=temp x 0.1 degC (uint16 LE)`.
///
/// Every type carries the full panel; the type byte only says what the band was
/// asked to measure. Off-wrist the frame is well formed with a zero heart rate,
/// and zeros in the other fields mean "firmware sent nothing".
public enum LiveType: Int, Sendable, CaseIterable {
    case hrv = 1
    case heart = 2
    case spo2 = 3
    case temperature = 4

    public var name: String {
        switch self {
        case .hrv: return "HRV"
        case .heart: return "heart"
        case .spo2: return "SpO2"
        case .temperature: return "temperature"
        }
    }
}

public enum LiveIssue: String, Sendable, CaseIterable {
    case unknownType
    case offWrist
    case implausibleHeartRate
    case implausibleSpO2
    case implausibleHRV
    case implausibleStress
    case implausibleBloodPressure
    case implausibleTemperature
}

public struct LiveMeasurement: Sendable, Equatable {
    public let type: UInt8
    public let heartRate: UInt8
    public let spo2: UInt8
    public let hrv: UInt8
    public let stress: UInt8
    public let systolic: UInt8
    public let diastolic: UInt8
    public let temperatureTenths: UInt16
    public let temperatureC: Double
    public let raw: Data

    public init(type: UInt8, heartRate: UInt8, spo2: UInt8, hrv: UInt8, stress: UInt8,
                systolic: UInt8, diastolic: UInt8, temperatureTenths: UInt16,
                temperatureC: Double, raw: Data) {
        self.type = type
        self.heartRate = heartRate
        self.spo2 = spo2
        self.hrv = hrv
        self.stress = stress
        self.systolic = systolic
        self.diastolic = diastolic
        self.temperatureTenths = temperatureTenths
        self.temperatureC = temperatureC
        self.raw = raw
    }

    public var typeName: String {
        LiveType(rawValue: Int(type))?.name ?? "unknown"
    }

    public var isOffWrist: Bool { heartRate == 0 }

    public var issues: [LiveIssue] {
        var found: [LiveIssue] = []
        if LiveType(rawValue: Int(type)) == nil { found.append(.unknownType) }
        if heartRate == 0 {
            found.append(.offWrist)
        } else if !(1...220).contains(heartRate) {
            found.append(.implausibleHeartRate)
        }
        if spo2 != 0 && !(60...100).contains(spo2) { found.append(.implausibleSpO2) }
        if hrv > 200 { found.append(.implausibleHRV) }
        if stress > 100 { found.append(.implausibleStress) }
        if systolic > 0 || diastolic > 0 {
            let sysOK = (60...260).contains(Int(systolic))
            let diaOK = (40...200).contains(Int(diastolic))
            if !sysOK || !diaOK || systolic <= diastolic {
                found.append(.implausibleBloodPressure)
            }
        }
        if temperatureTenths != 0 && !(250...450).contains(temperatureTenths) {
            found.append(.implausibleTemperature)
        }
        return found
    }

    /// False for implausible/unknown values; off-wrist zeros are a valid state.
    public var isValid: Bool {
        !issues.contains { issue in
            if case .offWrist = issue { return false }
            return true
        }
    }

    // MARK: - Sanitized values

    /// nil when the wire value is implausible; 0 stays 0 (not measured).
    public var sanitizedHeartRate: UInt8? {
        heartRate == 0 || (1...220).contains(heartRate) ? heartRate : nil
    }

    public var sanitizedSpO2: UInt8? {
        spo2 == 0 || (60...100).contains(spo2) ? spo2 : nil
    }

    public var sanitizedHRV: UInt8? { hrv <= 200 ? hrv : nil }

    public var sanitizedStress: UInt8? { stress <= 100 ? stress : nil }

    public var sanitizedSystolic: UInt8? {
        systolic == 0 || (60...260).contains(Int(systolic)) ? systolic : nil
    }

    public var sanitizedDiastolic: UInt8? {
        diastolic == 0 || (40...200).contains(diastolic) ? diastolic : nil
    }

    public var sanitizedTemperatureC: Double? {
        temperatureTenths == 0 || (250...450).contains(temperatureTenths) ? temperatureC : nil
    }

    /// Sanitized temperature in degrees Fahrenheit for display.
    public var sanitizedTemperatureF: Double? {
        sanitizedTemperatureC.map { Temperature.fahrenheit($0) }
    }

    public var bloodPressure: (sys: UInt8, dia: UInt8)? {
        guard let sys = sanitizedSystolic, let dia = sanitizedDiastolic,
              sys > 0, dia > 0, sys > dia else { return nil }
        return (sys, dia)
    }

    // MARK: - Decoding

    /// Decodes a live notification. Returns nil when the payload is not a
    /// `0x28` measurement (wrong opcode, too short, or a firmware rejection).
    public static func decode(_ data: Data) -> LiveMeasurement? {
        guard data.count >= 10, data[0] == 0x28 else { return nil }
        guard data[1] != 0xFF else { return nil }  // firmware rejected the command
        let temperature = UInt16(data[8]) | (UInt16(data[9]) << 8)
        return LiveMeasurement(
            type: data[1],
            heartRate: data[2],
            spo2: data[3],
            hrv: data[4],
            stress: data[5],
            systolic: data[6],
            diastolic: data[7],
            temperatureTenths: temperature,
            temperatureC: Rounding.even(Double(temperature) * 0.1, 1),
            raw: data
        )
    }
}