import SwiftUI
import HumeCore

struct InsightsView: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if app.demo { demoBanner }
                recoveryCard
                insightsCard
                featuresCard
                exportCard
                footer
            }
            .padding(16)
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("Insights")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Insights").font(.system(size: 28, weight: .bold, design: .rounded))
                Text("Transparent heuristics, not medical advice").font(Theme.ui(11)).foregroundStyle(Theme.mute)
            }
            Spacer()
            StatusPill(text: app.demo ? "Demo" : "Local", color: app.demo ? Theme.amber : Theme.green)
        }
    }

    private var recoveryCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .lastTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Recovery").font(Theme.ui(12)).foregroundStyle(Theme.mute)
                        Text("\(app.recovery?.score ?? 0)")
                            .font(.system(size: 58, weight: .bold, design: .rounded))
                            .monospacedDigit()
                        Text("of 100 · \(app.selectedDay)")
                            .font(Theme.ui(11)).foregroundStyle(Theme.mute)
                    }
                    Spacer()
                    Text(app.recovery == nil ? "—" : "score")
                        .font(Theme.ui(10)).foregroundStyle(Theme.mute)
                }
                componentRow("HRV", app.recovery?.hrv ?? 0, Theme.pink, 0.40)
                componentRow("Resting HR", app.recovery?.restingHR ?? 0, Theme.cyan, 0.20)
                componentRow("Sleep", app.recovery?.sleep ?? 0, Theme.green, 0.40)
                if let notes = app.recovery?.notes, !notes.isEmpty {
                    Text(notes.joined(separator: " · "))
                        .font(Theme.ui(10)).foregroundStyle(Theme.mute)
                }
                Text("Weights: HRV 40%, resting HR 20%, sleep 40% (420-minute target).")
                    .font(Theme.mono(9)).foregroundStyle(Theme.mute)
            }
        }
    }

    private func componentRow(_ title: String, _ value: Double, _ color: Color, _ weight: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(Theme.ui(11)).foregroundStyle(Theme.mute)
                Text("\(Int(value.rounded())) · \(Int(weight * 100))%")
                    .font(Theme.mono(10)).foregroundStyle(Theme.mute)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.07))
                    Capsule()
                        .fill(color)
                        .frame(width: max(0, min(geo.size.width, geo.size.width * value / 100)))
                }
            }
            .frame(height: 7)
        }
    }

    private var insightsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("What the data says").font(Theme.ui(16, .semibold)).foregroundStyle(Theme.text)
                insightRow("HRV baseline", app.recovery.map { "\($0.hrv)" } ?? "—", "HRV component vs your trailing baseline")
                insightRow("Resting HR", app.recovery.map { "\($0.restingHR)" } ?? "—", "Lowest 00:00–08:59 HR or day minimum")
                insightRow("Sleep", app.recovery.map { "\($0.sleep)" } ?? "—", "Asleep minutes against the 420-minute target")
                if let daily = app.daily {
                    if let steps = daily.stepsText {
                        insightRow("Steps", steps, "Daily totals from the band")
                    }
                    if let bp = app.calibratedBP(sys: daily.bpSysMean, dia: daily.bpDiaMean) {
                        insightRow("Blood pressure", "\(bp.sys)/\(bp.dia)", "Cuffless estimate; zeros skipped\(app.bpCalibration.isActive ? "; cuff-calibrated" : "")")
                    }
                }
                Text("These are heuristic components. They are not a diagnosis and not a medical recommendation.")
                    .font(Theme.ui(10)).foregroundStyle(Theme.mute)
            }
        }
    }

    private func insightRow(_ title: String, _ value: String, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(Theme.ui(11, .semibold)).foregroundStyle(Theme.text)
            Text(value).font(Theme.mono(13)).foregroundStyle(Theme.cyan)
            Text(note).font(Theme.ui(10)).foregroundStyle(Theme.mute)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
    }

    private var featuresCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Text("Hume Plus features, without the subscription").font(Theme.ui(16, .semibold)).foregroundStyle(Theme.text)
                featureRow("Real-time BLE live view")
                featureRow("History, sleep stages and trends")
                featureRow("Recovery and HRV/resting-HR baselines")
                featureRow("Alerts for low SpO2, high HR and off-wrist")
                featureRow("Widgets/Live Activity-ready local data")
                featureRow("CSV export and on-device storage")
                Text("The band's firmware limits still apply: derived live values only, raw PPG/ECG unavailable, and roughly 4-5 days of band history. The collector can archive what it syncs.")
                    .font(Theme.ui(10)).foregroundStyle(Theme.mute)
            }
        }
    }

    private func featureRow(_ title: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.green)
            Text(title).font(Theme.ui(12)).foregroundStyle(Theme.text)
        }
    }

    private var exportCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("Export").font(Theme.ui(16, .semibold)).foregroundStyle(Theme.text)
                Text("Export all records stored on this phone as CSV.")
                    .font(Theme.ui(11)).foregroundStyle(Theme.mute)
                if let url = app.exportCSVURL() {
                    ShareLink(item: url) {
                        Label("Share CSV", systemImage: "square.and.arrow.up")
                            .font(Theme.ui(13, .semibold))
                            .foregroundStyle(Theme.bg)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(Theme.cyan, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
            }
        }
    }

    private var demoBanner: some View {
        Card(padding: 12) {
            HStack {
                Image(systemName: "testtube").foregroundStyle(Theme.amber)
                Text("Demo mode is on: synthetic data, not your band.").font(Theme.ui(12)).foregroundStyle(Theme.text)
                Spacer()
                Button("Stop") { app.stopDemo() }.foregroundStyle(Theme.amber).font(Theme.ui(12, .semibold))
            }
        }
    }

    private var footer: some View {
        Text("Hume does not sell health data. The local collector is optional and stays on your home network unless you expose it.")
            .font(Theme.ui(10)).foregroundStyle(Theme.mute)
    }
}

extension DailySummary {
    var stepsText: String? { steps.map { "\(Int($0))" } }
}
