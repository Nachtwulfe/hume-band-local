import Foundation
import CoreBluetooth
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

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil,
                                   options: [
                                       CBCentralManagerOptionShowPowerAlertKey: true
                                   ])
        if let raw = UserDefaults.standard.string(forKey: Self.rememberedKey),
           let uuid = UUID(uuidString: raw) {
            _ = uuid
        }
    }

    private func log(_ message: String) {
        let line = "\(Date().formatted(date: .omitted, time: .standard))  \(message)"
        log.insert(line, at: 0)
        if log.count > 200 { log.removeLast() }
        onLog?(log)
    }

    private func set(_ state: LinkState, _ text: String, connected: Bool? = nil) {
        self.state = state
        statusText = text
        onStatus?(text, connected ?? (state == .connected))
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
            if self.state == .scanning {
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
            // Already connecting; didConnect will continue.
            return
        } else {
            set(.connecting, "Connecting to \(peripheral.name ?? "Hume band")…")
            log("connect \(peripheral.identifier.uuidString)")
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
        isScanning = false
        onScanState?(false)
        stopLive()
        historyTask?.cancel()
        historyTask = nil
        currentKind = nil
        isSyncing = false
        syncLabel = ""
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

    func startLive() {
        guard peripheral?.state == .connected, writeChar != nil else { return }
        write(Frame.packet(opcode: 0x28, 2, 1, 0, 0))
        isLive = true
        liveFailures = 0
        log("start live (heart stream)")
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
        }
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
        }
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
            set(.idle, "Bluetooth ready; scanning on demand")
            // Collector mode must leave the band's single BLE central to the
            // bridge: never auto-connect to the remembered peripheral here.
            if autoScanEnabled, let uuid = rememberedUUID {
                let peripherals = central.retrievePeripherals(withIdentifiers: [uuid])
                if let peripheral = peripherals.first {
                    connect(peripheral)
                    return
                }
            }
            if autoScanEnabled, found.isEmpty {
                scan()
            }
        case .poweredOff:
            set(.idle, "Bluetooth is off")
            isLive = false
        case .unsupported, .unauthorized, .unknown, .resetting:
            set(.error, "Bluetooth unavailable")
        @unknown default:
            break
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
        } else if !nearby.contains(where: { $0.id == peripheral.identifier }) {
            nearby.append(device)
            if nearby.count > 40 { nearby.removeFirst(nearby.count - 40) }
            onNearby?(nearby)
        }
    }

    @objc(centralManager:didConnectPeripheral:)
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        self.peripheral = peripheral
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
        set(.error, "Could not connect: \(error?.localizedDescription ?? "unknown")")
        log("fail-to-connect \(error?.localizedDescription ?? "")" + (wasRemembered ? " (cleared saved device)" : ""))
        scanSoon(1.5)
    }

    private func scanSoon(_ seconds: Double) {
        scanTask?.cancel()
        scanGeneration += 1
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, !self.manualDisconnect, self.peripheral?.state != .connected else { return }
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
            set(.error, "Service error: \(error.localizedDescription)")
            return
        }
        guard let service = services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            set(.error, "Hume service not found")
            return
        }
        peripheral.discoverCharacteristics([Self.writeUUID, Self.notifyUUID], for: service)
    }

    @objc(peripheral:didDiscoverCharacteristicsForService:error:)
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error {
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
        log("characteristics ready; starting live")
        // Ask for firmware/version/battery; the responses are handled below.
        write(Frame.packet(opcode: 0x27))
        write(Frame.packet(opcode: 0x13))
        // Start live first, then archive history after a short settle.
        startLive()
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard let self, self.peripheral?.state == .connected else { return }
            await self.pullAllHistory()
        }
    }

    @objc(peripheral:didUpdateValueForCharacteristic:error:)
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == Self.notifyUUID, let data = characteristic.value else {
            if let error { log("notify error \(error.localizedDescription)") }
            return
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
