import Foundation
import HumeCore

struct StoredLive: Codable, Identifiable {
    let id: UUID
    let date: Date
    let hr: Int
    let spo2: Int
    let hrv: Int
    let stress: Int
    let sys: Int
    let dia: Int
    let tempC: Double
    let source: String
}

struct StoredRecord: Codable {
    let kind: String
    let opcode: UInt8
    let timestamp: String
    let dateOnly: Bool
    let raw: Data
    let steps: UInt32?
    let exerciseSeconds: UInt32?
    let distanceKm: Double?
    let caloriesKcal: Double?
    let goal: UInt32?
    let activeMinutes: UInt32?
    let stepSeries: [UInt8]?
    let value: UInt16?
    let hrv: UInt8?
    let vascularAge: UInt8?
    let heartRate: UInt8?
    let stress: UInt8?
    let bpSys: UInt8?
    let bpDia: UInt8?
    let stageCount: Int?
    let stages: [UInt8]?

    var key: String {
        kind + "|" + timestamp + "|" + raw.base64EncodedString()
    }

    func asRecord() -> HistoryRecord? {
        guard let kind = HistoryKind(rawValue: kind) else { return nil }
        return HistoryRecord(
            kind: kind,
            opcode: opcode,
            timestamp: timestamp,
            dateOnly: dateOnly,
            raw: raw,
            steps: steps,
            exerciseSeconds: exerciseSeconds,
            distanceKm: distanceKm,
            caloriesKcal: caloriesKcal,
            goal: goal,
            activeMinutes: activeMinutes,
            stepSeries: stepSeries,
            value: value,
            hrv: hrv,
            vascularAge: vascularAge,
            heartRate: heartRate,
            stress: stress,
            bpSys: bpSys,
            bpDia: bpDia,
            stageCount: stageCount,
            stages: stages
        )
    }
}

struct StoreData: Codable {
    var live: [StoredLive] = []
    var records: [StoredRecord] = []
    var deviceName: String = ""
    var deviceAddress: String?
    var firmware: String?
    var battery: Int?
    var lastUpdated: Date?
}

private struct StoreKeys {
    static let live = "live"
    static let records = "records"
    static let deviceName = "deviceName"
    static let deviceAddress = "deviceAddress"
    static let firmware = "firmware"
    static let battery = "battery"
    static let lastUpdated = "lastUpdated"
}

/// Local, on-device JSON store. No cloud, no account.
final class HumeStore {
    private let url: URL
    private var data = StoreData()

    init(fileName: String = "hume-store.json") {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Hume", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent(fileName)
        load()
    }

    private func load() {
        guard let raw = try? Data(contentsOf: url),
              let decoded = try? decoder.decode(StoreData.self, from: raw) else { return }
        data = decoded
    }

    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }()

    func save() {
        guard let encoded = try? encoder.encode(data) else { return }
        try? encoded.write(to: url, options: .atomic)
        data.lastUpdated = Date()
    }

    var live: [StoredLive] { data.live }
    var records: [HistoryRecord] { data.records.compactMap { $0.asRecord() } }
    var deviceName: String { data.deviceName }
    var deviceAddress: String? { data.deviceAddress }
    var firmware: String? { data.firmware }
    var battery: Int? { data.battery }

    func setDevice(name: String, address: String?, firmware: String?, battery: Int?) {
        if !name.isEmpty { data.deviceName = name }
        data.deviceAddress = address
        if let firmware { data.firmware = firmware }
        if let battery { data.battery = battery }
        data.lastUpdated = Date()
        save()
    }

    func addLive(_ measurement: LiveMeasurement, source: String) {
        let sample = StoredLive(
            id: UUID(),
            date: Date(),
            hr: Int(measurement.heartRate),
            spo2: Int(measurement.spo2),
            hrv: Int(measurement.hrv),
            stress: Int(measurement.stress),
            sys: Int(measurement.systolic),
            dia: Int(measurement.diastolic),
            tempC: measurement.temperatureC,
            source: source
        )
        data.live.insert(sample, at: 0)
        if data.live.count > 2000 {
            data.live.removeLast(data.live.count - 2000)
        }
        save()
    }

    func latestLive() -> StoredLive? { data.live.first }

    func live(forDay day: String) -> [StoredLive] {
        data.live.filter { HumeDate.string($0.date) == day }
    }

    @discardableResult
    func addHistory(_ records: [HistoryRecord]) -> Int {
        var existing = Set(data.records.map { $0.key })
        var added = 0
        for record in records {
            let stored = StoredRecord(
                kind: record.kind.rawValue,
                opcode: record.opcode,
                timestamp: record.timestamp,
                dateOnly: record.dateOnly,
                raw: record.raw,
                steps: record.steps,
                exerciseSeconds: record.exerciseSeconds,
                distanceKm: record.distanceKm,
                caloriesKcal: record.caloriesKcal,
                goal: record.goal,
                activeMinutes: record.activeMinutes,
                stepSeries: record.stepSeries,
                value: record.value,
                hrv: record.hrv,
                vascularAge: record.vascularAge,
                heartRate: record.heartRate,
                stress: record.stress,
                bpSys: record.bpSys,
                bpDia: record.bpDia,
                stageCount: record.stageCount,
                stages: record.stages
            )
            guard !existing.contains(stored.key) else { continue }
            data.records.append(stored)
            existing.insert(stored.key)
            added += 1
        }
        if added > 0 {
            data.lastUpdated = Date()
            save()
        }
        return added
    }

    func records(forDay day: String) -> [HistoryRecord] {
        data.records.compactMap { $0.asRecord() }.filter { record in
            if record.dateOnly {
                return record.timestamp == day
            }
            return HumeDate.dayPrefix(record.timestamp) == day
        }
    }

    func allRecords() -> [HistoryRecord] {
        data.records.compactMap { $0.asRecord() }
    }

    func clear() {
        data = StoreData()
        save()
    }
}
