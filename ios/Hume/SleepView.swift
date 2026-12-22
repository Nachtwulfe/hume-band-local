import SwiftUI
import HumeCore

/// Sleep tab: answers "how much did I sleep?", "how often was I awake?" and
/// "was I in REM / deep / light?" from the band's per-minute stage blocks.
struct SleepView: View {
    @EnvironmentObject var app: AppModel
    @State private var selectedDate: String?
    @State private var nightDetails: [String: SleepNightDetail] = [:]

    private var nights: [SleepNight] { app.nights }
    private var effectiveDate: String { selectedDate ?? nights.first?.date ?? app.selectedDay }
    private var detail: SleepNightDetail? { nightDetails[effectiveDate] }
    private var allDetails: [SleepNightDetail] { nightDetails.values.sorted { $0.date > $1.date } }
    private var averages: SleepAverages? { SleepAnalytics.averages(allDetails) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if nights.isEmpty {
                    emptyCard
                } else {
                    picker
                    if let detail {
                        summaryCard(detail)
                        timingCard(detail)
                        interruptionsCard(detail)
                        stagesCard(detail)
                        hypnogramCard(detail)
                    } else {
                        Card { EmptyState(title: "Night not found", message: "Pick another night from the list.") }
                    }
                    if let averages { averagesCard(averages) }
                    trendCard
                    note
                }
            }
            .padding(16)
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("Sleep")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if selectedDate == nil { selectedDate = nights.first?.date }
            reload()
        }
        .onChange(of: app.records.count) { _, _ in reload() }
    }

    private func reload() {
        nightDetails = Dictionary(uniqueKeysWithValues:
            SleepAnalytics.details(app.records, days: nights.map(\.date)).map { ($0.date, $0) })
    }

    // MARK: - Header, empty state, picker

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Sleep").font(.system(size: 28, weight: .bold, design: .rounded))
                Text("\(nights.count) night\(nights.count == 1 ? "" : "s") · duration, awakenings, REM & stages")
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

    private var picker: some View {
        List {
            ForEach(nights, id: \.date) { night in
                Button {
                    selectedDate = night.date
                } label: {
                    HStack {
                        Text(night.date).foregroundStyle(night.date == effectiveDate ? Theme.cyan : Theme.text)
                        Spacer()
                        let d = nightDetails[night.date]
                        Text(d.map { SleepAnalytics.duration($0.asleepMinutes) } ?? SleepAnalytics.duration(night.totalMinutes))
                            .font(Theme.mono(11)).foregroundStyle(Theme.mute)
                        if let d, d.awakenings > 0 {
                            Text("· \(d.awakenings)× awake").font(Theme.mono(10)).foregroundStyle(Theme.mute)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .listStyle(.plain)
        .frame(maxHeight: 220)
        .background(Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - How much sleep

    private func summaryCard(_ d: SleepNightDetail) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("How much sleep did I get?").font(Theme.ui(16, .semibold)).foregroundStyle(Theme.text)
                    Spacer()
                    Text(d.date).font(Theme.mono(11)).foregroundStyle(Theme.mute)
                }
                Text(SleepAnalytics.duration(d.asleepMinutes))
                    .font(.system(size: 40, weight: .bold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(Theme.green)
                Text("asleep · \(SleepAnalytics.duration(d.recordedMinutes)) in bed · \(percent(d.efficiency)) efficiency")
                    .font(Theme.ui(12)).foregroundStyle(Theme.mute)

                comparisonBar(d)

                let delta = d.asleepMinutes - SleepAnalytics.targetMinutes
                Text(delta >= 0
                     ? "\(SleepAnalytics.duration(delta)) above the 7h target"
                     : "\(SleepAnalytics.duration(-delta)) short of the 7h target")
                    .font(Theme.ui(11)).foregroundStyle(delta >= 0 ? Theme.green : Theme.amber)

                if d.duplicateMinutesRemoved > 0 {
                    Text("De-duplicated \(d.duplicateMinutesRemoved) repeated minutes from \(d.blockCount) overlapping blocks — the band re-sends them on each history sync.")
                        .font(Theme.ui(10)).foregroundStyle(Theme.mute)
                } else {
                    Text("\(d.blockCount) block\(d.blockCount == 1 ? "" : "s") · \(d.recordedMinutes) unique minutes of stage data")
                        .font(Theme.ui(10)).foregroundStyle(Theme.mute)
                }
            }
        }
    }

    private func comparisonBar(_ d: SleepNightDetail) -> some View {
        let scale = Double(max(d.asleepMinutes, SleepAnalytics.targetMinutes))
        return VStack(alignment: .leading, spacing: 6) {
            barRow(label: "This night", minutes: Double(d.asleepMinutes), scale: scale, color: Theme.green)
            barRow(label: "7h target", minutes: Double(SleepAnalytics.targetMinutes), scale: scale, color: Theme.cyan)
        }
    }

    private func barRow(label: String, minutes: Double, scale: Double, color: Color) -> some View {
        HStack(spacing: 8) {
            Text(label).font(Theme.ui(10)).foregroundStyle(Theme.mute).frame(width: 68, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.white.opacity(0.06))
                    Rectangle().fill(color).frame(width: geo.size.width * min(1, minutes / max(1, scale)))
                }
                .clipShape(RoundedRectangle(cornerRadius: 3))
            }
            .frame(height: 9)
            Text(SleepAnalytics.duration(Int(minutes))).font(Theme.mono(10)).foregroundStyle(Theme.text)
                .frame(width: 52, alignment: .trailing)
        }
    }

    // MARK: - When

    private func timingCard(_ d: SleepNightDetail) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("When").font(Theme.ui(16, .semibold)).foregroundStyle(Theme.text)
                HStack(spacing: 10) {
                    StatTile(title: "Fell asleep", value: d.sleepOnsetClock ?? "—", subtitle: "first asleep min", accent: Theme.cyan)
                    StatTile(title: "Woke up", value: d.finalWakeClock ?? "—", subtitle: "last asleep min", accent: Theme.amber)
                }
                HStack(spacing: 10) {
                    StatTile(title: "Recorded", value: "\(d.recordedStartClock ?? "—")–\(d.recordedEndClock ?? "—")",
                             subtitle: "band's clock", accent: Theme.text)
                    StatTile(title: "Sessions", value: "\(d.sessionCount)", subtitle: d.sessionCount == 1 ? "continuous" : "separated by gaps", accent: Theme.mute)
                }
                Text("Times come from the band's stage-block timestamps (its local clock, no timezone). Gaps are stretches with no recorded stage data, not time you were awake.")
                    .font(Theme.ui(10)).foregroundStyle(Theme.mute)
            }
        }
    }

    // MARK: - How often awake

    private func interruptionsCard(_ d: SleepNightDetail) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("How often was I awake?").font(Theme.ui(16, .semibold)).foregroundStyle(Theme.text)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(d.awakenings)").font(.system(size: 36, weight: .bold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(d.awakenings > 5 ? Theme.amber : Theme.green)
                    Text(d.awakenings == 1 ? "time awake" : "times awake").font(Theme.ui(14)).foregroundStyle(Theme.text)
                    Spacer()
                    Text("\(d.longAwakenings) lasting ≥5 min").font(Theme.mono(10)).foregroundStyle(Theme.mute)
                }
                Text("Each awake bout between falling asleep and your final wake counts once; a 1-minute stage flip counts too.")
                    .font(Theme.ui(10)).foregroundStyle(Theme.mute)
                HStack(spacing: 10) {
                    StatTile(title: "Awake total", value: SleepAnalytics.duration(d.awakeMinutes), subtitle: "\(percent(d.awakeShare)) of night", accent: Theme.mute)
                    StatTile(title: "After falling asleep", value: SleepAnalytics.duration(d.wakeAfterSleepOnsetMinutes), subtitle: "WASO", accent: Theme.amber)
                }
                HStack(spacing: 10) {
                    StatTile(title: "Longest awake", value: SleepAnalytics.duration(d.longestAwakeBoutMinutes), subtitle: "single bout", accent: Theme.amber)
                    StatTile(title: "Longest sleep", value: SleepAnalytics.duration(d.longestSleepStretchMinutes), subtitle: "unbroken", accent: Theme.green)
                }
            }
        }
    }

    // MARK: - REM & stages

    private func stagesCard(_ d: SleepNightDetail) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("REM & sleep stages").font(Theme.ui(16, .semibold)).foregroundStyle(Theme.text)
                stageBar("Deep", d.deepMinutes, d.deepShare, Theme.pink, denominator: d.asleepMinutes)
                stageBar("Light", d.lightMinutes, d.lightShare, Theme.cyan, denominator: d.asleepMinutes)
                stageBar("REM", d.remMinutes, d.remShare, Theme.amber, denominator: d.asleepMinutes)
                stageBar("Awake", d.awakeMinutes, d.awakeShare, Color.white.opacity(0.35), denominator: d.recordedMinutes)
                Divider().background(Theme.line)
                HStack(spacing: 10) {
                    StatTile(title: "REM periods", value: "\(d.remPeriods)", subtitle: "runs ≥5 min", accent: Theme.amber)
                    StatTile(title: "First REM", value: d.remLatencyMinutes.map(SleepAnalytics.duration) ?? "none", subtitle: "after sleep onset", accent: Theme.amber)
                    StatTile(title: "REM share", value: percent(d.remShare), subtitle: "of asleep time", accent: Theme.amber)
                }
                if d.remMinutes == 0 {
                    Text("No REM was recorded for this night. That can mean no REM, or band/firmware staging that never emitted code 3.")
                        .font(Theme.ui(10)).foregroundStyle(Theme.amber)
                }
                Text("Stage codes: 1 deep, 2 light, 3 REM, 5 awake. The mapping was derived from data shape, not vendor source, and is not clinical polysomnography.")
                    .font(Theme.ui(10)).foregroundStyle(Theme.mute)
            }
        }
    }

    private func stageBar(_ title: String, _ minutes: Int, _ share: Double?, _ color: Color, denominator: Int) -> some View {
        let fraction = denominator > 0 ? Double(minutes) / Double(denominator) : 0
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(Theme.ui(12)).foregroundStyle(Theme.text)
                Spacer()
                Text(SleepAnalytics.duration(minutes)).font(Theme.mono(11)).foregroundStyle(Theme.text)
                Text(percent(share)).font(Theme.mono(10)).foregroundStyle(Theme.mute).frame(width: 44, alignment: .trailing)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.white.opacity(0.06))
                    Rectangle().fill(color).frame(width: geo.size.width * min(1, max(0, fraction)))
                }
                .clipShape(RoundedRectangle(cornerRadius: 3))
            }
            .frame(height: 7)
        }
    }

    // MARK: - Hypnogram

    private func hypnogramCard(_ d: SleepNightDetail) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("Night timeline").font(Theme.ui(16, .semibold)).foregroundStyle(Theme.text)
                Hypnogram(stages: d.stages)
                HStack {
                    Text(d.recordedStartClock ?? "—").font(Theme.mono(10)).foregroundStyle(Theme.mute)
                    Spacer()
                    Text("\(d.recordedMinutes) recorded minutes").font(Theme.mono(10)).foregroundStyle(Theme.mute)
                    Spacer()
                    Text(d.recordedEndClock ?? "—").font(Theme.mono(10)).foregroundStyle(Theme.mute)
                }
                HStack(spacing: 12) {
                    legend("Deep", Theme.pink); legend("Light", Theme.cyan)
                    legend("REM", Theme.amber); legend("Awake", Color.white.opacity(0.35))
                }
            }
        }
    }

    private func legend(_ text: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 9, height: 9)
            Text(text).font(Theme.ui(10)).foregroundStyle(Theme.mute)
        }
    }

    // MARK: - Typical night & trend

    private func averagesCard(_ a: SleepAverages) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("Typical night (last \(a.nights))").font(Theme.ui(16, .semibold)).foregroundStyle(Theme.text)
                HStack(spacing: 10) {
                    StatTile(title: "Avg asleep", value: SleepAnalytics.duration(Int(a.asleepMinutes.rounded())), subtitle: "per night", accent: Theme.green)
                    StatTile(title: "Avg awake", value: String(format: "%.1f", a.awakenings), subtitle: "times / night", accent: Theme.amber)
                }
                HStack(spacing: 10) {
                    StatTile(title: "Avg REM", value: SleepAnalytics.duration(Int(a.remMinutes.rounded())), subtitle: "\(percent(a.remShare)) of sleep", accent: Theme.amber)
                    StatTile(title: "Avg efficiency", value: percent(a.efficiency), subtitle: "asleep / in bed", accent: Theme.cyan)
                }
            }
        }
    }

    private var trendCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("Asleep per night (last \(nights.count))").font(Theme.ui(16, .semibold)).foregroundStyle(Theme.text)
                let maxMinutes = max(1, allDetails.map(\.asleepMinutes).max() ?? 1, nights.map(\.totalMinutes).max() ?? 1)
                ForEach(Array(nights.reversed()), id: \.date) { night in
                    let minutes = nightDetails[night.date]?.asleepMinutes ?? night.totalMinutes
                    HStack(spacing: 8) {
                        Text(night.date).font(Theme.mono(10)).foregroundStyle(Theme.mute).frame(width: 78, alignment: .leading)
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(Color.white.opacity(0.06))
                                Rectangle().fill(Theme.cyan)
                                    .frame(width: geo.size.width * Double(minutes) / Double(maxMinutes))
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                        }
                        .frame(height: 10)
                        Text(SleepAnalytics.duration(minutes))
                            .font(Theme.mono(10)).foregroundStyle(Theme.text).frame(width: 52, alignment: .trailing)
                    }
                }
            }
        }
    }

    private var note: some View {
        Text("Definitions: asleep = deep + light + REM minutes; in bed = all unique recorded minutes; efficiency = asleep ÷ in bed. Awakenings are awake bouts between the first and last asleep minute of a session (WASO); a long awakening is ≥5 min, a REM period is a REM run ≥5 min. Sleep is attributed to the date the band stamped the block, so a night crossing midnight can be split; the recorded window above shows the real clock times. These are the band's optical stage estimates, not medical advice.")
            .font(Theme.ui(10)).foregroundStyle(Theme.mute)
    }

    private func percent(_ value: Double?) -> String {
        guard let value else { return "—" }
        return "\(Int(value.rounded()))%"
    }
}
