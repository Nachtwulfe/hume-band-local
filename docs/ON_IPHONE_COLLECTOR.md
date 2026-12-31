# On-iPhone collector (1.2)

Before 1.2, "Direct BLE" was a viewer: the phone connected to the band, started
the `0x28` live stream once, ran one history sweep, and stored the results. The
real *collector* (holding the band, keeping the stream alive, archiving history)
was the optional Python bridge on a Mac/Linux computer, reached over Tailscale.

1.2 moves that role into the app. **Settings → Connection mode → On iPhone** is
the collector. Nothing else needs to be running: no Mac, no bridge, no Tailscale,
no collector URL or token.

## What it does

- **Auto-connects on launch.** The remembered band UUID is retrieved and
  connected as soon as the app starts (or Bluetooth powers on), so the phone
  holds the band's single BLE central in real time. CoreBluetooth state
  restoration (`CBCentralManagerOptionRestoreIdentifierKey` plus
  `centralManager(_:willRestoreState:)`) lets iOS relaunch the app for Bluetooth
  events; `UIBackgroundModes = bluetooth-central` is already in `Info.plist`.
- **Keeps the ~2 Hz live stream alive.** The firmware stops the optical
  measurement on its own timer and whenever another opcode is issued. A
  `LiveStreamWatchdog` (pure Swift in `HumeCore`, unit-tested with compressed
  timers) polls at `idleThreshold / 4`, re-arms `0x28` after 6 s of silence
  (the same cadence as the Mac bridge's `--live-idle`), and reconnects the
  peripheral when repeated re-arms fail (36 s). During a history sweep it uses
  a slower 20 s re-arm so a long sweep never leaves the collector dark.
  Last-frame time is tracked for *every* `0x28` notification, including
  off-wrist zeros and firmware rejections, separately from the last stored
  sample, so a normal no-reading gap doesn't trigger a restart.
- **Resumes after every history sweep.** A sweep steals the measurement channel;
  the resume is unconditional, not guarded by a flag the sweep just cleared.
- **Archives history continuously.** A full sweep runs once 1.2 s after the
  connection is ready and then every 30 minutes while connected (the same cadence
  as the Mac bridge's `--history-sync`). The band keeps ~4-5 days; repeated
  sweeps preserve records on the phone after the band drops them.
- **Stays out of the way in Collector mode.** `stopCollector()` gates every
  auto-connect path — scanning, power-on restore of the remembered UUID,
  fail-to-connect rescan and disconnect auto-reconnect — so choosing the Mac
  bridge hands it the band's one central instead of fighting for it.
- **Reports its own status.** The Settings "On-iPhone collector" card and the
  Today live card show link state, live-frame age, restart/reconnect counts,
  sweep count, last sweep time, live-sample and history-row counts, mirroring
  the Mac bridge's `/api/status` fields (`live_frame_age_s`, `live_restarts`).
  "Restart collector" and "Sync history now" are manual overrides.

- **Stays awake while collecting.** iOS suspends `Task` loops when an app is
  backgrounded, so the collector disables the idle timer while it is active,
  takes the finite background execution time iOS offers, and re-arms/starts its
  loops on every foreground or CoreBluetooth state-restoration event. A small
  `Library/Application Support/Hume/collector.log` in the app container records
  connects, sweeps, re-arms and reconnects for diagnosis.

Everything is stored in the app's own `Application Support/Hume/hume-store.json`;
no network service is started and no data leaves the phone.

## Using it

1. Settings → Connection mode → **On iPhone** (or Auto, which starts the same
   collector and only falls back to the Mac bridge if no band is found).
2. Force-quit the vendor Hume app and stop the Mac bridge if it holds the band.
   One central per peripheral.
3. The app connects on its own; Today shows live HR and the collector line
   (`frame … · restarts … · sweeps …`).
4. Check Settings → On-iPhone collector for telemetry. "Streaming" means a
   connected link with a live frame younger than 10 s. Leave Hume in the
   foreground while collecting (the idle timer is disabled so the screen won't
   auto-lock); iOS freezes app timers in the background.

Pausing live on Today sets an explicit user pause that the watchdog respects;
resuming restarts `0x28` immediately.

## Resume after suspension (verified hardware burst, foreground unverified)

iOS freezes `Task`-based history sweeps while the app is suspended, leaving
`isSyncing` set forever and blocking live re-arms and future sweeps. On
`willEnterForeground`/`didBecomeActive`, `resumeCollector()` cancels the stalled
transfer, clears sync state and inbox, restarts the loops and re-arms `0x28`.
Cold launches do not deliver `willEnterForeground`, so the app also resumes on
`didBecomeActive`. On-device `collector.log` proves the connect/start-live/
sweep burst on every launch, and the stall (no `history done steps` past its
120s deadline) once iOS suspends the process.

## Stale-connection recovery (verified on hardware)

CoreBluetooth state restoration can hand back a peripheral stuck in
`.connecting` with no `didConnect`/`didFailToConnect` ever arriving — the phone
then looks connected to nothing while a Mac can still connect to the band fine.
The collector supervises this: after 20 s in `.connecting` it cancels the cached
connection, rescans, and auto-connects the best match with RSSI > -85 (no tap
needed). Restoration branches are logged (`link held; rediscovering` vs
`link down; reconnecting`), and service/characteristic discovery errors are
logged. A finite background-execution window is renewed on every BLE
notification so a history sweep is not frozen mid-transfer. These paths were
observed in `collector.log` on the developer's iPhone: `connect hung >20s;
canceling cached connection and rescanning` → `scan done: 1 Hume match(es)` →
`connect FE1A...` → `connected`.

## Tests

`cd ios/HumeCore && swift test` — 141 tests (129 baseline + 12 new).
`LiveStreamWatchdogTests.swift` (12 tests) covers the fresh-connection grace window,
re-arm throttling, off-wrist frames as link proof, no re-arm during a sweep or a
user pause, unconditional sweep resume, persistent-silence reconnect, one-shot
reconnect, missing frame timestamp, poll-interval scaling and the 30-minute
sweep cadence, and re-arming during a long history sweep.

## Limits

- **Foreground is required for uninterrupted real-time collection.** iOS
  suspends app timers in the background; BLE state restoration plus a finite
  background execution window keep the held link and resume the stream on app
  resume, but a 2 Hz stream can pause while suspended. The idle timer is
  disabled so an open Hume stays awake. The free-team sideload profile also
  expires about a week after the build; rebuild/relaunch refreshes it.
- The band's optical stream stops when the band is off-wrist or asleep; zero
  readings prove the link but are not stored as plausible samples.
- Live samples are stored every 5 s with a 2000-sample ring (about 2.8 h); the
  durable archive is the history records from the sweeps.
- Blood pressure remains the band's cuffless optical estimate, not a cuff
  measurement. Not medical advice.
