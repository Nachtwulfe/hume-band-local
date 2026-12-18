import Foundation
import HumeCore

struct BridgeRecord {
    let type: String
    let deviceTime: String
    let payload: [String: Any]

    func int(_ key: String) -> Int? {
        (payload[key] as? NSNumber)?.intValue ?? (payload[key] as? String).flatMap(Int.init)
    }

    func uint8(_ key: String) -> UInt8? {
        int(key).map { UInt8(clamping: $0) }
    }

    func uint32(_ key: String) -> UInt32? {
        int(key).map { UInt32(clamping: $0) }
    }

    func double(_ key: String) -> Double? {
        (payload[key] as? NSNumber)?.doubleValue ?? (payload[key] as? String).flatMap(Double.init)
    }

    func stages() -> [UInt8]? {
        guard let raw = payload["stages"] as? [Any] else { return nil }
        return raw.compactMap { ($0 as? NSNumber)?.uint8Value }
    }

    func asHistoryRecord() -> HistoryRecord? {
        let kind: HistoryKind
        switch type {
        case "total": kind = .totals
        case "steps": kind = .steps
        case "sleep": kind = .sleep
        case "hr": kind = .hr
        case "hrv": kind = .hrv
        case "spo2_auto", "spo2": kind = .spo2
        case "temp_axil", "temp": kind = .temperature
        default: return nil
        }
        let stages = stages()
        let distance = double("distance_km") ?? double("distanceKm")
        let calories = double("calories_kcal") ?? double("caloriesKcal")
        let stepSeries = (payload["step_series"] as? [Any])?.compactMap { ($0 as? NSNumber)?.uint8Value }
        return HistoryRecord(
            kind: kind,
            opcode: kind.opcode,
            timestamp: deviceTime,
            dateOnly: kind == .totals,
            raw: Data(),
            steps: uint32("steps"),
            exerciseSeconds: uint32("exercise"),
            distanceKm: distance,
            caloriesKcal: calories,
            goal: uint32("goal"),
            activeMinutes: uint32("active_minutes") ?? uint32("activeMinutes"),
            stepSeries: stepSeries,
            value: uint16Value("value"),
            hrv: uint8("hrv"),
            vascularAge: uint8("vascular_aging") ?? uint8("vascularAge"),
            heartRate: uint8("hr") ?? uint8("heartRate"),
            stress: uint8("stress"),
            bpSys: uint8("bp_sys") ?? uint8("bpSys"),
            bpDia: uint8("bp_dia") ?? uint8("bpDia"),
            stageCount: int("count").map { Int($0) },
            stages: stages
        )
    }

    private func uint16Value(_ key: String) -> UInt16? {
        int(key).map { UInt16(clamping: $0) }
    }
}

@MainActor
final class HumeBridgeClient {
    var onLive: ((LiveMeasurement) -> Void)?
    var onStatus: ((String) -> Void)?
    var onBattery: ((Int) -> Void)?
    var onRecords: (([BridgeRecord]) -> Void)?
    var onError: ((String) -> Void)?

    private var session: URLSession?
    private var websocket: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var baseURL: URL?
    private var token = ""
    private var intentionallyClosed = true
    private var retries = 0

    func connect(urlString: String, token: String) {
        let trimmedURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmedURL) else {
            onError?("Collector URL is not valid")
            return
        }
        disconnect()
        self.baseURL = url
        self.token = trimmedToken
        intentionallyClosed = false
        retries = 0
        let config = URLSessionConfiguration.default
        config.httpAdditionalHeaders = ["Authorization": "Bearer \(token)"]
        config.timeoutIntervalForRequest = 15
        session = URLSession(configuration: config)
        open()
    }

    func disconnect() {
        intentionallyClosed = true
        receiveTask?.cancel()
        reconnectTask?.cancel()
        receiveTask = nil
        reconnectTask = nil
        websocket?.cancel(with: .normalClosure, reason: nil)
        websocket = nil
        session = nil
    }

    private func open() {
        guard let baseURL, !token.isEmpty, !intentionallyClosed, let session else { return }
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.scheme = baseURL.scheme == "http" ? "ws" : "wss"
        guard let url = components?.url?.appendingPathComponent("ws") else {
            onError?("Collector URL is not valid")
            return
        }
        let websocket = session.webSocketTask(with: url)
        self.websocket = websocket
        websocket.resume()
        onStatus?("Connecting to collector…")
        receiveTask = Task { [weak self] in
            guard let self else { return }
            await self.receiveLoop()
        }
    }

    private func receiveLoop() async {
        while !Task.isCancelled, let websocket {
            do {
                let message = try await websocket.receive()
                switch message {
                case .string(let text):
                    handle(text)
                case .data(let data):
                    if let text = String(data: data, encoding: .utf8) { handle(text) }
                default:
                    break
                }
            } catch {
                if intentionallyClosed { return }
                onError?("Collector connection lost: \(error.localizedDescription)")
                scheduleReconnect()
                return
            }
        }
    }

    private func handle(_ text: String) {
        guard let data = text.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = obj["type"] as? String else { return }
        switch type {
        case "live":
            let number: (String) -> NSNumber? = { key in obj[key] as? NSNumber }
            let hr = number("hr")?.intValue ?? 0
            let spo2 = number("spo2")?.intValue ?? 0
            let hrv = number("hrv")?.intValue ?? 0
            let stress = number("stress")?.intValue ?? 0
            let sys = number("sys")?.intValue ?? 0
            let dia = number("dia")?.intValue ?? 0
            let temp = number("temp_c")?.doubleValue ?? 0
            let tenths = UInt16(max(0, min(65535, Int((temp * 10).rounded()))))
            let raw = Data([
                0x28, 2,
                UInt8(max(0, min(255, hr))),
                UInt8(max(0, min(255, spo2))),
                UInt8(max(0, min(255, hrv))),
                UInt8(max(0, min(255, stress))),
                UInt8(max(0, min(255, sys))),
                UInt8(max(0, min(255, dia))),
                UInt8(tenths & 0xFF),
                UInt8((tenths >> 8) & 0xFF)
            ])
            let measurement = LiveMeasurement(
                type: 2,
                heartRate: UInt8(max(0, min(255, hr))),
                spo2: UInt8(max(0, min(255, spo2))),
                hrv: UInt8(max(0, min(255, hrv))),
                stress: UInt8(max(0, min(255, stress))),
                systolic: UInt8(max(0, min(255, sys))),
                diastolic: UInt8(max(0, min(255, dia))),
                temperatureTenths: tenths,
                temperatureC: temp,
                raw: raw
            )
            onLive?(measurement)
        case "status":
            if let state = obj["state"] as? String { onStatus?(state) }
            // The bridge includes the last battery reading in every status
            // message (and in the initial snapshot on connect).
            if let pct = (obj["battery"] as? NSNumber)?.intValue { onBattery?(pct) }
        default:
            break
        }
    }

    private func scheduleReconnect() {
        guard !intentionallyClosed else { return }
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self, !self.intentionallyClosed else { return }
            self.open()
        }
    }

    func fetchRecords(days: Int = 7, end: String? = nil) async throws -> [BridgeRecord] {
        guard let baseURL, let session else { return [] }
        var components = URLComponents(url: baseURL.appendingPathComponent("api/records"), resolvingAgainstBaseURL: false)!
        var items = [URLQueryItem(name: "days", value: String(max(1, min(days, 90))))]
        if let end { items.append(URLQueryItem(name: "end", value: end)) }
        components.queryItems = items
        var request = URLRequest(url: components.url!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rows = obj["records"] as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard let type = row["type"] as? String,
                  let deviceTime = row["device_time"] as? String,
                  let payload = row["payload"] as? [String: Any] else { return nil }
            return BridgeRecord(type: type, deviceTime: deviceTime, payload: payload)
        }
    }
}


