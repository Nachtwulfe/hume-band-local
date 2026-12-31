import Foundation
import CoreBluetooth
import UIKit
import HumeCore

struct BLEDevice: Identifiable, Equatable {
    let id: UUID
    let name: String
    let rssi: Int
}

@objc final class HumeBLE: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    enum LinkState: String {
        case idle, scanning, connecting, connected, error
    }

    @Published private(set) var state: LinkState = .idle
    @Published private(set) var statusText: String = "Band not connected"
    @Published private(set) var lastLive: LiveMeasurement?
    @Published private(set) var lastLiveDate: Date?
    @Published private(set) var isLive = false
    @Published private(set) var isSyncing = false
    @Published private(set) var syncLabel = ""
    @Published private(set) var found: [BLEDevice] = []
    @Published private(set) var battery: Int?
    @Published private(set) var deviceName: String?
    @Published private(set) var firmware: String?
    @Published private(set) var log: [String] = []

    var onLive: ((LiveMeasurement) -> Void)?
    var onHistory: (([HistoryRecord], Bool) -> Void)?
    var onStatus: ((String, Bool) -> Void)?
    var onBattery: ((Int) -> Void)?
    var onFound: (([BLEDevice]) -> Void)?
    var onSync: ((String, Bool) -> Void)?

    private static let serviceUUID = CBUUID(string: "FFF0")
    private static let writeUUID = CBUUID(string: "FFF6")
    private static let notifyUUID = CBUUID(string: "FFF7")
    private static let restoreID = "com.elrik.hume.central"
    private static let rememberedKey = "hume.peripheralUUID"

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var manualDisconnect = false
    var autoScanEnabled = true
    private var scanTask: Task<Void, Never>?
    private var historyTask: Task<Void, Never>?

    private var inboxLock = NSLock()
    private var inbox: [Data] = []
    private var currentKind: HistoryKind?
    private var liveFailures = 0
    private var reconnectAttempts = 0
    private var scanGeneration = 0

    @Published private(set) var isScanning = false
    @Published private(set) var nearby: [BLEDevice] = []

    var onNearby: (([BLEDevice]) -> Void)?
    var onScanState: ((Bool) -> Void)?
    var onLog: (([String]) -> Void)?
    /// Telemetry for the collector that lives in the app on this iPhone.
    var onCollectorStatus: ((LocalCollectorStatus) -> Void)?

    // MARK: - On-iPhone collector state

    private var watchdog = LiveStreamWatchdog()
    private var watchdogTask: Task<Void, Never>?
    private var sweepTask: Task<Void, Never>?
    private var lastSweep: Date?
    private var lastConnect: Date?
    private var sweeps = 0
    private var lastCollectorError: String?
    private var collectorState = "idle"
    /// Set only by the user's Pause/Resume control; the watchdog never fights it.
    private var livePaused = false
    private var lastStatusEmit = Date.distantPast
    /// When the current peripheral entered `.connecting` (stale-cache guard).
    private var connectingSince: Date?
    /// Rolling finite background-execution window, renewed on every BLE event.
    private var executionTaskID: UIBackgroundTaskIdentifier = .invalid

    /// iOS suspends CoreBluetooth delegate delivery when the app is backgrounded.
    /// Ending and re-beginning a background task on each live event keeps a
    /// finite window open as long as the band keeps talking.
    private func renewExecutionWindow() {
        let app = UIApplication.shared
        if executionTaskID != .invalid {
            app.endBackgroundTask(executionTaskID)
            executionTaskID = .invalid
        }
        executionTaskID = app.beginBackgroundTask(withName: "hume-on-iphone-collector") { [weak self] in
            guard let self else { return }
            if self.executionTaskID != .invalid {
                app.endBackgroundTask(self.executionTaskID)
                self.executionTaskID = .invalid
            }
            self.log("background execution window expired")
        }
    }

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil,
                                   options: [
                                       CBCentralManagerOptionShowPowerAlertKey: true,
                                       CBCentralManagerOptionRestoreIdentifierKey: Self.restoreID
                                   ])
        if let raw = UserDefaults.standard.string(forKey: Self.rememberedKey),
           let uuid = UUID(uuidString: raw) {
            _ = uuid
        }
    }

    /// Publish the same questions the Mac bridge's `/api/status` answers.
    private func emitStatus(force: Bool = true) {
        let now = Date()
        if !force, now.timeIntervalSince(lastStatusEmit) < 0.5 { return }
        lastStatusEmit = now
        var status = LocalCollectorStatus()
        status.state = collectorState
        status.connected = peripheral?.state == .connected
        status.paused = livePaused
        status.deviceName = peripheral?.name ?? deviceName
        status.liveFrameAge = watchdog.frameAge(at: now)
        status.restarts = watchdog.restarts
        status.reconnects = watchdog.reconnects
        status.sweeps = sweeps
        status.lastSweep = lastSweep
        status.lastConnect = lastConnect
        status.lastError = lastCollectorError
        onCollectorStatus?(status)
    }

    /// Start the on-iPhone collector: own the band's single BLE central,
    /// auto-connect to the remembered band, and keep live + history flowing.
    func startCollector() {
        autoScanEnabled = true
        prepareForDirectUse()
        collectorState = "starting"
        lastCollectorError = nil
        emitStatus()
        guard let central, central.state == .poweredOn else {
            collectorState = "waiting for Bluetooth"
            emitStatus()
            return
        }
        startCollectorLoops()
        if let uuid = rememberedUUID,
           let peripheral = central.retrievePeripherals(withIdentifiers: [uuid]).first {
            connect(peripheral)
        } else if !isScanning, peripheral?.state != .connected {
            scan()
        }
    }

    /// Hand the band back to another central (the Mac bridge or vendor app).
    /// Called when the app returns to the foreground: iOS suspends Task-based
    /// loops in the background, so re-arm and restart them on every resume.
    func resumeCollector() {
        guard autoScanEnabled else { return }
        guard peripheral?.state == .connected, writeChar != nil else {
            startCollector()
            return
        }
        // iOS freezes Task-based sweeps when the app is suspended. A sweep left
        // in isSyncing would block live re-arms and future sweeps forever; drop
        // the stalled transfer and put the live stream back first.
        if isSyncing {
            log("resume: clearing stalled history sweep")
            historyTask?.cancel()
            historyTask = nil
            currentKind = nil
            isSyncing = false
            syncLabel = ""
            onSync?(syncLabel, false)
            drainInbox()
        }
        watchdog.noteConnected(at: Date())
        startCollectorLoops()
        rearmLive()
        log("collector resumed in foreground")
        emitStatus()
    }

    func stopCollector() {
        autoScanEnabled = false
        watchdogTask?.cancel()
        watchdogTask = nil
        sweepTask?.cancel()
        sweepTask = nil
        watchdog.noteDisconnected()
        disconnect()
        collectorState = "off (collector mode)"
        emitStatus()
    }

    private func startCollectorLoops() {
        watchdogTask?.cancel()
        sweepTask?.cancel()
        // The poll must scale with the idle threshold, or a compressed watchdog
        // never fires inside its silence window.
        let poll = watchdog.pollInterval
        watchdogTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(poll * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                self.tickWatchdog()
            }
        }
        sweepTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard let self, !Task.isCancelled else { return }
                guard self.autoScanEnabled,
                      self.peripheral?.state == .connected,
                      !self.isSyncing,
                      CollectorTiming.sweepDue(now: Date(), lastSweep: self.lastSweep) else { continue }
                self.log("collector: periodic history sweep due")
                await self.pullAllHistory()
            }
        }
    }

    private func tickWatchdog() {
        let now = Date()
        // CoreBluetooth state restoration can hand back a peripheral stuck in
        // .connecting with no didConnect/didFailToConnect ever arriving. Cancel
        // that cached attempt first, then rescan; a scan over a pending connect
        // finds nothing (and a stalled notification loop can't be waited out).
        if let stuck = peripheral, stuck.state == .connecting,
           let since = connectingSince, now.timeIntervalSince(since) >= 20 {
            log("connect hung >20s; canceling cached connection and rescanning")
            connectingSince = nil
            central?.cancelPeripheralConnection(stuck)
            peripheral = nil
            writeChar = nil
            notifyChar = nil
            emitStatus()
            scanSoon(1.0)
            return
        }
        let connected = peripheral?.state == .connected
        let action: LiveStreamWatchdog.Action = isSyncing
            ? watchdog.evaluateDuringSweep(now: now, connected: connected, paused: livePaused)
            : watchdog.evaluate(now: now, connected: connected, syncing: false, paused: livePaused)
        switch action {
        case .none:
            break
        case .rearm:
            log("watchdog re-arm (\(isSyncing ? "during sweep" : "silent stream"))")
            rearmLive()
        case .reconnect:
            lastCollectorError = "Live stream silent after \(watchdog.restarts) restarts; reconnecting."
            log("watchdog reconnect (silent link)")
            // A silent OS-level drop can leave CoreBluetooth reporting connected.
            if let peripheral { central?.cancelPeripheralConnection(peripheral) }
            watchdog.noteDisconnected()
        }
        emitStatus()
    }

    private func log(_ message: String) {
        let line = "\(Date().formatted(date: .omitted, time: .standard))  \(message)"
        log.insert(line, at: 0)
        if log.count > 200 { log.removeLast() }
        onLog?(log)
        appendLogFile(line)
    }

    /// The on-iPhone collector has no server to query, so keep a small readable
    /// log in the app container (Settings → Copy log reads the in-memory copy).
    private lazy var logFileURL: URL = {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Hume", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("collector.log")
    }()

    private func appendLogFile(_ line: String) {
        guard let data = (line + "\n").data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: logFileURL) {
            try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: logFileURL, options: .atomic)
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: logFileURL.path),
           let size = attrs[.size] as? Int, size > 200_000 {
            let text = (try? String(contentsOf: logFileURL, encoding: .utf8)) ?? ""
            let kept = text.split(separator: "\n", omittingEmptySubsequences: false).suffix(400).joined(separator: "\n")
            try? (kept + "\n").write(to: logFileURL, atomically: true, encoding: .utf8)
        }
    }

    private func set(_ state: LinkState, _ text: String, connected: Bool? = nil) {
        self.state = state
        statusText = text
        collectorState = state.rawValue
        onStatus?(text, connected ?? (state == .connected))
        emitStatus()
    }

    var rememberedUUID: UUID? {
        get { UserDefaults.standard.string(forKey: Self.rememberedKey).flatMap(UUID.init) }
        set {
            if let newValue { UserDefaults.standard.set(newValue.uuidString, forKey: Self.rememberedKey) }
            else { UserDefaults.standard.removeObject(forKey: Self.rememberedKey) }
        }
    }

    // MARK: - Scanning / connecting

    func scan() {
        guard let central, central.state == .poweredOn else {
            set(.error, "Bluetooth is not available")
            return
        }
        scanGeneration += 1
        scanTask?.cancel()
        central.stopScan()
        found.removeAll()
        nearby.removeAll()
        onFound?(found)
        onNearby?(nearby)
        isLive = false
        isScanning = true
        onScanState?(true)
        set(.scanning, "Scanning for Hume band…")
        log("scan start")
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        let generation = scanGeneration
        scanTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard let self, !Task.isCancelled, generation == self.scanGeneration else { return }
            self.central?.stopScan()
            self.isScanning = false
            self.onScanState?(false)
            let nearest = self.nearby.prefix(5).map { "\($0.name) \($0.rssi)" }
            self.log("scan done: \(self.found.count) Hume match(es), \(self.nearby.count) nearby; nearest: \(nearest.joined(separator: "; "))")
            if self.autoScanEnabled, let best = self.found.max(by: { $0.rssi < $1.rssi }),
               best.rssi > -85, self.peripheral?.state != .connected,
               self.peripheral?.state != .connecting {
                self.log("collector: auto-connecting to best scan match \(best.name) (\(best.rssi) dBm)")
                self.connect(to: best)
            } else if self.state == .scanning {
                self.set(.idle, self.found.isEmpty ? "No Hume band found" : "Select a band")
            }
        }
    }

    func connect(to device: BLEDevice) {
        guard let central else { return }
        manualDisconnect = false
        central.stopScan()
        scanGeneration += 1
        scanTask?.cancel()
        isScanning = false
        onScanState?(false)
        guard let peripheral = central.retrievePeripherals(withIdentifiers: [device.id]).first else {
            set(.error, "Could not retrieve \(device.name)")
            return
        }
        connect(peripheral)
    }

    private func connect(_ peripheral: CBPeripheral) {
        guard let central else {
            set(.error, "Bluetooth is not available")
            return
        }
        self.peripheral = peripheral
        peripheral.delegate = self
        rememberedUUID = peripheral.identifier
        manualDisconnect = false

        if peripheral.state == .connected {
            set(.connecting, "Connected to \(peripheral.name ?? "Hume band"); setting up…")
            log("connected")
            discover(on: peripheral)
        } else if peripheral.state == .connecting {
            // Already connecting; didConnect will continue. A restored cached
            // peripheral can stay in .connecting forever without a callback,
            // so supervise it (see tickWatchdog) instead of just waiting.
            if connectingSince == nil { connectingSince = Date() }
            log("connect already in progress")
            startCollectorLoops()
            return
        } else {
            set(.connecting, "Connecting to \(peripheral.name ?? "Hume band")…")
            log("connect \(peripheral.identifier.uuidString)")
            renewExecutionWindow()
            central.connect(peripheral)
        }
    }

    private func discover(on peripheral: CBPeripheral) {
        // If the service is already known, discover characteristics directly.
        if let services = peripheral.services, !services.isEmpty {
            if let service = services.first(where: { $0.uuid == Self.serviceUUID }) {
                peripheral.discoverCharacteristics([Self.writeUUID, Self.notifyUUID], for: service)
            } else {
                peripheral.discoverServices([Self.serviceUUID])
            }
        } else {
            peripheral.discoverServices([Self.serviceUUID])
        }
    }

    func disconnect() {
        manualDisconnect = true
        scanTask?.cancel()
        scanGeneration += 1
        watchdogTask?.cancel()
        watchdogTask = nil
        sweepTask?.cancel()
        sweepTask = nil
        isScanning = false
        onScanState?(false)
        stopLive()
        historyTask?.cancel()
        historyTask = nil
        currentKind = nil
        isSyncing = false
        syncLabel = ""
        watchdog.noteDisconnected()
        if let peripheral {
            central?.cancelPeripheralConnection(peripheral)
        }
        peripheral = nil
        writeChar = nil
        notifyChar = nil
        set(.idle, "Disconnected", connected: false)
        log("disconnect")
    }

    // MARK: - Live / history control

    /// Send the `0x28` start command without changing the user's pause state.
    /// The firmware can stop the optical measurement on its own timer; the
    /// collector calls this whenever the stream goes quiet or a sweep ends.
    private func rearmLive() {
        guard !livePaused, peripheral?.state == .connected, writeChar != nil else { return }
        write(Frame.packet(opcode: 0x28, 2, 1, 0, 0))
        isLive = true
        log("re-arm live (watchdog)")
    }

    func startLive() {
        guard peripheral?.state == .connected, writeChar != nil else { return }
        livePaused = false
        write(Frame.packet(opcode: 0x28, 2, 1, 0, 0))
        isLive = true
        liveFailures = 0
        log("start live (heart stream)")
        emitStatus()
    }

    /// User-visible pause/resume on Today. A pause survives watchdog ticks.
    func setLivePaused(_ paused: Bool) {
        livePaused = paused
        if paused { stopLive() } else { startLive() }
        emitStatus()
    }

    func stopLive() {
        guard peripheral?.state == .connected, writeChar != nil else { return }
        write(Frame.packet(opcode: 0x28, 2, 0, 0, 0))
        isLive = false
        log("stop live")
    }

    func pullHistory(_ kind: HistoryKind) async {
        guard peripheral?.state == .connected else {
            onSync?("Not connected", false)
            return
        }
        guard historyTask == nil else { return }
        historyTask = Task { [weak self] in
            await self?.runHistory(kind)
            await self?.finishSweep()
            self?.historyTask = nil
        }
        await historyTask?.value
    }

    func pullAllHistory() async {
        guard peripheral?.state == .connected else { return }
        guard historyTask == nil else { return }
        historyTask = Task { [weak self] in
            guard let self else { return }
            for kind in HistoryKind.allCases {
                if self.currentKind != nil { break }
                await self.runHistory(kind)
            }
            await self.finishSweep()
            self.historyTask = nil
        }
        await historyTask?.value
    }

    /// A sweep always steals the measurement channel. Resume `0x28`
    /// unconditionally here (not behind a flag the sweep just cleared), and
    /// record the sweep so the periodic scheduler can time the next one.
    private func finishSweep() async {
        guard !Task.isCancelled, peripheral?.state == .connected else { return }
        lastSweep = Date()
        sweeps += 1
        lastCollectorError = nil
        log("collector: sweep \(sweeps) complete; resuming live")
        if watchdog.sweepFinished(at: Date(), connected: true) == .rearm {
            rearmLive()
        }
        emitStatus()
    }

    private func runHistory(_ kind: HistoryKind) async {
        guard peripheral?.state == .connected else { return }
        currentKind = kind
        isSyncing = true
        syncLabel = "Syncing \(kind.rawValue)"
        onSync?(syncLabel, true)
        log("history start \(kind.rawValue)")

        drainInbox()
        var accumulator = HistoryAccumulator(opcode: kind.opcode)
        write(HistoryFrame.start(kind.opcode))
        let deadline = Date().addingTimeInterval(120)

        while !Task.isCancelled {
            if accumulator.isComplete { break }
            let packets = drainPackets(opcode: kind.opcode)
            for packet in packets {
                let result = accumulator.feed(packet)
                if !result.records.isEmpty {
                    onHistory?(result.records, false)
                }
                for frame in result.continueFrames {
                    write(frame)
                }
                if accumulator.isComplete { break }
            }
            if let frame = accumulator.idleCheck() {
                write(frame)
            }
            if Date() > deadline {
                log("history timeout \(kind.rawValue)")
                break
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }

        if !accumulator.records.isEmpty {
            onHistory?(accumulator.records, accumulator.isComplete)
        }
        if !accumulator.isComplete {
            syncLabel = "\(kind.rawValue) incomplete"
            log("history incomplete \(kind.rawValue) packets=\(accumulator.packetCount)")
        }
        currentKind = nil
        isSyncing = false
        syncLabel = ""
        onSync?(syncLabel, false)
        log("history done \(kind.rawValue) records=\(accumulator.records.count) complete=\(accumulator.isComplete)")
    }

    // MARK: - GATT helpers

    private func write(_ packet: Data) {
        guard let peripheral, let writeChar, peripheral.state == .connected else { return }
        if writeChar.properties.contains(.writeWithoutResponse) {
            peripheral.writeValue(packet, for: writeChar, type: .withoutResponse)
        } else {
            peripheral.writeValue(packet, for: writeChar, type: .withResponse)
        }
    }

    private func appendToInbox(_ data: Data) {
        inboxLock.lock()
        inbox.append(data)
        if inbox.count > 5000 { inbox.removeFirst(inbox.count - 5000) }
        inboxLock.unlock()
    }

    private func drainInbox() {
        inboxLock.lock()
        inbox.removeAll()
        inboxLock.unlock()
    }

    private func drainPackets(opcode: UInt8) -> [Data] {
        inboxLock.lock()
        defer { inboxLock.unlock() }
        let found = inbox.filter { $0.first == opcode }
        inbox.removeAll { $0.first == opcode }
        return found
    }

    private func handleDeviceInfo(_ data: Data) {
        guard data.first == 0x13, data.count >= 2 else { return }
        let pct = Int(data[1])
        battery = pct
        onBattery?(pct)
    }

    private func handleVersion(_ data: Data) {
        guard data.first == 0x27, data.count >= 5 else { return }
        let parts = (1..<min(5, data.count)).map { String(data[data.startIndex + $0]) }
        firmware = parts.joined(separator: ".")
    }

    // MARK: - CBCentralManagerDelegate

    @objc func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            set(.idle, "Bluetooth ready; on-iPhone collector active")
            // Collector (remote) mode must leave the band's single BLE central to
            // the bridge: never auto-connect to the remembered peripheral here.
            guard autoScanEnabled else { return }
            if let uuid = rememberedUUID,
               let peripheral = central.retrievePeripherals(withIdentifiers: [uuid]).first {
                connect(peripheral)
                return
            }
            if found.isEmpty { scan() }
        case .poweredOff:
            set(.idle, "Bluetooth is off")
            isLive = false
        case .unsupported, .unauthorized, .unknown, .resetting:
            set(.error, "Bluetooth unavailable")
        @unknown default:
            break
        }
    }

    /// CoreBluetooth state restoration: without this delegate method, passing a
    /// restore identifier aborts at launch with NSInternalInconsistencyException.
    @objc(centralManager:willRestoreState:)
    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard autoScanEnabled else { return }
        let peripherals = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        guard let peripheral = peripherals.first else { return }
        self.peripheral = peripheral
        peripheral.delegate = self
        rememberedUUID = peripheral.identifier
        log("state restored: \(peripheral.name ?? "Hume band")")
        if peripheral.state == .connected {
            log("state restored: link held; rediscovering")
            discover(on: peripheral)
            // iOS can restore a connected peripheral without ever delivering
            // didConnect, so start the loops and re-arm here too.
            resumeCollector()
        } else {
            // A restored peripheral can be disconnected (iOS relaunched us for
            // a Bluetooth event). Re-establish the link synchronously here;
            // waiting for a Task/timer means the app gets suspended first.
            log("state restored: link down; reconnecting")
            connect(peripheral)
            collectorState = "restoring"
            emitStatus()
        }
    }

    @objc(centralManager:didDiscoverPeripheral:advertisementData:RSSI:)
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = peripheral.name ?? advertisementData["CBLocalName"] as? String ?? "Unknown"
        let serviceUUIDs = advertisementData["kCBAdvDataServiceUUIDs"] as? [CBUUID] ?? []
        let isHume = name.lowercased().contains("hume")
            || name.lowercased().contains("2301b")
            || name.lowercased().contains("x3b")
            || serviceUUIDs.contains(Self.serviceUUID)
        let device = BLEDevice(id: peripheral.identifier, name: name, rssi: RSSI.intValue)
        if isHume {
            if found.contains(where: { $0.id == peripheral.identifier }) { return }
            found.append(device)
            onFound?(found)
            // The on-iPhone collector must not wait for a tap to pick a band.
            if autoScanEnabled, RSSI.intValue > -85,
               self.peripheral?.state != .connected, self.peripheral?.state != .connecting {
                log("collector: auto-connect on discovery \(name) (\(RSSI.intValue) dBm)")
                connect(to: device)
            }
        } else if !nearby.contains(where: { $0.id == peripheral.identifier }) {
            nearby.append(device)
            if nearby.count > 40 { nearby.removeFirst(nearby.count - 40) }
            onNearby?(nearby)
        }
    }

    @objc(centralManager:didConnectPeripheral:)
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        self.peripheral = peripheral
        connectingSince = nil
        set(.connecting, "Connected to \(peripheral.name ?? "Hume band"); setting up…")
        log("connected")
        discover(on: peripheral)
    }

    @objc(centralManager:didDisconnectPeripheral:error:)
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        log("disconnected \(error?.localizedDescription ?? "")")
        notifyChar = nil
        writeChar = nil
        isLive = false
        currentKind = nil
        isSyncing = false
        syncLabel = ""
        watchdogTask?.cancel()
        watchdogTask = nil
        sweepTask?.cancel()
        sweepTask = nil
        watchdog.noteDisconnected()
        connectingSince = nil
        emitStatus()
        if !manualDisconnect, autoScanEnabled {
            reconnectAttempts += 1
            let delay = min(60, 3 * (1 << min(reconnectAttempts - 1, 5)))
            set(.idle, "Band disconnected; reconnecting in \(Int(delay))s…")
            log("auto-reconnect attempt \(reconnectAttempts) in \(Int(delay))s")
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000)
                guard let self, !self.manualDisconnect else { return }
                if self.reconnectAttempts > 5 {
                    self.rememberedUUID = nil
                    self.set(.idle, "Waiting for band — tap Scan to retry")
                    self.log("auto-reconnect gave up; cleared saved band")
                    return
                }
                if let uuid = self.rememberedUUID,
                   let p = central.retrievePeripherals(withIdentifiers: [uuid]).first {
                    self.connect(p)
                } else {
                    self.scan()
                }
            }
        } else {
            set(.idle, "Disconnected", connected: false)
        }
    }

    @objc(centralManager:didFailToConnectPeripheral:error:)
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        let wasRemembered = rememberedUUID == peripheral.identifier
        if wasRemembered { rememberedUUID = nil }
        connectingSince = nil
        set(.error, "Could not connect: \(error?.localizedDescription ?? "unknown")")
        log("fail-to-connect \(error?.localizedDescription ?? "")" + (wasRemembered ? " (cleared saved device)" : ""))
        scanSoon(1.5)
    }

    private func scanSoon(_ seconds: Double) {
        scanTask?.cancel()
        scanGeneration += 1
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, !self.manualDisconnect, self.autoScanEnabled,
                  self.peripheral?.state != .connected else { return }
            self.scan()
        }
    }

    func forgetRememberedDevice() {
        rememberedUUID = nil
        log("forgot saved band")
    }

    func prepareForDirectUse() {
        manualDisconnect = false
    }

    // MARK: - CBPeripheralDelegate

    @objc(peripheral:didDiscoverServices:error:)
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices services: [CBService]?, error: Error?) {
        if let error {
            log("service discovery error: \(error.localizedDescription)")
            set(.error, "Service error: \(error.localizedDescription)")
            return
        }
        guard let service = services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            log("FFF0 service missing (services=\(services?.map(\.uuid.uuidString) ?? []))")
            set(.error, "Hume service not found")
            return
        }
        peripheral.discoverCharacteristics([Self.writeUUID, Self.notifyUUID], for: service)
    }

    @objc(peripheral:didDiscoverCharacteristicsForService:error:)
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error {
            log("characteristic discovery error: \(error.localizedDescription)")
            set(.error, "Characteristic error: \(error.localizedDescription)")
            return
        }
        let writeCharacteristic = service.characteristics?.first { $0.uuid == Self.writeUUID }
        let notifyCharacteristic = service.characteristics?.first { $0.uuid == Self.notifyUUID }
        guard let writeCharacteristic, let notifyCharacteristic else {
            set(.error, "Hume characteristics not found")
            return
        }
        writeChar = writeCharacteristic
        notifyChar = notifyCharacteristic
        reconnectAttempts = 0
        peripheral.setNotifyValue(true, for: notifyCharacteristic)
        set(.connected, "Connected to \(peripheral.name ?? "Hume band")")
        log("characteristics ready; starting on-iPhone collector")
        renewExecutionWindow()
        lastConnect = Date()
        lastCollectorError = nil
        watchdog.noteConnected(at: Date())
        startCollectorLoops()
        // Ask for firmware/version/battery; the responses are handled below.
        write(Frame.packet(opcode: 0x27))
        write(Frame.packet(opcode: 0x13))
        // Start live first, then archive history after a short settle.
        startLive()
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(CollectorTiming.firstSweepDelay * 1_000_000_000))
            guard let self, self.peripheral?.state == .connected else { return }
            await self.pullAllHistory()
        }
        emitStatus()
    }

    @objc(peripheral:didUpdateValueForCharacteristic:error:)
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == Self.notifyUUID, let data = characteristic.value else {
            if let error { log("notify error \(error.localizedDescription)") }
            return
        }
        // Any notification (live or history) is BLE activity: renew the finite
        // background execution window so a sweep doesn't freeze mid-transfer.
        renewExecutionWindow()
        // Track every 0x28 notification as proof of a live link, separately from
        // the last stored sample: off-wrist zeros and firmware rejections are
        // still frames, and conflating them makes the watchdog re-arm mid-reading.
        if data.first == 0x28 {
            watchdog.noteFrame(at: Date())
            emitStatus(force: false)
        }
        if let live = LiveMeasurement.decode(data) {
            lastLive = live
            lastLiveDate = Date()
            isLive = true
            onLive?(live)
            return
        }
        switch data.first {
        case 0x13:
            handleDeviceInfo(data)
        case 0x27:
            handleVersion(data)
        default:
            appendToInbox(data)
        }
    }

    @objc(peripheral:didWriteValueForCharacteristic:error:)
    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error { log("write error \(error.localizedDescription)") }
    }
}
