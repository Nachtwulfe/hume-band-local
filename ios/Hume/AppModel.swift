import Foundation
import SwiftUI
import UIKit
import HumeCore
import Security

@MainActor
final class AppModel: ObservableObject {
    enum Mode: String, CaseIterable, Identifiable {
        case auto = "Auto", direct = "Direct BLE", remote = "Collector"
        var id: String { rawValue }
        /// The old "Direct BLE" mode is now the on-iPhone collector; the saved
        /// raw value stays the same so an existing install keeps its mode.
        var label: String {
            switch self {
            case .auto: return "Auto"
            case .direct: return "On iPhone"
            case .remote: return "Collector"
            }
        }
    }

    @Published var live: LiveMeasurement?
    @Published var liveSource: String = "—"
    @Published var lastLiveDate: Date?
    @Published var statusText: String = "Band not connected"
    @Published var statusDetail: String = ""
    @Published var isConnected = false
    @Published var isLive = false
    @Published var isSyncing = false
    @Published var syncLabel = ""
    @Published var found: [BLEDevice] = []
    @Published var nearby: [BLEDevice] = []
    @Published var logLines: [String] = []
    @Published var isScanning = false
    @Published var isManuallyDisconnected = false
    @Published var mode: Mode = Mode(rawValue: UserDefaults.standard.string(forKey: "humeMode") ?? "") ?? .auto {
        didSet {
            UserDefaults.standard.set(mode.rawValue, forKey: "humeMode")
            setIdleTimer()
        }
    }
    // Leave empty unless you run the optional Mac collector; set your bridge URL/token in Settings.
    @Published var collectorURL: String = UserDefaults.standard.string(forKey: "humeCollectorURL") ?? "" {
        didSet { UserDefaults.standard.set(collectorURL, forKey: "humeCollectorURL") }
    }
    @Published var collectorToken: String = KeychainStore.read("humeCollectorToken") ?? "" {
        didSet {
            if collectorToken.isEmpty {
                KeychainStore.delete("humeCollectorToken")
            } else {
                KeychainStore.save(collectorToken, key: "humeCollectorToken")
            }
        }
    }
    @Published var demo = false
    @Published var records: [HistoryRecord] = []
    @Published var daily: DailySummary?
    @Published var recovery: RecoveryScore?
    @Published var nights: [SleepNight] = []
    @Published var selectedDay: String = HumeDate.string(Date())
    @Published var alert: String?
    /// Last battery percentage reported by the band (direct or via collector).
    @Published var battery: Int?
    @Published var batteryUpdated: Date?
    /// Telemetry from the collector running in this app (nil-free default).
    @Published var collectorStatus = LocalCollectorStatus()
    @Published var bpCalibration: BloodPressureCalibration = AppModel.loadBPCalibration() {
        didSet { AppModel.saveBPCalibration(bpCalibration) }
    }
    /// Recent valid live BP estimates, for median smoothing and cuff calibration.
    @Published var recentBP: [(sys: Int, dia: Int)] = []

    private static let bpKey = "humeBPCalibration"

    private static func loadBPCalibration() -> BloodPressureCalibration {
        guard let data = UserDefaults.standard.data(forKey: bpKey),
              let c = try? JSONDecoder().decode(BloodPressureCalibration.self, from: data) else { return .zero }
        return c
    }

    private static func saveBPCalibration(_ c: BloodPressureCalibration) {
        guard let data = try? JSONEncoder().encode(c) else { return }
        UserDefaults.standard.set(data, forKey: bpKey)
    }

    let store: HumeStore
    let ble: HumeBLE
    let bridge: HumeBridgeClient

    private var lastLiveSave = Date.distantPast
    private var demoTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var lastRefresh = Date.distantPast
    private var offWristSince: Date?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var lifecycleObservers: [NSObjectProtocol] = []

    init() {
        NSSetUncaughtExceptionHandler { exception in
            let text = """
            HUME CRASH
            name: \(exception.name.rawValue)
            reason: \(exception.reason ?? "nil")
            userInfo: \(String(describing: exception.userInfo ?? [:]))
            """
            let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            try? text.write(to: url.appendingPathComponent("hume-crash.txt"), atomically: true, encoding: .utf8)
            NSLog("HUME CRASH:\n%@", text)
        }
        let store = HumeStore()
        let ble = HumeBLE()
        let bridge = HumeBridgeClient()
        self.store = store
        self.ble = ble
        self.bridge = bridge

        ble.autoScanEnabled = (mode != .remote)
        ble.onNearby = { [weak self] devices in self?.nearby = devices }
        ble.onLog = { [weak self] lines in self?.logLines = lines }
        ble.onScanState = { [weak self] scanning in
            self?.isScanning = scanning
            guard let self, !scanning, self.mode == .auto,
                  !self.isManuallyDisconnected, !self.isConnected, self.found.isEmpty else { return }
            self.maybeFallbackToCollector()
        }

        ble.onLive = { [weak self] measurement in self?.applyLive(measurement, source: "Band") }
        ble.onStatus = { [weak self] text, connected in
            self?.statusText = text
            self?.isConnected = connected
        }
        ble.onFound = { [weak self] devices in self?.found = devices }
        ble.onSync = { [weak self] label, syncing in
            self?.syncLabel = label
            self?.isSyncing = syncing
        }
        ble.onHistory = { [weak self] records, complete in
            guard let self else { return }
            Task {
                let added = self.store.addHistory(records)
                if added > 0 || complete { self.refresh() }
            }
        }
        ble.onBattery = { [weak self] pct in self?.updateBattery(pct) }
        ble.onCollectorStatus = { [weak self] status in
            guard let self else { return }
            var enriched = status
            enriched.liveSamples = self.store.live.count
            enriched.historyRecords = self.records.count
            self.collectorStatus = enriched
        }

        bridge.onLive = { [weak self] measurement in self?.applyLive(measurement, source: "Collector") }
        bridge.onStatus = { [weak self] state in
            self?.statusText = "Collector: \(state)"
            self?.isConnected = state == "connected" || state == "starting"
            if state == "no-band" {
                self?.statusDetail = "The collector isn't holding the band. Make sure it's powered on, at home, and not connected to another phone/app."
            } else if state == "connected" || state == "starting" {
                // Don't leave the "no band" warning on screen after recovery.
                self?.statusDetail = ""
            }
        }
        bridge.onError = { [weak self] message in
            self?.statusDetail = message
        }
        bridge.onBattery = { [weak self] pct in self?.updateBattery(pct) }

        battery = store.battery
        refresh()

        // Start the on-iPhone collector automatically on launch, or hand the
        // band's single central to the Mac bridge when Collector mode was saved.
        if mode == .remote {
            ble.stopCollector()
            if !collectorURL.isEmpty, !collectorToken.isEmpty {
                connectRemote()
            }
        } else {
            ble.startCollector()
        }
        configureLifecycle()
    }

    /// A real-time collector needs the foreground: keep the screen awake while
    /// collecting (no auto-lock), take the finite background execution time iOS
    /// offers, and re-arm the stream whenever the app resumes.
    private func configureLifecycle() {
        let nc = NotificationCenter.default
        lifecycleObservers.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                                 object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.endBackgroundTask()
            self.backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "hume-on-iphone-collector") { [weak self] in
                self?.endBackgroundTask()
            }
        })
        lifecycleObservers.append(nc.addObserver(forName: UIApplication.willEnterForegroundNotification,
                                                 object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.endBackgroundTask()
            if self.mode != .remote { self.ble.resumeCollector() }
        })
        lifecycleObservers.append(nc.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                                 object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.setIdleTimer()
            // Cold launch doesn't deliver willEnterForeground, so resume here.
            if self.mode != .remote { self.ble.resumeCollector() }
        })
        setIdleTimer()
    }

    private func setIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = (mode != .remote)
    }

    private func endBackgroundTask() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }

    // MARK: - Connection

    func startDirectScan() {
        demo = false
        stopDemo()
        mode = .direct
        isManuallyDisconnected = false
        ble.startCollector()
    }

    /// Tear down and restart the phone's collector without leaving the app.
    func restartLocalCollector() {
        bridge.disconnect()
        mode = .direct
        isManuallyDisconnected = false
        ble.stopCollector()
        ble.startCollector()
        statusText = "Restarting on-iPhone collector…"
    }

    func startAuto() {
        guard mode == .auto else { return }
        isManuallyDisconnected = false
        ble.startCollector()
    }

    func setMode(_ mode: Mode) {
        self.mode = mode
        switch mode {
        case .auto, .direct:
            bridge.disconnect()
            ble.startCollector()
        case .remote:
            ble.stopCollector()
            guard !collectorURL.isEmpty, !collectorToken.isEmpty else {
                statusText = "Collector not configured"
                statusDetail = "Enter the collector URL and token."
                return
            }
            connectRemote()
        }
    }

    private func maybeFallbackToCollector() {
        guard mode == .auto, !isConnected, found.isEmpty,
              !collectorURL.isEmpty, !collectorToken.isEmpty else { return }
        statusText = "No band found locally; trying collector…"
        connectRemote()
    }

    func connectFirstFound() {
        guard let device = found.first else {
            statusText = "No band found"
            return
        }
        connect(to: device)
    }

    func connectRemote() {
        guard !collectorURL.isEmpty, URL(string: collectorURL) != nil, !collectorToken.isEmpty else {
            statusDetail = "Enter a collector URL and token."
            return
        }
        demo = false
        stopDemo()
        mode = .remote
        isManuallyDisconnected = false
        // The Mac bridge must own the band's single central; stop every local
        // auto-connect path (scan, Bluetooth power-on restore, reconnect).
        ble.stopCollector()
        bridge.connect(urlString: collectorURL, token: collectorToken)
        statusText = "Connecting to collector…"
        Task { await refreshRemoteRecords() }
        startRemoteRefresh()
    }

    func disconnect() {
        isManuallyDisconnected = true
        ble.disconnect()
        bridge.disconnect()
        isLive = false
        isConnected = false
        statusText = "Disconnected"
        statusDetail = ""
    }

    func connect(to device: BLEDevice) {
        isManuallyDisconnected = false
        ble.connect(to: device)
    }

    func forgetBand() {
        ble.forgetRememberedDevice()
        found.removeAll()
        nearby.removeAll()
        statusText = "Forgot saved band"
        statusDetail = "Tap Scan for band to look again."
    }

    func copyLog() {
        UIPasteboard.general.string = logLines.joined(separator: "\n")
    }

    func syncHistory() async {
        if mode == .remote {
            await refreshRemoteRecords()
        } else {
            await ble.pullAllHistory()
        }
    }

    func toggleLive() {
        guard mode != .remote else { return }
        let shouldPause = ble.isLive
        ble.setLivePaused(shouldPause)
        isLive = !shouldPause
    }

    // MARK: - Data

    private func applyLive(_ measurement: LiveMeasurement, source: String) {
        live = measurement
        liveSource = source
        lastLiveDate = Date()
        isLive = true
        if let bp = measurement.bloodPressure {
            recentBP.append((Int(bp.sys), Int(bp.dia)))
            if recentBP.count > 12 { recentBP.removeFirst(recentBP.count - 12) }
        }
        if !demo {
            if Date().timeIntervalSince(lastLiveSave) >= 5 {
                store.addLive(measurement, source: source)
                lastLiveSave = Date()
                if HumeDate.string(Date()) == selectedDay {
                    refreshDailyOnly()
                }
            }
        }
        checkAlert(measurement)
    }

    private func refreshDailyOnly() {
        let dayRecords = store.records(forDay: selectedDay)
        daily = HistoryMetrics.daily(dayRecords, day: selectedDay)
    }

    // MARK: - Battery & steps

    private func updateBattery(_ pct: Int) {
        guard (0...100).contains(pct) else { return }
        battery = pct
        batteryUpdated = Date()
        store.setDevice(name: store.deviceName, address: store.deviceAddress,
                        firmware: store.firmware, battery: pct)
    }

    /// Today's steps from stored history, using fresh detailed step records
    /// when the band's cumulative daily total is still in progress.
    var todaySteps: Int? {
        let today = HumeDate.string(Date())
        if selectedDay == today { return daily?.steps.map { Int($0) } }
        return HistoryMetrics.daily(store.records(forDay: today), day: today).steps.map { Int($0) }
    }

    var todayGoal: Int? {
        let today = HumeDate.string(Date())
        let goal = selectedDay == today
            ? daily?.goal
            : HistoryMetrics.daily(store.records(forDay: today), day: today).goal
        return goal.flatMap { $0 > 0 ? Int($0) : nil }
    }

    // MARK: - Blood pressure display / calibration

    /// Smoothed, optionally cuff-calibrated estimate shown in the UI.
    /// Raw frames, stored samples and CSV exports are never altered.
    var displayedBloodPressure: (sys: Int, dia: Int)? {
        guard let last = lastLiveDate, Date().timeIntervalSince(last) < 60 else { return nil }
        return bpCalibration.display(recentBP)
    }

    /// Uncalibrated median of recent frames, used as the calibration reference.
    var currentBPEstimate: (sys: Int, dia: Int)? {
        guard let last = lastLiveDate, Date().timeIntervalSince(last) < 60 else { return nil }
        return BloodPressureCalibration.median(recentBP)
    }

    /// Apply the display-only offsets to a historical mean.
    func calibratedBP(sys: Int?, dia: Int?) -> (sys: Int, dia: Int)? {
        guard let sys, let dia else { return nil }
        return bpCalibration.apply(sys: sys, dia: dia)
    }

    func calibrateBP(cuffSys: Int, cuffDia: Int) {
        guard let est = currentBPEstimate else {
            statusDetail = "No recent band BP estimate. Wear the band and wait for a live reading."
            return
        }
        guard let c = BloodPressureCalibration.fromCuff(estimateSys: est.sys, estimateDia: est.dia,
                                                        cuffSys: cuffSys, cuffDia: cuffDia) else {
            statusDetail = "Cuff values must be plausible and within \(BloodPressureCalibration.maxOffset) mmHg of the band estimate."
            return
        }
        bpCalibration = c
        statusDetail = String(format: "BP calibrated: %+d/%+d mmHg vs the band estimate. Displayed values only.",
                             c.systolicOffset, c.diastolicOffset)
    }

    func clearBPCalibration() {
        bpCalibration = .zero
        statusDetail = "BP calibration cleared; showing the band's raw estimate."
    }

    private func checkAlert(_ measurement: LiveMeasurement) {
        if let pct = battery, pct <= 15 {
            alert = "Band battery \(pct)% — charge it soon."
            return
        }
        if measurement.spo2 > 0, measurement.spo2 < 90 {
            alert = "SpO2 \(measurement.spo2)% — low. Check the band and your position."
            return
        }
        if measurement.heartRate > 120 {
            alert = "Heart rate \(measurement.heartRate) bpm — high for resting. Move, then re-check."
            return
        }
        if measurement.isOffWrist {
            if offWristSince == nil { offWristSince = Date() }
            if Date().timeIntervalSince(offWristSince!) > 120 {
                alert = "No band contact detected for over 2 minutes."
            }
        } else {
            offWristSince = nil
        }
    }

    func clearAlert() {
        alert = nil
        offWristSince = nil
    }

    func refresh() {
        let all = store.allRecords()
        records = all
        let dayRecords = store.records(forDay: selectedDay)
        daily = HistoryMetrics.daily(dayRecords, day: selectedDay)
        recovery = HistoryMetrics.recovery(all, day: selectedDay)
        nights = Array(HistoryMetrics.sleepNights(all).prefix(14))
    }

    private func refreshRemoteRecords() async {
        do {
            let remote = try await bridge.fetchRecords(days: 14)
            let records = remote.compactMap { $0.asHistoryRecord() }
            let added = store.addHistory(records)
            if added > 0 { refresh() }
            statusDetail = added > 0 ? "Archived \(added) remote records." : ""
        } catch {
            statusDetail = "Could not fetch remote history: \(error.localizedDescription)"
        }
    }

    private func startRemoteRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard let self, self.mode == .remote else { return }
                await self.refreshRemoteRecords()
            }
        }
    }

    // MARK: - Demo

    func startDemo() {
        demo = true
        mode = .direct
        ble.disconnect()
        bridge.disconnect()
        var records: [HistoryRecord] = []
        for kind in HistoryKind.allCases {
            records.append(contentsOf: DemoFeed.records(opcode: kind.opcode, days: 14))
        }
        store.addHistory(records)
        refresh()
        demoTask?.cancel()
        demoTask = Task { [weak self] in
            let readings = DemoFeed.liveReadings(count: 120)
            var index = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self else { return }
                self.applyLive(readings[index % readings.count], source: "Demo")
                index += 1
            }
        }
    }

    func stopDemo() {
        demo = false
        demoTask?.cancel()
        demoTask = nil
        refresh()
    }

    // MARK: - Export

    func exportCSVURL() -> URL? {
        let rows = store.allRecords()
        let head = "kind,timestamp,steps,exercise_seconds,distance_km,calories_kcal,goal,active_minutes,value,hrv,vascular_age,heart_rate,stress,bp_sys,bp_dia,stage_count,stages"
        var lines = [head]
        for row in rows {
            let stages = row.stages?.map(String.init).joined(separator: ";") ?? ""
            lines.append([
                row.kind.rawValue, row.timestamp,
                num(row.steps), num(row.exerciseSeconds),
                num(row.distanceKm), num(row.caloriesKcal), num(row.goal), num(row.activeMinutes),
                num(row.value), num(row.hrv), num(row.vascularAge), num(row.heartRate),
                num(row.stress), num(row.bpSys), num(row.bpDia),
                num(row.stageCount), stages
            ].joined(separator: ","))
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hume-export.csv")
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func num<T: CustomStringConvertible>(_ value: T?) -> String {
        guard let value else { return "" }
        return String(describing: value)
    }
}

enum KeychainStore {
    private static let service = Bundle.main.bundleIdentifier ?? "com.elrik.hume"

    static func save(_ value: String, key: String) -> Bool {
        guard !value.isEmpty else { return delete(key) }
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var add = query
        for (key, value) in attributes { add[key] = value }
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func read(_ key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func delete(_ key: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        return SecItemDelete(query as CFDictionary) == errSecSuccess
    }
}
