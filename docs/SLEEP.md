# Sleep tab — what the numbers mean

The Sleep tab answers three questions the band's own staging did not: **how much
sleep did I get**, **how often was I awake**, and **was I in REM (and deep/light)
sleep**. It works entirely on the phone from the band's `0x53` sleep blocks
stored in `HumeStore`; no cloud, no vendor account, no new BLE commands.

Code: `ios/HumeCore/Sources/HumeCore/SleepAnalytics.swift` (pure, testable
computation), `ios/Hume/SleepView.swift` (UI),
`ios/HumeCore/Tests/HumeCoreTests/SleepAnalyticsTests.swift` (15 unit tests).
Everything is computed on demand from stored records, so old data gains the new
analysis without re-syncing the band.

## Input: the band's stage blocks

A sleep block is 130 bytes: a BCD timestamp, a stage-minute count, then one byte
per minute. Stage codes (derived from data shape, **not** vendor source):

| Code | Stage | Colour in the app |
|---|---|---|
| 1 | Deep | pink |
| 2 | Light | cyan |
| 3 | REM | amber |
| 5 | Awake | pale white |
| other | unknown (counted, never "asleep") | — |

`HistoryMetrics.sleepNights` groups blocks by the date in the block timestamp
(`yyyy-MM-dd`) and sums their stage minutes. That is still what Today/Insights
and the recovery heuristic use, and it is unchanged by this work.

## Why de-duplication is necessary

Repeated history syncs return overlapping copies of the same night, and blocks
do not arrive in chronological order. On a real 24-night archive, summing the
blocks reported up to ~18 hours of "sleep" for some nights because thousands of
minutes were duplicates. `SleepAnalytics.timeline` therefore rebuilds a
**chronological per-minute timeline**:

1. Each block's timestamp is floored to the minute (headers can differ by
   seconds, e.g. `23:00:00` vs `00:33:57`) and interpreted as UTC-wall-clock,
   matching the band's naive local clock.
2. Minute *i* of the block maps to `blockStart + i` minutes.
3. A dictionary keyed by absolute minute keeps the first value seen (first wins,
   deterministic). On real hardware every overlapping minute agreed exactly.
4. The unique minutes are sorted into a `[SleepMinute]` timeline; gaps are left
   as gaps, never filled with invented stages.

`duplicateMinutesRemoved` and `blockCount` are shown on the "How much sleep"
card so the de-duplication is visible rather than hidden. A regression test
checks that when there are no duplicates the new detail matches the old
`SleepNight` totals field for field.

## Definitions

All durations are **minutes of recorded stage data**, not inferred wall-clock
bed time.

| Term | Definition |
|---|---|
| Asleep | deep + light + REM minutes |
| Awake | minutes with code 5 |
| In bed | all unique recorded minutes (asleep + awake + unknown) |
| Efficiency | asleep ÷ in bed × 100 |
| 7h target | 420 minutes; used only for the comparison bar, not the recovery score |
| Session | a contiguous run of recorded minutes; gaps split sessions |
| Awakenings | awake bouts starting **after the first** and **before the last** asleep minute of a session (wake after sleep onset, WASO). Leading awake before sleep onset and the final wake are not awakenings; a 1-minute stage flip is still counted |
| Long awakening | awakening bout ≥ 5 minutes |
| WASO minutes | total minutes inside those awakening bouts |
| Longest awake / longest sleep | longest single awake bout / longest unbroken asleep run within a session |
| REM bouts | every consecutive REM run within a session |
| REM periods | REM runs ≥ 5 minutes (single-minute REM flips are staging noise) |
| First REM | minutes of recorded stage data from sleep onset to the first REM minute; absent when no REM was recorded |
| Deep / light / REM share | stage minutes ÷ asleep minutes |
| Awake share | awake minutes ÷ in bed minutes |
| Fell asleep / Woke up | band clock of the first / last asleep minute — an estimate from staging, not a bed-time sensor |
| Recorded window | band clock of the first / last unique recorded minute |

`SleepAnalytics.averages` computes the "Typical night (last N)" card over the
nights currently listed (the app shows the newest 14), skipping nights with no
sleep. `SleepAnalytics.details(records, days:)` groups the archive once and
builds every night's detail in a single pass, so a 17,000-record phone store is
cheap to render.

## Caveats

- **Night splitting:** nights are attributed to the date the band stamped on
  each block, so a night spanning midnight can be split across two dates. The
  "Recorded" window shows the actual clock times, and the "Sessions" tile shows
  when the band left gaps. The trend chart uses the same per-date grouping.
- **Stage noise:** the band's optical staging flips codes minute by minute. That
  is why long awakenings, longest bouts and REM periods (≥5 min) are shown next
  to the raw counts, and why the stage-code mapping is labelled as derived from
  data shape.
- **No REM** can mean genuinely no REM recorded, or firmware/fit that never
  emitted code 3; the app says so explicitly rather than showing "0%" alone.
- **Gaps are not wakefulness:** unrecorded stretches are excluded from
  awakenings, REM periods and unbroken-sleep runs.
- Times use the band's naive local clock (no timezone), rendered as UTC wall
  clock by `HumeDate` so arithmetic is device-independent.
- Recovery and the daily rollup still use the original summed `SleepNight`
  totals; only the Sleep tab uses the de-duplicated timeline. See the note under
  "Verification and limits" in the top-level README.
- The band keeps roughly 4–5 days on-device; the collector can archive more.
  Stage data is an optical estimate, not clinical polysomnography or medical
  advice.

## Verification

`swift test` in `ios/HumeCore` runs 129 tests (114 existing + 15
`SleepAnalyticsTests`): overlap de-duplication, chronological ordering,
second-offset alignment, WASO bout counting, gap handling, REM period
thresholds, unknown codes, agreement with `sleepNights` on non-duplicated data,
duration formatting, averages, and demo-feed sanity.

The 1.1 (build 2) binary was built for the physical iPhone, installed with
`devicectl`, launched and verified running; its store continued to accumulate
live/history records. Running the shipped analytics over the phone's real
17,513-record store produced 14 nightly details, e.g. 2026-12-16: 115 min
asleep, 5 min awake, 95.8% efficiency, 0 awakenings, 25 min REM in 3 periods;
and 2026-12-09: 479 min asleep, 12 awakenings, 115 min REM (24.0% of sleep),
624 duplicate minutes removed.
