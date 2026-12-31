import SwiftUI
import HumeCore

struct SettingsView: View {
    @EnvironmentObject var app: AppModel
    @State private var eraseConfirm = false
    @State private var cuffSys = ""
    @State private var cuffDia = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                modeCard
                CollectorStatusCard()
                directCard
                collectorCard
                calibrationCard
                logCard
                demoCard
                dataCard
                aboutCard
                footer
            }
            .padding(16)
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Erase local data?", isPresented: $eraseConfirm) {
            Button("Erase", role: .destructive) {
                app.store.clear()
                app.refresh()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the local history and live samples on this phone. It does not touch the collector archive.")
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Settings").font(.system(size: 28, weight: .bold, design: .rounded))
                Text("Ownership, connection, and local data").font(Theme.ui(11)).foregroundStyle(Theme.mute)
                if let pct = app.battery {
                    Text("Band battery \(pct)%\(pct <= 25 ? " · charge soon" : "")")
                        .font(Theme.mono(10))
                        .foregroundStyle(pct <= 25 ? Theme.amber : Theme.mute)
                }
            }
            Spacer()
            StatusPill(text: app.isConnected ? "Connected" : "Offline",
                       color: app.isConnected ? Theme.green : Theme.mute)
        }
    }

    private var modeCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("Connection mode").font(Theme.ui(16, .semibold)).foregroundStyle(Theme.text)
                Picker("Mode", selection: Binding(get: { app.mode }, set: { app.setMode($0) })) {
                    ForEach(AppModel.Mode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Text(modeDescription).font(Theme.ui(11)).foregroundStyle(Theme.mute)
                HStack {
                    Text(app.statusText).font(Theme.ui(11)).foregroundStyle(Theme.text)
                    Spacer()
                    if app.isSyncing {
                        ProgressView().scaleEffect(0.8)
                    }
                }
                if !app.statusDetail.isEmpty {
                    Text(app.statusDetail).font(Theme.ui(10)).foregroundStyle(Theme.amber)
                }
            }
        }
    }

    private var modeDescription: String {
        switch app.mode {
        case .auto: return "Auto starts the on-iPhone collector and falls back to the home collector only if no band is found locally. The last connected central owns the band."
        case .direct: return "On iPhone (formerly Direct BLE) is the collector: this phone holds the band, auto-connects on launch, keeps the ~2 Hz live stream alive and sweeps history every 30 minutes. No Mac or network needed."
        case .remote: return "The home Mac collector owns the band and streams it to this phone. Use this when they are apart; the phone releases its BLE central in this mode."
        }
    }

    private var logCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("Connection log").font(Theme.ui(16, .semibold)).foregroundStyle(Theme.text)
                Text("Recent BLE/collector events. Copy this if you're asking for help.")
                    .font(Theme.ui(11)).foregroundStyle(Theme.mute)
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(app.logLines.prefix(60).enumerated()), id: \.offset) { _, line in
                            Text(line).font(Theme.mono(10)).foregroundStyle(Theme.mute)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 180)
                HStack {
                    SecondaryButton(title: "Copy log") { app.copyLog() }
                    Spacer()
                    Button("Forget saved band") { app.forgetBand() }
                        .font(Theme.ui(12))
                        .foregroundStyle(Theme.amber)
                }
            }
        }
    }

    private var directCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("On-iPhone collector").font(Theme.ui(16, .semibold)).foregroundStyle(Theme.text)
                Text("The collector runs inside this app. Only one app or collector can hold the band at a time — if the Mac bridge holds it, stop that bridge first.")
                    .font(Theme.ui(11)).foregroundStyle(Theme.mute)
                HStack {
                    PrimaryButton(title: "Scan for band") { app.startDirectScan() }
                    SecondaryButton(title: "Disconnect") { app.disconnect() }
                }
                if app.found.isEmpty {
                    Text("No band shown. Make sure the band is awake and not connected to another app.")
                        .font(Theme.ui(10)).foregroundStyle(Theme.mute)
                } else {
                    ForEach(app.found) { device in
                        Button { app.connect(to: device) } label: {
                            HStack {
                                Text(device.name).foregroundStyle(Theme.text)
                                Spacer()
                                Text("\(device.rssi) dBm").font(Theme.mono(10)).foregroundStyle(Theme.mute)
                            }
                            .padding(9)
                            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                Toggle("Pause/resume live is on Today", isOn: .constant(true))
                    .disabled(true)
                    .foregroundStyle(Theme.mute)
            }
        }
    }

    private var collectorCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("HumeBridge collector").font(Theme.ui(16, .semibold)).foregroundStyle(Theme.text)
                Text("Saved on this device — enter once. Use the HTTPS Tailscale URL (port 8443), not the LAN IP, when you're away. Keep Tailscale connected on the iPhone and Mac, and keep the Mac awake/logged in.")
                    .font(Theme.ui(11)).foregroundStyle(Theme.mute)
                TextField("Collector URL", text: $app.collectorURL)
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Bearer token", text: $app.collectorToken)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    PrimaryButton(title: "Connect collector") { app.connectRemote() }
                    SecondaryButton(title: "Disconnect") { app.disconnect() }
                }
                Text("The collector holds the band. If direct BLE also connects, one of them will be disconnected; the app shows which central is active.")
                    .font(Theme.ui(10)).foregroundStyle(Theme.mute)
            }
        }
    }

    private var calibrationCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("Blood pressure calibration").font(Theme.ui(16, .semibold)).foregroundStyle(Theme.text)
                Text("The band's BP is a cuffless optical estimate, not a cuff measurement. Take a cuff reading while the band is streaming, enter systolic/diastolic below, and the app derives fixed offsets from the band's recent median estimate. This aligns the estimate to your cuff and smooths frame noise; it cannot make the sensor itself more accurate. Display only — stored samples, CSV and the collector archive stay raw. Not medical advice.")
                    .font(Theme.ui(11)).foregroundStyle(Theme.mute)
                HStack {
                    TextField("Cuff systolic", text: $cuffSys)
                        .textFieldStyle(.roundedBorder)
                        .keyboardType(.numberPad)
                    TextField("Cuff diastolic", text: $cuffDia)
                        .textFieldStyle(.roundedBorder)
                        .keyboardType(.numberPad)
                }
                HStack {
                    PrimaryButton(title: "Calibrate to cuff") {
                        app.calibrateBP(cuffSys: Int(cuffSys) ?? 0, cuffDia: Int(cuffDia) ?? 0)
                    }
                    SecondaryButton(title: "Clear") {
                        app.clearBPCalibration()
                        cuffSys = ""
                        cuffDia = ""
                    }
                }
                Text(calibrationStatus).font(Theme.mono(10)).foregroundStyle(Theme.mute)
            }
        }
    }

    private var calibrationStatus: String {
        let est = app.currentBPEstimate.map { "Band estimate (median): \($0.sys)/\($0.dia)" }
            ?? "No recent band estimate"
        let offsets = app.bpCalibration.isActive
            ? String(format: "Offsets: %+d/%+d mmHg", app.bpCalibration.systolicOffset,
                     app.bpCalibration.diastolicOffset)
            : "No calibration (raw estimate)"
        return est + " · " + offsets
    }

    private var demoCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("Demo mode").font(Theme.ui(16, .semibold)).foregroundStyle(Theme.text)
                Text("Load synthetic live data and 14 days of history to explore every screen without the band. Demo is clearly labeled.")
                    .font(Theme.ui(11)).foregroundStyle(Theme.mute)
                PrimaryButton(title: app.demo ? "Stop demo" : "Load demo data") {
                    if app.demo { app.stopDemo() } else { app.startDemo() }
                }
            }
        }
    }

    private var dataCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("Local data").font(Theme.ui(16, .semibold)).foregroundStyle(Theme.text)
                Text("\(app.records.count) history records · \(app.store.live.count) live samples")
                    .font(Theme.mono(10)).foregroundStyle(Theme.mute)
                if let url = app.exportCSVURL() {
                    ShareLink(item: url) {
                        Label("Share CSV", systemImage: "square.and.arrow.up")
                            .font(Theme.ui(12, .semibold))
                            .foregroundStyle(Theme.bg)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Theme.cyan, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
                Button("Erase local data", role: .destructive) { eraseConfirm = true }
                    .font(Theme.ui(12)).foregroundStyle(Theme.bad)
            }
        }
    }

    private var aboutCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Text("About").font(Theme.ui(16, .semibold)).foregroundStyle(Theme.text)
                Text("Hume is a local app for the J2208/Hume Band. It reads the band's documented BLE protocol, stores data on the phone, and can use a home collector for remote access.")
                    .font(Theme.ui(11)).foregroundStyle(Theme.mute)
                Text("Limitations: live data is derived at ~2 Hz; raw PPG/ECG are not implemented on V2 firmware; band history is roughly 4-5 days; temperature is shown in °F (wire values are Celsius); blood pressure is a cuffless optical estimate, not a cuff measurement — Settings lets you align it to a cuff reading, which does not make the sensor more accurate; none of this is medical advice.")
                    .font(Theme.ui(10)).foregroundStyle(Theme.mute)
            }
        }
    }

    private var footer: some View {
        Text("Hume is not affiliated with Hume or any band manufacturer. Use your own hardware and data responsibly.")
            .font(Theme.ui(10)).foregroundStyle(Theme.mute)
    }
}
