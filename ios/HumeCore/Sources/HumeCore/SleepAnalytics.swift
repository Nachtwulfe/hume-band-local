import Foundation

/// One minute of the band's sleep staging, placed on a wall-clock timeline.
public struct SleepMinute: Sendable, Equatable {
    /// Minute-floored UTC wall-clock value of the band's naive local timestamp.
    public let date: Date
    /// Stage code: 1 deep, 2 light, 3 REM, 5 awake; other values are unknown.
    public let stage: UInt8

    public init(date: Date, stage: UInt8) {
        self.date = date
        self.stage = stage
    }
}

/// A night's sleep blocks rebuilt as one chronological per-minute timeline.
///
/// The band sends each night as one or more 130-byte blocks (`0x53`). Repeated
/// history syncs return overlapping copies of the same minutes, and blocks do
/// not arrive in chronological order. Summing block minutes therefore inflates
/// sleep (a real 24-night archive contained ~4,100 extra duplicate minutes).
/// This timeline keys each minute by its absolute wall-clock minute, keeping
/// the first value seen; on real hardware overlapping minutes agree exactly.
public struct SleepTimeline: Sendable, Equatable {
    public let day: String
    /// Recorded minutes in time order; gaps are allowed and are not filled.
    public let minutes: [SleepMinute]
    public let blockCount: Int
    public let rawStageMinutes: Int
    public let duplicateMinutesRemoved: Int

    public init(day: String, minutes: [SleepMinute], blockCount: Int, rawStageMinutes: Int) {
        self.day = day
        self.minutes = minutes
        self.blockCount = blockCount
        self.rawStageMinutes = rawStageMinutes
        self.duplicateMinutesRemoved = max(0, rawStageMinutes - minutes.count)
    }

    /// Ordered stage codes for the hypnogram (no gap filler).
    public var stages: [UInt8] { minutes.map(\.stage) }
    public var start: Date? { minutes.first?.date }
    public var end: Date? { minutes.last?.date }

    /// Contiguous runs of recorded minutes, split at gaps in the band's data.
    public var sessions: [[SleepMinute]] {
        guard let first = minutes.first else { return [] }
        var result: [[SleepMinute]] = []
        var current: [SleepMinute] = [first]
        for minute in minutes.dropFirst() {
            if let previous = current.last,
               minute.date.timeIntervalSince(previous.date) == 60 {
                current.append(minute)
            } else {
                result.append(current)
                current = [minute]
            }
        }
        result.append(current)
        return result
    }
}

/// Everything useful you can say about one night from the band's stage blocks.
///
/// All durations are in minutes of recorded stage data, not inferred wall-clock
/// bed time. Awake/REM bouts are counted within contiguous sessions so gaps in
/// the band's records never masquerade as awakenings or REM periods.
public struct SleepNightDetail: Sendable, Equatable {
    public let date: String
    public let stages: [UInt8]
    public let blockCount: Int
    public let rawStageMinutes: Int
    public let duplicateMinutesRemoved: Int
    public let sessionCount: Int

    /// Unique recorded minutes (asleep + awake + unknown); our "time in bed".
    public let recordedMinutes: Int
    public let asleepMinutes: Int
    public let awakeMinutes: Int
    public let deepMinutes: Int
    public let lightMinutes: Int
    public let remMinutes: Int
    public let unknownMinutes: Int
    /// asleep / recorded minutes, in percent.
    public let efficiency: Double?

    /// Awake bouts between the first and last asleep minute of a session
    /// (wake after sleep onset). Trailing/leading awake is not an awakening.
    public let awakenings: Int
    /// Awakening bouts lasting at least `SleepAnalytics.longBoutMinutes`.
    public let longAwakenings: Int
    public let wakeAfterSleepOnsetMinutes: Int
    public let longestAwakeBoutMinutes: Int
    public let longestSleepStretchMinutes: Int

    /// Consecutive REM runs; a "period" is one lasting at least
    /// `SleepAnalytics.remPeriodMinutes` (single-minute REM flips are noise).
    public let remBouts: Int
    public let remPeriods: Int
    /// Minutes of recorded stage data from sleep onset to the first REM minute.
    public let remLatencyMinutes: Int?

    /// Deep/light/REM as a share of asleep time; awake as a share of recorded time.
    public let deepShare: Double?
    public let lightShare: Double?
    public let remShare: Double?
    public let awakeShare: Double?

    /// "HH:MM" band clock times. Onset/wake are the first/last asleep minute,
    /// an estimate from the stage data, not a bed-time sensor reading.
    public let recordedStartClock: String?
    public let recordedEndClock: String?
    public let sleepOnsetClock: String?
    public let finalWakeClock: String?

    public var timeInBedMinutes: Int { recordedMinutes }
}

/// Plain averages over the nights currently shown.
public struct SleepAverages: Sendable, Equatable {
    public let nights: Int
    public let asleepMinutes: Double
    public let efficiency: Double?
    public let awakenings: Double
    public let remMinutes: Double
    public let remShare: Double?
}

public enum SleepAnalytics {
    public static let deepCode: UInt8 = 1
    public static let lightCode: UInt8 = 2
    public static let remCode: UInt8 = 3
    public static let awakeCode: UInt8 = 5
    /// A "long" awakening, and the minimum length of a REM period.
    public static let longBoutMinutes = 5
    public static let remPeriodMinutes = 5
    /// Display target for the "how much sleep" comparison (7h).
    public static let targetMinutes = 420

    public static func isAsleep(_ code: UInt8) -> Bool {
        code == deepCode || code == lightCode || code == remCode
    }

    /// "7h 12m" / "45m" / "0m" for sleep durations.
    public static func duration(_ minutes: Int) -> String {
        let value = max(0, minutes)
        let hours = value / 60
        let remainder = value % 60
        if hours == 0 { return "\(remainder)m" }
        if remainder == 0 { return "\(hours)h" }
        return "\(hours)h \(remainder)m"
    }

    /// Rebuild the chronological per-minute timeline for one recorded date.
    /// Grouping matches `HistoryMetrics.sleepNights`: sleep blocks whose
    /// timestamp starts on `day`, skipping the firmware epoch date.
    public static func timeline(_ records: [HistoryRecord], day: String) -> SleepTimeline? {
        guard day != HistoryMetrics.firmwareEpochDate else { return nil }
        var byMinute: [Date: UInt8] = [:]
        var blockCount = 0
        var rawMinutes = 0
        for record in records where record.kind == .sleep {
            guard HumeDate.dayPrefix(record.timestamp) == day,
                  let stages = record.stages,
                  let stamp = HumeDate.parseTimestamp(record.timestamp) else { continue }
            guard let start = HumeDate.floorToMinute(stamp) else { continue }
            blockCount += 1
            rawMinutes += stages.count
            for (index, stage) in stages.enumerated() {
                guard let minute = HumeDate.calendar.date(byAdding: .minute, value: index, to: start) else { continue }
                // First value wins; overlapping blocks from repeated syncs agree.
                if byMinute[minute] == nil { byMinute[minute] = stage }
            }
        }
        guard !byMinute.isEmpty else { return nil }
        let minutes = byMinute.keys.sorted().map { SleepMinute(date: $0, stage: byMinute[$0]!) }
        return SleepTimeline(day: day, minutes: minutes,
                             blockCount: blockCount, rawStageMinutes: rawMinutes)
    }

    /// Night-level summary for `day`, or nil when the band recorded no stages.
    public static func detail(_ records: [HistoryRecord], day: String) -> SleepNightDetail? {
        guard let timeline = timeline(records, day: day), !timeline.minutes.isEmpty else { return nil }
        return detail(from: timeline)
    }

    public static func detail(from timeline: SleepTimeline) -> SleepNightDetail? {
        let stages = timeline.stages
        guard !stages.isEmpty else { return nil }
        let sessions = timeline.sessions
        let sessionStages = sessions.map { $0.map(\.stage) }

        var deep = 0, light = 0, rem = 0, awake = 0, unknown = 0
        for code in stages {
            switch code {
            case deepCode: deep += 1
            case lightCode: light += 1
            case remCode: rem += 1
            case awakeCode: awake += 1
            default: unknown += 1
            }
        }
        let asleep = deep + light + rem
        let recorded = stages.count

        var awakenings = 0, longAwakenings = 0, waso = 0
        var longestAwake = 0, longestSleepStretch = 0
        var remBouts = 0, remPeriods = 0

        for segment in sessionStages {
            let asleepIndices = segment.indices.filter { isAsleep(segment[$0]) }
            if let first = asleepIndices.first, let last = asleepIndices.last {
                var index = first
                while index <= last {
                    if segment[index] == awakeCode {
                        let start = index
                        while index <= last && segment[index] == awakeCode { index += 1 }
                        let length = index - start
                        awakenings += 1
                        if length >= longBoutMinutes { longAwakenings += 1 }
                        waso += length
                        longestAwake = max(longestAwake, length)
                    } else {
                        index += 1
                    }
                }
            }
            var run = 0
            for code in segment {
                if isAsleep(code) {
                    run += 1
                    longestSleepStretch = max(longestSleepStretch, run)
                } else {
                    run = 0
                }
            }
            var index = 0
            while index < segment.count {
                if segment[index] == remCode {
                    let start = index
                    while index < segment.count && segment[index] == remCode { index += 1 }
                    remBouts += 1
                    if index - start >= remPeriodMinutes { remPeriods += 1 }
                } else {
                    index += 1
                }
            }
        }

        let firstAsleep = stages.firstIndex(where: isAsleep)
        let lastAsleep = stages.lastIndex(where: isAsleep)
        let firstREM = stages.firstIndex(where: { $0 == remCode })
        let remLatency: Int? = {
            guard let onset = firstAsleep, let remStart = firstREM, remStart >= onset else { return nil }
            return remStart - onset
        }()

        let onsetClock = firstAsleep.map { HumeDate.clock(timeline.minutes[$0].date) }
        let wakeClock = lastAsleep.map { HumeDate.clock(timeline.minutes[$0].date) }

        return SleepNightDetail(
            date: timeline.day,
            stages: stages,
            blockCount: timeline.blockCount,
            rawStageMinutes: timeline.rawStageMinutes,
            duplicateMinutesRemoved: timeline.duplicateMinutesRemoved,
            sessionCount: sessions.count,
            recordedMinutes: recorded,
            asleepMinutes: asleep,
            awakeMinutes: awake,
            deepMinutes: deep,
            lightMinutes: light,
            remMinutes: rem,
            unknownMinutes: unknown,
            efficiency: share(asleep, of: recorded),
            awakenings: awakenings,
            longAwakenings: longAwakenings,
            wakeAfterSleepOnsetMinutes: waso,
            longestAwakeBoutMinutes: longestAwake,
            longestSleepStretchMinutes: longestSleepStretch,
            remBouts: remBouts,
            remPeriods: remPeriods,
            remLatencyMinutes: remLatency,
            deepShare: share(deep, of: asleep),
            lightShare: share(light, of: asleep),
            remShare: share(rem, of: asleep),
            awakeShare: share(awake, of: recorded),
            recordedStartClock: timeline.start.map(HumeDate.clock),
            recordedEndClock: timeline.end.map(HumeDate.clock),
            sleepOnsetClock: onsetClock,
            finalWakeClock: wakeClock
        )
    }

    /// Build details for several nights in one pass over the archive (the app
    /// holds tens of thousands of history records).
    public static func details(_ records: [HistoryRecord], days: [String]) -> [SleepNightDetail] {
        let wanted = Set(days)
        var grouped: [String: [HistoryRecord]] = [:]
        for record in records where record.kind == .sleep {
            let day = HumeDate.dayPrefix(record.timestamp)
            if wanted.contains(day) { grouped[day, default: []].append(record) }
        }
        return days.compactMap { day in
            guard let group = grouped[day],
                  let timeline = timeline(group, day: day) else { return nil }
            return detail(from: timeline)
        }
    }

    /// Averages over nights with actual sleep, newest-first order irrelevant.
    public static func averages(_ details: [SleepNightDetail]) -> SleepAverages? {
        let usable = details.filter { $0.asleepMinutes > 0 }
        guard !usable.isEmpty else { return nil }
        let count = Double(usable.count)
        let meanAsleep = Double(usable.map(\.asleepMinutes).reduce(0, +)) / count
        let meanAwakenings = Double(usable.map(\.awakenings).reduce(0, +)) / count
        let meanREM = Double(usable.map(\.remMinutes).reduce(0, +)) / count
        let efficiencies = usable.compactMap(\.efficiency)
        let remShares = usable.compactMap(\.remShare)
        return SleepAverages(
            nights: usable.count,
            asleepMinutes: Rounding.even(meanAsleep, 1),
            efficiency: efficiencies.isEmpty ? nil : Rounding.even(efficiencies.reduce(0, +) / Double(efficiencies.count), 1),
            awakenings: Rounding.even(meanAwakenings, 1),
            remMinutes: Rounding.even(meanREM, 1),
            remShare: remShares.isEmpty ? nil : Rounding.even(remShares.reduce(0, +) / Double(remShares.count), 1)
        )
    }

    private static func share(_ part: Int, of whole: Int) -> Double? {
        guard whole > 0 else { return nil }
        return Rounding.even(100.0 * Double(part) / Double(whole), 1)
    }
}
