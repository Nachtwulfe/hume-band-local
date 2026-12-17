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
                    Card {
                        EmptyState(title: "No sleep recorded",
                                   message: "Connect the band and pull history. The band stores sleep in 130-minute blocks.")
                    }
                } else {
                    picker
                    nightCard
                    stagesCard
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
                Text("From the band's per-minute stage blocks").font(Theme.ui(11)).foregroundStyle(Theme.mute)
            }
            Spacer()
            StatusPill(text: app.demo ? "Demo" : "Band data", color: app.demo ? Theme.amber : Theme.green)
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
