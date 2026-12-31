import SwiftUI
import HumeCore

/// Telemetry for the collector that runs inside the app on this iPhone.
/// Mirrors the fields the Mac bridge exposes in `/api/status` so the same
/// questions can be answered without a computer: is the band held, how old is
/// the newest live frame, and has the stream needed a restart?
struct LocalCollectorStatus: Equatable {
    var state: String = "idle"
    var connected: Bool = false
    var paused: Bool = false
    var deviceName: String?
    var liveFrameAge: TimeInterval?
    var restarts: Int = 0
    var reconnects: Int = 0
    var sweeps: Int = 0
    var lastSweep: Date?
    var lastConnect: Date?
    var lastError: String?
    var liveSamples: Int = 0
    var historyRecords: Int = 0

    var frameAgeText: String {
        guard let age = liveFrameAge else { return "—" }
        if age < 1 { return "now" }
        if age < 60 { return String(format: "%.0fs ago", age) }
        return String(format: "%.1fm ago", age / 60)
    }

    var isHealthy: Bool {
        connected && !paused && (liveFrameAge ?? .infinity) < 10
    }
}

struct CollectorStatusCard: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("On-iPhone collector").font(Theme.ui(16, .semibold)).foregroundStyle(Theme.text)
                        Text("This phone holds the band's BLE connection, streams live data and archives history locally. No Mac, Tailscale or collector URL needed.")
                            .font(Theme.ui(11)).foregroundStyle(Theme.mute)
                    }
                    Spacer()
                    StatusPill(text: app.collectorStatus.isHealthy ? "Streaming" : app.collectorStatus.state,
                               color: app.collectorStatus.isHealthy ? Theme.green
                                   : (app.collectorStatus.connected ? Theme.amber : Theme.mute))
                }

                let s = app.collectorStatus
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 8)], spacing: 8) {
                    StatTile(title: "Live frame", value: s.frameAgeText, subtitle: nil, accent: Theme.cyan)
                    StatTile(title: "Restarts", value: "\(s.restarts)", subtitle: nil, accent: Theme.amber)
                    StatTile(title: "Reconnects", value: "\(s.reconnects)", subtitle: nil, accent: Theme.pink)
                    StatTile(title: "History sweeps", value: "\(s.sweeps)", subtitle: nil, accent: Theme.green)
                    StatTile(title: "Live samples", value: "\(s.liveSamples)", subtitle: nil, accent: Theme.cyan)
                    StatTile(title: "History rows", value: "\(s.historyRecords)", subtitle: nil, accent: Theme.green)
                }

                if let last = s.lastSweep {
                    Text("Last sweep \(last.formatted(date: .omitted, time: .standard)) · every 30 min while connected")
                        .font(Theme.mono(10)).foregroundStyle(Theme.mute)
                } else {
                    Text("History sweep starts once the band is connected.")
                        .font(Theme.mono(10)).foregroundStyle(Theme.mute)
                }
                if let error = s.lastError, !error.isEmpty {
                    Text(error).font(Theme.ui(10)).foregroundStyle(Theme.amber)
                }
                HStack {
                    SecondaryButton(title: "Restart collector") { app.restartLocalCollector() }
                    SecondaryButton(title: "Sync history now") {
                        Task { await app.syncHistory() }
                    }
                }
            }
        }
    }
}


