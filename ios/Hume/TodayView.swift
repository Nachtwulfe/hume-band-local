import SwiftUI
import UIKit
import HumeCore

struct TodayView: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header

                if app.demo {
                    demoBanner
                }

                stepsCard

                if !app.isConnected {
                    connectCard
                } else {
                    liveCard
                    metricsGrid
                    controlsCard
                }

                alertCard

                footer
            }
            .padding(16)
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("Today")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Hume").font(.system(size: 30, weight: .bold, design: .rounded))
                Text(sourceText + batteryText).font(Theme.ui(12)).foregroundStyle(Theme.mute)
            }
            Spacer()
            StatusPill(text: app.statusText, color: app.isConnected ? Theme.green : Theme.mute)
        }
    }

    private var sourceText: String {
        if app.demo { return "Demo · synthetic data" }
        if app.liveSource == "Collector" { return "Live · via HumeBridge" }
        if app.liveSource == "Band" { return "Live · on-iPhone collector" }
        return app.isConnected ? "Connected" : "Not connected"
    }

    /// Visible even when the band is offline: last reported charge level.
    private var batteryText: String {
        guard let pct = app.battery else { return "" }
        return " · Band \(pct)%"
    }

    private var stepsCard: some View {
        Card {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Steps today").font(Theme.ui(12)).foregroundStyle(Theme.mute)
                    Text(app.todaySteps?.formatted() ?? "—")
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text(goalText).font(Theme.ui(10)).foregroundStyle(Theme.mute)
                }
                Spacer()
                Image(systemName: "figure.walk")
                    .font(.system(size: 30))
                    .foregroundStyle(Theme.cyan)
            }
        }
    }

    private var goalText: String {
        if let goal = app.todayGoal, let steps = app.todaySteps {
            let pct = min(100, Int(Double(steps) / Double(goal) * 100))
            return "Goal \(goal.formatted()) · \(pct)%"
        }
        return "From the band's stored step records"
    }

    private var demoBanner: some View {
        Card(padding: 12) {
            HStack(spacing: 10) {
                Image(systemName: "testtube").foregroundStyle(Theme.amber)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Demo data").font(Theme.ui(13, .semibold)).foregroundStyle(Theme.text)
                    Text("Synthetic frames and history, not from your band. Use it to check the UI.").font(Theme.ui(11)).foregroundStyle(Theme.mute)
                }
                Spacer()
                Button("Stop") { app.stopDemo() }
                    .font(Theme.ui(12, .semibold))
                    .foregroundStyle(Theme.amber)
            }
        }
    }

    private var connectCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("Connect your band").font(Theme.ui(18, .semibold)).foregroundStyle(Theme.text)
                Text("The on-iPhone collector connects directly. The band must not be held by another app or the Mac bridge. If the band is at home and you are away, use Settings → Collector instead.").font(Theme.ui(12)).foregroundStyle(Theme.mute)
                PrimaryButton(title: "Scan for Hume band") { app.startDirectScan() }
                if app.found.isEmpty {
                    Text(app.statusText).font(Theme.ui(11)).foregroundStyle(Theme.mute)
                    if app.statusText.localizedCaseInsensitiveContains("bluetooth") {
                        Text("Bluetooth is unavailable for Hume. Enable it in Settings, then tap Scan.")
                            .font(Theme.ui(10)).foregroundStyle(Theme.amber)
                        Button("Open Settings") {
                            openURL(URL(string: UIApplication.openSettingsURLString)!)
                        }
                        .font(Theme.ui(12))
                        .foregroundStyle(Theme.cyan)
                    }
                    if app.isScanning {
                        HStack(spacing: 6) {
                            ProgressView().scaleEffect(0.8)
                            Text("Scanning…").font(Theme.ui(11)).foregroundStyle(Theme.mute)
                        }
                    }
                    if !app.nearby.isEmpty {
                        DisclosureGroup("Show \(app.nearby.count) nearby device(s)") {
                            ForEach(app.nearby.prefix(12)) { device in
                                Button { app.connect(to: device) } label: {
                                    HStack {
                                        Text(device.name).foregroundStyle(Theme.text)
                                        Spacer()
                                        Text("\(device.rssi) dBm").font(Theme.mono(10)).foregroundStyle(Theme.mute)
                                    }
                                    .padding(8)
                                    .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .font(Theme.ui(12))
                        Text("These didn't advertise a Hume service. Tapping one tries it anyway; if it isn't your band, ignore it.")
                            .font(Theme.ui(10)).foregroundStyle(Theme.mute)
                    }
                } else {
                    ForEach(app.found) { device in
                                                    Button { app.connect(to: device) } label: {
                            HStack {
                                Text(device.name).foregroundStyle(Theme.text)
                                Spacer()
                                Text("\(device.rssi) dBm").font(Theme.mono(11)).foregroundStyle(Theme.mute)
                            }
                            .padding(10)
                            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                NavigationLink("Remote collector setup") { SettingsView() }
                    .font(Theme.ui(12, .semibold))
                    .foregroundStyle(Theme.cyan)
            }
        }
    }

    private var liveCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Live heart rate").font(Theme.ui(12)).foregroundStyle(Theme.mute)
                        Text(hrText).font(.system(size: 64, weight: .bold, design: .rounded))
                            .monospacedDigit()
                        Text(subtitle).font(Theme.ui(12)).foregroundStyle(Theme.mute)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        if let date = app.lastLiveDate {
                            Text(date.formatted(date: .omitted, time: .standard))
                                .font(Theme.mono(10)).foregroundStyle(Theme.mute)
                        }
                        Text(app.isLive ? "LIVE" : "PAUSED")
                            .font(Theme.ui(10, .bold))
                            .foregroundStyle(app.isLive ? Theme.green : Theme.amber)
                    }
                }
                SparkLine(values: sparkValues, color: Theme.cyan)
                    .padding(.top, 4)
                HStack {
                    Text("Source: \(app.liveSource)").font(Theme.mono(10)).foregroundStyle(Theme.mute)
                    Spacer()
                    Text("Type 28 · ~2 Hz").font(Theme.mono(10)).foregroundStyle(Theme.mute)
                }
                if app.mode != .remote {
                    Text("Collector · frame \(app.collectorStatus.frameAgeText) · \(app.collectorStatus.restarts) restarts · \(app.collectorStatus.sweeps) sweeps")
                        .font(Theme.mono(10)).foregroundStyle(Theme.mute)
                }
            }
        }
    }

    private var metricsGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
            MetricTile(title: "SpO2", value: app.live.map { $0.sanitizedSpO2.map { "\($0)%" } ?? "—" } ?? "—",
                       subtitle: app.live?.isOffWrist == true ? "Off-wrist" : nil,
                       accent: Theme.green)
            MetricTile(title: "HRV", value: app.live.map { $0.sanitizedHRV.map { "\($0) ms" } ?? "—" } ?? "—",
                       subtitle: nil, accent: Theme.pink)
            MetricTile(title: "Temperature", value: app.live?.sanitizedTemperatureF.map { String(format: "%.1f°F", $0) } ?? "—",
                       subtitle: nil, accent: Theme.amber)
            MetricTile(title: "Blood pressure", value: bpText,
                       subtitle: app.bpCalibration.isActive ? "cuff-calibrated estimate" : "cuffless estimate",
                       accent: Theme.pink)
            MetricTile(title: "Stress", value: app.live?.sanitizedStress.map { "\($0)/100" } ?? "—",
                       subtitle: nil, accent: Theme.amber)
            MetricTile(title: "Band battery", value: app.battery.map { "\($0)%" } ?? "—",
                       subtitle: batterySubtitle,
                       accent: batteryColor)
            MetricTile(title: "Data quality", value: qualityText,
                       subtitle: app.live?.isValid == true ? "Plausible" : "Check band",
                       accent: app.live?.isValid == true ? Theme.green : Theme.amber)
        }
    }

    private var bpText: String {
        guard let bp = app.displayedBloodPressure else { return "—" }
        return "\(bp.sys)/\(bp.dia)"
    }

    private var batterySubtitle: String? {
        guard let pct = app.battery else { return "Unknown" }
        if pct <= 15 { return "Charge now" }
        if pct <= 25 { return "Charge soon" }
        return app.batteryUpdated.map { "Updated \($0.formatted(date: .omitted, time: .shortened))" }
            ?? "Last reported"
    }

    private var batteryColor: Color {
        guard let pct = app.battery else { return Theme.mute }
        return pct <= 25 ? Theme.amber : Theme.green
    }

    private var qualityText: String {
        guard let live = app.live else { return "No data" }
        if live.isOffWrist { return "Off-wrist" }
        if live.issues.contains(where: { $0 == .implausibleBloodPressure }) { return "Check BP" }
        return "Plausible"
    }

    private var subtitle: String {
        guard let live = app.live else { return "Waiting for the band…" }
        if live.isOffWrist { return "Wear the band or move it to a warmer spot." }
        if live.heartRate == 0 { return "No heart rate yet; give the sensor a few seconds." }
        return "Heart rate is derived from the band's optical sensor."
    }

    private var controlsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("Live & history").font(Theme.ui(16, .semibold)).foregroundStyle(Theme.text)
                HStack(spacing: 10) {
                    Button(app.isLive ? "Pause live" : "Resume live") { app.toggleLive() }
                        .font(Theme.ui(13, .semibold))
                        .foregroundStyle(Theme.bg)
                        .padding(.vertical, 10).padding(.horizontal, 14)
                        .background(app.isLive ? Theme.mute : Theme.cyan, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    Button("Sync history") {
                        Task { await app.syncHistory() }
                    }
                    .font(Theme.ui(13, .medium))
                    .foregroundStyle(Theme.text)
                    .padding(.vertical, 10).padding(.horizontal, 14)
                    .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                if app.isSyncing {
                    HStack(spacing: 8) {
                        ProgressView().scaleEffect(0.8)
                        Text("Syncing \(app.syncLabel)...").font(Theme.ui(11)).foregroundStyle(Theme.mute)
                    }
                }
                Text("The on-iPhone collector sweeps history every 30 minutes while connected, so this phone archives records the band later drops (band retention is roughly 4-5 days).")
                    .font(Theme.ui(10)).foregroundStyle(Theme.mute)
            }
        }
    }

    private var alertCard: some View {
        Group {
            if let alert = app.alert {
                Card(padding: 12) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.amber)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Heads up").font(Theme.ui(12, .semibold)).foregroundStyle(Theme.text)
                            Text(alert).font(Theme.ui(11)).foregroundStyle(Theme.mute)
                        }
                        Spacer()
                        Button("Dismiss") { app.clearAlert() }
                            .foregroundStyle(Theme.cyan)
                            .font(Theme.ui(11, .semibold))
                    }
                }
            } else {
                EmptyView()
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("All data stays on this phone. The app is the collector: it holds the band, streams live values and archives history here; the optional Mac bridge has its own separate archive.")
                .font(Theme.ui(10)).foregroundStyle(Theme.mute)
            Text("The band keeps about 4-5 days of history; repeated sweeps on the phone preserve what the band later drops. Raw PPG/ECG are not implemented on this firmware. Blood pressure is an optical estimate, not medical advice.")
                .font(Theme.ui(10)).foregroundStyle(Theme.mute)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 4)
    }

    private var sparkValues: [Double] {
        guard let live = app.live else { return [] }
        return [Double(live.heartRate)]
    }

    private var hrText: String {
        guard let live = app.live else { return "—" }
        if let hr = live.sanitizedHeartRate { return "\(hr)" }
        return "—"
    }
}
