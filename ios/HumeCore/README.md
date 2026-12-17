# HumeCore

Pure Swift parsing and metrics for the J2208-family Hume band (Hume Band V2 /
2301B / X3B). No UIKit, CoreBluetooth, SwiftData or I/O: everything is a
synchronous value-type function over `Data` and arrays, so it can be unit
tested on the Mac and reused by the iOS app unchanged.

Swift 6 language mode, iOS 17 / macOS 14+.

## Layout

```
Sources/HumeCore/
  Frame.swift              16-byte command builder + additive checksum, history
                           start/continue/delete frames, <op> FF terminator split
  LiveMeasurement.swift    0x28 live panel decoder (types 1-4), plausibility
                           checks, zero/off-wrist handling, sanitized values
  BCD.swift / Dates.swift  BCD encode/decode and naive date helpers (UTC)
  HistoryDecoders.swift    totals (26/27), steps (25), sleep (130-byte blocks),
                           HR (10), HRV (15 + BP), SpO2 (10), temp (11)
  HistoryAccumulator.swift paginator/accumulator: strips terminators (standalone
                           or appended), prompts continue mode 2 every 50 data
                           packets and on idle, reassembles records
  Models.swift             HistoryRecord, SleepBlock, SleepNight, DailySummary,
                           HRVBaseline, RecoveryWeights/Score
  HistoryMetrics.swift     sleep rollups, daily rollup, 14-day HRV baseline,
                           resting HR, and the 40/20/40 recovery heuristic
                           with the 420-minute sleep target
  DemoFeed.swift           deterministic synthetic live frames and history
                           packets (seeded; round-trips through the decoders)
Tests/HumeCoreTests/       101 XCTest cases
```

## Protocol notes implemented

- Commands are 16 bytes: `byte[0]` opcode, `bytes[1..14]` args, `byte[15] =
  sum(bytes 0..14) & 0xFF`. This is an additive checksum, not a CRC.
- Notifications are variable length and are not checksummed. `0x28` carries the
  full panel: `[1]` type (1 HRV, 2 heart, 3 SpO2, 4 temp), `[2]` HR,
  `[3]` SpO2, `[4]` HRV, `[5]` stress, `[6]` sys, `[7]` dia,
  `[8..9]` temperature x 0.1 C (uint16 LE).
- History requests are `[op, mode, 0, 0, BCD yy mm dd HH MM SS]` with an
  all-zero date meaning "everything stored"; mode 2 continues. `0x51` requests
  are date-only. End of data is the byte pair `<op> FF`, either standalone or
  appended to the final data packet (0x51 does the latter).
- Record timestamps are BCD at +3..+8; daily-total records are date-only at
  +2..+4. Blood pressure rides in hourly HRV records (+13/+14) and zeros mean
  the firmware sent nothing.
- Sleep stage codes: 1 deep, 2 light, 3 REM, 5 awake. A night is grouped by
  date across 130-byte blocks; total is deep+light+REM (awake is separate and
  part of the efficiency denominator).

## Metrics parity

`HistoryMetrics` mirrors `hume/metrics.py` field for field: population SD for
the HRV baseline (minimum 3 values), lowest 00:00-08:59 HR with a day-minimum
fallback, and recovery = HRV 40% + resting HR 20% + sleep 40%, each component
clamped to 0-100, sleep linear against 420 minutes. Rounding is half-to-even
to match Python's `round()`. The firmware-epoch date 2026-07-07 is skipped in
sleep aggregation, as in the reference.

## Tests

```sh
cd ~/hume-ios/HumeCore
swift test
```

The suite covers framing/checksum vectors, live types/zeros/invalid values,
every history type (including stride 27 totals and appended terminators),
paging every 50 packets plus idle prompts, BP zero-skipping, sleep stage
aggregation, recovery math and weights, DemoFeed determinism and round-trips.

DemoFeed is deterministic per seed: the same seed always yields the same live
frames and history packets, and `DemoFeed.packets` output decodes back to the
same records. Use `DemoFeed.livePackets`/`liveReadings` for UI previews and
`DemoFeed.download(opcode:days:seed:)` for synthetic history.