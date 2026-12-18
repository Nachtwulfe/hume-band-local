import SwiftUI
import Charts
import HumeCore

struct HistoryView: View {
    @EnvironmentObject var app: AppModel
    @State private var metric: Metric = .heartRate

    enum Metric: String, CaseIterable, Identifiable {
        case heartRate = "Heart rate"
        case hrv = "HRV"
        case spo2 = "SpO2"
        case temperature = "Temperature"
        var id: String { rawValue }

        var color: Color {
            switch self {
            case .heartRate: return Theme.cyan
            case .hrv: return Theme.pink
            case .spo2: return Theme.green
            case .temperature: return Theme.amber
            }
        }

        var caption: String {
            switch self {
            case .heartRate: return "Heart rate samples from the band's 0x55 history."
            case .hrv: return "Hourly HRV records; blood pressure rides in the same record."
            case .spo2: return "SpO2 samples from the band's history."
            case .temperature: return "Skin-temperature samples from the band's history."
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                dayStrip
                summaryCard
                chartCard
                sleepCard
                syncCard
                if app.records.isEmpty { emptyState }
            }
            .padding(16)
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("History")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var dayRecords: [HistoryRecord] {
        app.records.filter { record in
            record.dateOnly ? record.timestamp == app.selectedDay : HumeDate.dayPrefix(record.timestamp) == app.selectedDay
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text("History").font(.system(size: 28, weight: .bold, design: .rounded))
                Text("Band-stored records and any collector archive").font(Theme.ui(11)).foregroundStyle(Theme.mute)
            }
            Spacer()
            StatusPill(text: app.demo ? "Demo" : (app.isConnected ? "Synced" : "Offline"),
                       color: app.demo ? Theme.amber : (app.isConnected ? Theme.green : Theme.mute))
        }
    }

    private var dayStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(0..<7) { offset in
                    let day = HumeDate.addDays(HumeDate.string(Date()), -(6 - offset)) ?? ""
                    let selected = day == app.selectedDay
                    Button {
                        app.selectedDay = day
                    } label: {
                        VStack(spacing: 3) {
                            Text(dayPrefix(day)).font(Theme.ui(11, .semibold))
                                .foregroundStyle(selected ? Theme.bg : Theme.text)
                            Text(daySuffix(day)).font(Theme.mono(10))
                                .foregroundStyle(selected ? Theme.bg.opacity(0.75) : Theme.mute)
                        }
                        .frame(width: 52, height: 56)
                        .background(selected ? Theme.cyan : Color.white.opacity(0.05),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var summaryCard: some View {
        let daily = app.daily
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(app.selectedDay).font(Theme.ui(16, .semibold)).foregroundStyle(Theme.text)
                    Spacer()
                    Text("Day summary").font(Theme.ui(10)).foregroundStyle(Theme.mute)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10)], spacing: 10) {
                    StatTile(title: "Steps", value: intText(daily?.steps.map { Int($0) }), subtitle: daily?.goal.map { "goal \(Int($0))" } ?? nil, accent: Theme.cyan)
                    StatTile(title: "Distance", value: doubleText(daily?.distanceKm, digits: 2) + " km", subtitle: nil, accent: Theme.cyan)
                    StatTile(title: "Calories", value: intText(daily?.caloriesKcal.map { Int($0) }), subtitle: nil, accent: Theme.amber)
                    StatTile(title: "Active minutes", value: intText(daily?.activeMinutes.map { Int($0) }), subtitle: nil, accent: Theme.amber)
                    StatTile(title: "HR", value: daily?.heartRateMean.map { "\(Int($0)) avg" } ?? "—",
                             subtitle: daily.map { "\(intText($0.heartRateMin))–\(intText($0.heartRateMax))" } ?? nil, accent: Theme.pink)
                    StatTile(title: "HRV", value: daily?.hrvMean.map { "\(Int($0)) ms" } ?? "—", subtitle: nil, accent: Theme.pink)
                    StatTile(title: "SpO2", value: daily?.spo2Mean.map { "\(Int($0))%" } ?? "—", subtitle: nil, accent: Theme.green)
                    StatTile(title: "Temperature", value: daily?.temperatureMeanF.map { String(format: "%.1f°F", $0) } ?? "—", subtitle: nil, accent: Theme.amber)
                    StatTile(title: "Blood pressure", value: bpText(daily), subtitle: daily?.bloodPressureReadings.map { "\(Int($0)) readings" } ?? nil, accent: Theme.pink)
                    StatTile(title: "Sleep",
                             value: daily.flatMap { $0.sleep }.map { sleep in "\(Int(sleep.totalMinutes / 60))h \(Int(sleep.totalMinutes % 60))m" } ?? "—",
                             subtitle: daily.flatMap { $0.sleep }.flatMap { $0.efficiency }.map { "efficiency \(Int($0))%" } ?? nil,
                             accent: Theme.green)
                }
            }
        }
    }

    private func bpText(_ daily: DailySummary?) -> String {
        guard let bp = app.calibratedBP(sys: daily?.bpSysMean, dia: daily?.bpDiaMean) else { return "—" }
        return "\(bp.sys)/\(bp.dia)"
    }

    private var chartCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Metric", selection: $metric) {
                    ForEach(Metric.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                if chartValues.isEmpty {
                    EmptyState(title: "No readings for this day", message: "Pull history from the band or collector to populate this day.")
                } else {
                    Chart {
                        ForEach(Array(chartValues.enumerated()), id: \.offset) { index, value in
                            LineMark(
                                x: .value("Index", index),
                                y: .value("Value", value)
                            )
                            .foregroundStyle(metric.color)
                        }
                    }
                    .frame(height: 180)
                    .chartYAxis {
                        AxisMarks(position: .leading)
                    }
                }
                Text(metric.caption).font(Theme.ui(10)).foregroundStyle(Theme.mute)
            }
        }
    }

    private var chartValues: [Double] {
        switch metric {
        case .heartRate:
            return dayRecords.filter { $0.kind == .hr }.compactMap { $0.value }.map(Double.init)
        case .hrv:
            return dayRecords.filter { $0.kind == .hrv }.compactMap { $0.hrv }.map(Double.init)
        case .spo2:
            return dayRecords.filter { $0.kind == .spo2 }.compactMap { $0.value }.map(Double.init)
        case .temperature:
            return dayRecords.filter { $0.kind == .temperature }.compactMap { $0.valueCelsius }.filter { $0 != nil }.map { $0! }
        }
    }

    private var sleepCard: some View {
        Group {
            if let sleep = app.daily?.sleep {
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Sleep").font(Theme.ui(16, .semibold)).foregroundStyle(Theme.text)
                        Text("Asleep \(sleep.totalMinutes) min · awake \(sleep.awakeMinutes) min · efficiency \(Int(sleep.efficiency ?? 0))%")
                            .font(Theme.ui(12)).foregroundStyle(Theme.mute)
                        Hypnogram(stages: sleepStages(for: app.selectedDay))
                    }
                }
            } else {
                EmptyState(title: "No sleep for this day", message: "The band records sleep in 130-minute blocks; data depends on the firmware window.")
            }
        }
    }

    private func sleepStages(for day: String) -> [UInt8] {
        app.records.filter { $0.kind == .sleep && ($0.dateOnly ? $0.timestamp == day : HumeDate.dayPrefix($0.timestamp) == day) }
            .compactMap { $0.stages }
            .reduce(into: [UInt8]()) { $0.append(contentsOf: $1) }
    }

    private var syncCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("Sync").font(Theme.ui(16, .semibold)).foregroundStyle(Theme.text)
                Text("Pull the band's current memory. This does not recover data the band has rolled over.")
                    .font(Theme.ui(11)).foregroundStyle(Theme.mute)
                HStack {
                    PrimaryButton(title: app.isSyncing ? "Syncing..." : "Pull history") {
                        Task { await app.syncHistory() }
                    }
                    .disabled(app.isSyncing)
                    if app.isSyncing {
                        ProgressView()
                    }
                }
                if app.syncLabel.isEmpty == false {
                    Text(app.syncLabel).font(Theme.mono(10)).foregroundStyle(Theme.mute)
                }
            }
        }
    }

    private var emptyState: some View {
        Card {
            VStack(spacing: 12) {
                Text("No stored data yet").font(Theme.ui(18, .semibold)).foregroundStyle(Theme.text)
                Text("Connect the band and pull history, use a collector, or load demo data to explore the screens.").font(Theme.ui(12)).foregroundStyle(Theme.mute)
                    .multilineTextAlignment(.center)
                HStack {
                    SecondaryButton(title: "Use demo") { app.startDemo() }
                    SecondaryButton(title: "Sync") {
                        Task { await app.syncHistory() }
                    }
                }
            }
        }
    }

    private func dayPrefix(_ day: String) -> String {
        guard let date = HumeDate.date(from: day) else { return "" }
        let calendar = HumeDate.calendar
        let index = calendar.component(.weekday, from: date) - 1
        guard calendar.shortWeekdaySymbols.indices.contains(index) else { return "" }
        return calendar.shortWeekdaySymbols[index]
    }

    private func daySuffix(_ day: String) -> String {
        guard let date = HumeDate.date(from: day) else { return "" }
        return String(HumeDate.calendar.component(.day, from: date))
    }
}
