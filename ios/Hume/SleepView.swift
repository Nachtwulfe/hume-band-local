import SwiftUI
import HumeCore

struct SleepView: View {
    @EnvironmentObject var app: AppModel
    @State private var selectedDate: String?

    private var nights: [SleepNight] { app.nights }
    private var effectiveDate: String { selectedDate ?? nights.first?.date ?? app.selectedDay }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if nights.isEmpty {
                    emptyCard
                } else {
                    picker
                    nightCard
                    stagesCard
                    trendCard
                    note
                }
            }
            .padding(16)
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("Sleep")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if selectedDate == nil { selectedDate = nights.first?.date } }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Sleep").font(.system(size: 28, weight: .bold, design: .rounded))
                Text("\(nights.count) night\(nights.count == 1 ? "" : "s") from the band's per-minute stage blocks")
                    .font(Theme.ui(11)).foregroundStyle(Theme.mute)
            }
            Spacer()
            StatusPill(text: app.demo ? "Demo" : "Band data", color: app.demo ? Theme.amber : Theme.green)
        }
    }

    private var emptyCard: some View {
        Card {
            EmptyState(title: "No sleep recorded",
                       message: "The iPhone has \(app.records.count) stored history records but no sleep blocks. Connect the band (or the collector) and pull history; the band stores sleep in 130-minute blocks and keeps roughly 4–5 days.")
        }
    }

    private var trendCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("Asleep per night (last \(nights.count))").font(Theme.ui(16, .semibold)).foregroundStyle(Theme.text)
                let maxMinutes = max(1, nights.map(\.totalMinutes).max() ?? 1)
                ForEach(nights.reversed(), id: \.date) { night in
                    HStack(spacing: 8) {
                        Text(night.date).font(Theme.mono(10)).foregroundStyle(Theme.mute).frame(width: 78, alignment: .leading)
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(Color.white.opacity(0.06))
                                Rectangle().fill(Theme.cyan)
                                    .frame(width: geo.size.width * Double(night.totalMinutes) / Double(maxMinutes))
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                        }
                        .frame(height: 10)
                        Text("\(Int(night.totalMinutes / 60))h\(Int(night.totalMinutes % 60))m")
                            .font(Theme.mono(10)).foregroundStyle(Theme.text).frame(width: 46, alignment: .trailing)
                    }
                }
            }
        }
    }

    private var picker: some View {
        List {
            ForEach(nights, id: \.date) { night in
                Button {
                    selectedDate = night.date
                } label: {
                    HStack {
                        Text(night.date).foregroundStyle(night.date == effectiveDate ? Theme.cyan : Theme.text)
                        Spacer()
                        Text("\(Int(night.totalMinutes / 60))h \(Int(night.totalMinutes % 60))m")
                            .font(Theme.mono(11)).foregroundStyle(Theme.mute)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .listStyle(.plain)
        .frame(maxHeight: 220)
        .background(Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var night: SleepNight? {
        nights.first { $0.date == effectiveDate }
    }

    private var nightCard: some View {
        Group {
            if let night {
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(night.date).font(Theme.ui(18, .semibold)).foregroundStyle(Theme.text)
                            Spacer()
                            Text(night.blocks == 1 ? "1 block" : "\(night.blocks) blocks")
                                .font(Theme.mono(10)).foregroundStyle(Theme.mute)
                        }
                        HStack(spacing: 12) {
                            StatTile(title: "Asleep", value: "\(night.totalMinutes) min", subtitle: nil, accent: Theme.green)
                            StatTile(title: "Awake", value: "\(night.awakeMinutes) min", subtitle: nil, accent: Theme.mute)
                            StatTile(title: "Efficiency", value: night.efficiency.map { "\(Int($0))%" } ?? "—", subtitle: nil, accent: Theme.cyan)
                        }
                        if let window = HistoryMetrics.sleepBlockTimes(app.records, day: night.date) {
                            Text("Recorded blocks \(window.first)–\(window.last) · \(night.blocks) block\(night.blocks == 1 ? "" : "s")")
                                .font(Theme.mono(10)).foregroundStyle(Theme.mute)
                        }
                        Hypnogram(stages: stagesFor(night.date))
                            .padding(.top, 4)
                        Text("Stage codes: 1 deep, 2 light, 3 REM, 5 awake. The mapping was derived from data shape, not vendor source.")
                            .font(Theme.ui(10)).foregroundStyle(Theme.mute)
                    }
                }
            } else {
                EmptyState(title: "Night not found", message: "Pick another night from the list.")
            }
        }
    }

    private var stagesCard: some View {
        Group {
            if let night {
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Stage breakdown").font(Theme.ui(16, .semibold)).foregroundStyle(Theme.text)
                        stageRow("Deep", night.deepMinutes, Theme.pink)
                        stageRow("Light", night.lightMinutes, Theme.cyan)
                        stageRow("REM", night.remMinutes, Theme.amber)
                        stageRow("Awake", night.awakeMinutes, Color.white.opacity(0.35))
                    }
                }
            }
        }
    }

    private func stageRow(_ title: String, _ minutes: Int, _ color: Color) -> some View {
        HStack {
            Text(title).font(Theme.ui(12)).foregroundStyle(Theme.text)
            Spacer()
            Text("\(minutes) min").font(Theme.mono(11)).foregroundStyle(Theme.mute)
        }
        .padding(.vertical, 4)
        .overlay(alignment: .leading) {
            HStack {
                Color.clear.frame(width: 4, height: 14)
                color.frame(width: 3, height: 14)
            }
        }
    }

    private var note: some View {
        Text("Sleep is attributed to the date the band recorded the block. `totalMinutes` excludes awake; awake is part of the efficiency denominator.")
            .font(Theme.ui(10)).foregroundStyle(Theme.mute)
    }

    private func stagesFor(_ day: String) -> [UInt8] {
        app.records
            .filter { $0.kind == .sleep && ($0.dateOnly ? $0.timestamp == day : HumeDate.dayPrefix($0.timestamp) == day) }
            .compactMap { $0.stages }
            .reduce(into: [UInt8]()) { $0.append(contentsOf: $1) }
    }
}
