# Hume Band — Local

A local, no-subscription, no-cloud way to read a Hume Band on an iPhone, with an optional Mac/Linux collector bridge. The app is itself a real-time collector: it holds the band's BLE connection, keeps the live stream alive and archives history on the phone (HR, HRV, SpO2, skin temperature, sleep stages, steps/daily totals, and the band's cuffless blood-pressure estimate). It computes a detailed sleep analysis (duration, awakenings, REM/deep/light), HRV baselines, and a transparent recovery score. The optional bridge is only needed if you want to serve live data/history from a computer you own.

The Hume Band protocol was reverse engineered and documented in [brendangooden/j2208-band-tools](https://github.com/brendangooden/j2208-band-tools) (MIT); that client is vendored unchanged under `mac/vendor/j2208-band-tools/`. The rest is the local value layer. Verified against a real Hume Band V2 (J2208 / 2301B / X3B). This is not medical advice; blood pressure is the band's cuffless optical estimate, not a cuff measurement.

## What you need

- An iPhone running iOS 18 or newer (the repo builds with an iOS 18 deployment target; it was built/tested on iOS 27.2). Bluetooth on.
- Your own Hume Band (J2208 / 2301B / X3B / "Hume Band V2"). The app does not include a band; this repo will not make a band appear.
- Optional: a Mac or Linux computer with Bluetooth for the separate bridge. The iPhone app is a complete standalone collector (On iPhone mode) without a computer.
- The band can be connected to only one central at a time. Force-quit the vendor Hume app (and turn off its Bluetooth) before using the app, and don't run the Mac bridge and the on-iPhone collector at the same time.

## What's new in 1.2 (build 3): the collector runs on the iPhone

The old "Direct BLE" mode connected once, started the `0x28` stream once and ran a single history sweep; the real collector lived on the Mac. **Settings → On iPhone** (the same saved mode, renamed) is now the collector:

- Auto-connects on launch (and via CoreBluetooth state restoration), holding the band's one BLE central in real time.
- A `LiveStreamWatchdog` keeps the ~2 Hz stream alive: re-arms `0x28` after 6 s of silence, resumes after every history sweep (and slowly during one), and reconnects when repeated re-arms fail. Last-frame time is tracked separately from stored samples, so off-wrist zeros don't cause restarts.
- Full history sweeps every 30 minutes while connected, so the phone's archive outlives the band's ~4-5 day retention.
- Collector telemetry in Settings and on Today (frame age, restarts, reconnects, sweeps, sample/row counts), matching the Mac bridge's `/api/status`.
- All auto-connect paths are gated on the mode flag, so selecting the Mac Collector hands it the band cleanly. The idle timer is disabled while collecting, a finite background execution window is requested on backgrounding, and the loops/stream are re-armed on every foreground or CoreBluetooth state-restoration event. An on-device `collector.log` records connects, sweeps, re-arms and reconnects.

No Mac, Tailscale, URL or token is needed for this mode. Leave Hume in the foreground for uninterrupted real-time data (iOS suspends app timers in the background). 12 new unit tests (141 total); see [docs/ON_IPHONE_COLLECTOR.md](docs/ON_IPHONE_COLLECTOR.md).

## What's new in 1.1 (build 2)

The Sleep tab now answers the questions the old stage list didn't:

- **How much sleep:** asleep duration, time in bed, efficiency, and a bar comparing the night to a 7h target; estimated fell-asleep/woke-up times and the band's recorded window.
- **How often awake:** number of awakenings (wake-after-sleep-onset bouts), long awakenings (≥5 min), WASO minutes, longest awake bout and longest unbroken sleep stretch.
- **REM & stages:** REM minutes, share of sleep, REM periods and time to first REM, plus deep/light/REM/awake bars, a hypnogram, typical-night averages over the last 14 nights and the per-night asleep trend.
- **Accuracy:** the analysis rebuilds a chronological per-minute timeline from the `0x53` stage blocks and removes overlapping duplicate minutes that repeated syncs return (previously summed into inflated totals). The removed count is displayed.

New `SleepAnalytics` in HumeCore with 15 unit tests (129 total); see [docs/SLEEP.md](docs/SLEEP.md) for definitions, derivation and caveats. Version/build were bumped to 1.1 / 2 and the build was installed on the developer's iPhone; the profile was refreshed at the time. Recovery, Today and Insights are unchanged and still use the original summed `SleepNight` totals.

## Get the app onto a friend's iPhone

This repository is source. A device build is signed with a free development profile for one iPhone only (the developer's), expiring about a week after it is built (the installed 1.2 / build 3 profile expires 2027-01-07 02:31 UTC), so it cannot be installed on another phone as-is. Choose one:

1. **Friend builds it on their own iPhone** (cheapest; a free Apple ID is enough for their own device). They need a Mac with Xcode 26.x (or a cloud macOS build) and their own Apple ID. Open `ios/Hume.xcodeproj`, select the Hume target, enable automatic signing, choose their team, change the bundle identifier to a unique one (e.g. `com.theirname.hume`), connect/trust their iPhone, and build/run. Free profiles may expire in about a week; rebuild/reinstall when prompted. A paid Apple Developer Program ($99/year) gives longer profiles and TestFlight/Ad Hoc. See `docs/DISTRIBUTING.md`, Option A.
2. **One-step install via TestFlight/Ad Hoc** (requires a paid Apple Developer Program). The account holder archives/uploads the app, adds the friend as a tester (TestFlight) or registers their device UDID (Ad Hoc), and shares a link/.ipa. The friend installs without a Mac. See `docs/DISTRIBUTING.md`, Option B. The repo does not include signing credentials; this is done by the account holder.
3. **Free account only:** the current profile can't be installed on the friend's phone. The friend can use Option 1 on their own device, or a sideloading tool (AltStore/Sideloadly) with their own Apple ID to sign a build for their own device; that requires a computer, re-signs about every 7 days, and isn't a public distribution channel. TestFlight/Ad Hoc need a paid account.

If you're sharing with a friend, send them this link and tell them to read this file and, if they're building, `docs/DISTRIBUTING.md`. If you provide a TestFlight/Ad Hoc link, that's their install path; the repo is the source/duplicatable copy.

**The friend needs their own compatible Hume Band.** The app doesn't bundle a band, and it can't use someone else's band remotely (unless they run their own collector; the collector is optional).

## Quick start (On iPhone collector, no computer)

1. Open Hume, charge/put the band on, turn on Bluetooth, and make sure the vendor Hume app is closed/its Bluetooth off and the Mac bridge is not holding the band.
2. Settings → Connection mode → **On iPhone** (or **Auto**). The app auto-connects to the remembered band on launch; if there is no remembered band, it scans. Tap **Scan for band** or the connect card to look again.
3. Wait for **Connected**/live HR. Wear the band; it may take a moment for a reading. The collector keeps the ~2 Hz stream alive, re-arming it when the firmware goes quiet, and syncs history every 30 minutes.
4. Data appears on Today/Insights/Sleep/History and is archived on the phone. Settings → On-iPhone collector shows live-frame age, restarts, sweeps and stored counts; **Restart collector** and **Sync history now** are manual overrides. No account/cloud/Tailscale.
5. If it doesn't connect, see [Troubleshooting](#troubleshooting). The usual causes are another central holding the band (vendor app/Mac bridge), Bluetooth/range, or a stale saved band (tap **Forget saved band** and scan again).

## Optional: Mac/Linux collector

If you want live data/history served from a computer (or the Android Web Bluetooth route), run the separate collector in `mac/`. It reads the band over BLE, stores everything in local SQLite, and exposes a dashboard/WebSocket. The iPhone app's **Collector** mode connects to it with a URL + bearer token. This is entirely optional: **On iPhone** mode is the collector itself and needs no computer. Selecting Collector mode releases the phone's BLE central so the bridge can hold the band. See [mac/README.md](mac/README.md) for setup.

The repo ships with the app's collector URL empty; enter your own bridge URL/token in the app's Settings → Collector. The app saves the URL/token/mode on the device and auto-connects in Collector mode when it launches, so you don't have to re-enter them each time. Use the Tailscale HTTPS URL (not the LAN IP) when away, and keep Tailscale on both devices and the Mac awake/logged in. Don't use someone else's collector/token with your data; run your own or use On iPhone.

## Build from source (for the friend or the developer)

Requirements: Xcode 26.x (the project uses Swift 6.2 tools; tested with Xcode 26.3) and macOS; the app target is iOS 18+ (the package supports iOS 17). A Mac with Xcode is the simplest; a cloud macOS build also works. You need an Apple ID and a team (free is enough to build/run on your own device; paid for longer profiles/TestFlight/Ad Hoc).

1. Download/clone the repo.
2. Open `ios/Hume.xcodeproj` in Xcode.
3. Select the **Hume** target → **Signing & Capabilities** → enable **Automatically manage signing** → choose your team. Change the **Bundle Identifier** to a unique one (e.g. `com.yourname.hume`); the repo's default (`com.elrik.hume`) and team belong to the original account.
4. Connect your iPhone, trust the developer certificate/device, select the device, and press Run. (Or use the script below.)
5. CLI build:
   ```
   bash ios/scripts/build-ios.sh
   ```
   The script builds the Hume scheme to `/tmp/hume-build` by default. For a device build, set `DESTINATION='platform=iOS,id=YOUR_UDID'`, `DEVELOPMENT_TEAM=YOUR_TEAM_ID`, and `PRODUCT_BUNDLE_IDENTIFIER=com.yourname.hume`; for a generic build, leave the destination as `generic/platform=iOS`. See the script for details. The script does not sign for distribution; use Xcode/archive/export for TestFlight/Ad Hoc.

Tests: `swift test` inside `ios/HumeCore` (141 HumeCore unit tests, including 12 for the live-stream watchdog and sweep cadence), and the protocol tests in `mac/tests/test_protocol.py` (see `mac/README.md` for the venv/deps). The protocol suite is 34/34; the HumeCore tests cover decoders/metrics, cuff calibration, °F conversion, in-progress step totals, sleep block times and the new sleep analytics (15 tests).

## Project layout

- `ios/` — Xcode project, app target (`Hume/`), and the `HumeCore` Swift package (models, decoders, history/metrics, tests). The app target uses the local package.
- `mac/` — optional collector: `hume/bridge.py`, `metrics.py`, `dashboard.py`, `static/`, `humectl`, `install-bridge.sh`, requirements, tests, and the vendored `j2208-band-tools` (MIT).
- `docs/DISTRIBUTING.md` — install/sign/distribution options, including the free/paid account limits and TestFlight/Ad Hoc.
- `docs/SLEEP.md` — what the Sleep tab computes, how the per-minute timeline is built, definitions and caveats.
- `docs/ON_IPHONE_COLLECTOR.md` — how the app's on-iPhone collector holds the band, keeps live streaming, archives history, and what its status fields mean.
- `mac/README.md` — separate collector setup/use/verification/legal.

## Verification and limits

- `mac/tests/test_protocol.py`: 31/31 pass — framing/checksums/BCD timestamps/record layouts/metrics on synthetic frames.
- HumeCore unit tests: decoders, history accumulation/metrics, demo feed, and the live-stream watchdog / sweep cadence (12 tests with compressed timers).
- The on-iPhone collector auto-connects on launch, re-arms `0x28` on silence, resumes it after every sweep, sweeps history every 30 minutes, and exposes frame age/restart/sweep counts in the app (see `docs/ON_IPHONE_COLLECTOR.md`).
- End-to-end pipeline verified with synthetic `humectl seed-demo` (DB → metrics → report → HTTP API → dashboard).
- The protocol was verified against a real Hume Band V2 by the upstream author; the bridge/app have been used with real hardware (live HR, etc.). Firmware differences are possible (V1/2.0, raw PPG zeros on V2, live ~2 Hz, band history ~4–5 days).
- Blood pressure is the band's cuffless optical estimate, not a cuff measurement; the docs note it has not been confirmed against a cuff. The iOS app can smooth single-frame noise (median of recent readings) and apply fixed offsets from a cuff reading entered in Settings → Blood pressure calibration; this aligns the displayed estimate to your own cuff but cannot make the sensor more accurate, and raw stored data/CSV/collector archive remain untouched. It is not medical advice. Temperature is displayed in °F in the app and Web Bluetooth page (wire values stay Celsius).
- The recovery score is a transparent heuristic, not clinical.
- History is limited by what the band/collector has stored (the band itself keeps ~4–5 days); the on-iPhone collector and the optional Mac bridge archive more when they run.
- Steps for the current day are shown on Today and in History/Insights. The band's cumulative daily total (0x51) can be stale while the day is in progress, so the app and collector use the larger of that total and the sum of the detailed 0x52 step records (they match exactly on completed days).
- Battery level appears in the Today header, the metrics grid, Settings, and the collector dashboard. The collector keeps the last known reading across restarts; the app persists it locally and prompts to charge at ≤25% (alert at ≤15%).
- The Sleep tab answers **how much sleep**, **how often awake**, and **REM/deep/light** for each night: asleep duration, time in bed and efficiency with a 7h comparison, estimated fell-asleep/woke-up and recorded window, awake-bout count (WASO), long awakenings, longest unbroken sleep, REM minutes/share/periods/latency, stage bars, hypnogram, typical-night averages and a per-night asleep trend. It rebuilds a chronological per-minute timeline from the band's `0x53` blocks and de-duplicates the overlapping copies that repeated syncs return (the removed minutes are shown on the card), which otherwise inflate sleep totals. See [docs/SLEEP.md](docs/SLEEP.md) for every definition, derivation and caveat. Recovery/Today/Insights still use the original summed `SleepNight` totals; the Sleep tab uses the de-duplicated timeline. Empty state reports how many history records are stored and how to pull more.

## Privacy, security, legal

- Data is stored locally (phone app container; Mac SQLite/dashboard). There is no cloud/subscription by default. The app's direct mode is phone-local; the collector is self-hosted. The repo excludes the database/tokens/build artifacts; don't commit the bridge token, `data/hume.db`, `.p8`/profiles, or personal data.
- Keep the bridge bearer token private; it grants access to the collector. Generate it with the installer (`~/.hume-bridge-token` or `HUME_BRIDGE_TOKEN_FILE`), chmod 600, and rotate it if exposed. The bridge binds loopback; use Tailscale/another HTTPS tunnel for the phone; don't expose it plainly. The dashboard/LAN exposure needs its own protection.
- The app/bridge are for reading your own device for interoperability; the radio link is open/unencrypted by design. The vendor's ToS may still object; that's a contract question. Nothing here circumvents protection. See `mac/README.md` for the legal note (EU Software Directive Art. 6, US 17 U.S.C. §1201(f), AU Copyright Act s47D, etc.) — not legal advice.
- Not medical advice; consult a professional for health decisions.

## Troubleshooting

- **Band not found / scan shows no Hume:** Bluetooth on; band charged/in range; vendor Hume app force-closed and its Bluetooth off; no other central holding the band (stop the Mac bridge or use On iPhone, not both); toggle Bluetooth/restart the app and the band; tap **Forget saved band** and scan again. Keep the band within a few feet. On iPhone mode auto-connects to the remembered band on launch, so "Scan for band" is only needed for a new/changed band.
- **Live stream stops when the app is backgrounded:** the collector holds the BLE link via CoreBluetooth state restoration but iOS suspends its timer loops; leave Hume in the foreground (the idle timer is disabled while collecting) and it resumes/re-arms automatically on return. Settings → On-iPhone collector shows the live-frame age and restart count; `Library/Application Support/Hume/collector.log` in the app container has the event log.
- **Connected but live values go stale:** the collector re-arms the `0x28` stream after 6 s of silence, during long sweeps (20 s) and after every history sweep; check Settings → On-iPhone collector for **Live frame** age and **Restarts**, and tap **Restart collector** if the age keeps growing. A paused stream (Today → Pause live) is explicit and won't be re-armed by the watchdog. Off-wrist zeros prove the link but are not stored as readings.
- **"Connecting…" forever:** another central is likely holding the band (vendor app or the Mac collector). Quit/stop the other central, tap **Forget saved band**, and scan again. If using the collector, check the bridge status/logs; the bridge must be running and reachable.
- **Collector "Connection lost / bad response":** wrong/expired bearer token, URL typo/trailing whitespace, Tailscale/down bridge, or the app/bridge token mismatch. Re-enter the token (the app trims whitespace), check the bridge is running and the URL is the `https://...:8443` endpoint from the installer, and check the bridge logs for 401/403. A bridge restart can recover a stale link; the app should reconnect.
- **Collector won't connect outside the house:** the app now saves the collector URL/token/mode and auto-connects in Collector mode. Check the URL is the Tailscale HTTPS URL (`https://camarons-mac-mini.taild40ed4.ts.net:8443`), not the LAN IP; Tailscale is connected on both the iPhone and Mac; the Mac is awake/logged in and the bridge is running; the token is current. Force-quit/reopen, select Collector, tap Connect, then test with Wi-Fi off/cellular. If the Mac rebooted or you logged out, the LaunchAgent collector starts at login; enable auto-login or use a boot LaunchDaemon. If it connects but has no live values, the band may be off-wrist/not advertising; wear it/check the bridge status.
- **Collector connected but no live values for a while:** the collector now re-arms the band's 0x28 heart stream whenever it goes quiet, resumes it after each history sweep, and reconnects if the BLE link drops silently; check `/api/status` for `live_frame_age_s` and `live_restarts`. If it still stalls, restart the bridge (e.g. `launchctl kickstart -k gui/$(id -u)/com.elrik.hume-bridge`) and let the app reconnect. Wear the band/touch it if it may be off-wrist/asleep.
- **"The collector isn't holding the band" / `no-band`:** another central has the band's one BLE connection (vendor Hume app, or the iPhone app in Direct mode). Older app builds auto-connected to the remembered band on Bluetooth power-on and auto-reconnected after a disconnect even in Collector mode, stealing it from the bridge; the app now skips both in Collector mode and clears the warning once the collector reconnects. Force-quit the vendor app, keep Hume in Collector mode, and check `/api/status` for `state` and `live_frame_age_s`.
- **App crashes:** force-quit/reopen; rebuild from the latest source; check the console/log. The repo includes fixes for the collector WebSocket scheme, token/URL trimming, and the BLE connect path.
- **Free profile expires / app stops opening:** rebuild/reinstall with Xcode (your team/device) or use a paid account/TestFlight/Ad Hoc for a longer-lived install. Every rebuild with `-allowProvisioningUpdates` refreshes the device-only profile for about another week; the current installed profile expires 2027-01-07 02:31 UTC. If a freshly installed app is refused with "profile has not been explicitly trusted by the user", unlock the iPhone (iOS validates the trust gate while locked) and launch again; if it persists, Settings → General → VPN & Device Management → Trust the developer profile.
- **Older iPhone than iOS 18:** the repo's deployment target is iOS 18; lower it in Xcode (Debug/Release) and rebuild if you need to support an older OS, then test. The app may use newer APIs/behaviors; check.

## License

MIT for this repository (the app/stack). The vendored `j2208-band-tools` is MIT (Copyright (c) 2026 Brendan Gooden); its LICENSE/PROTOCOL/README are included under `mac/vendor/j2208-band-tools/`. The repo's `LICENSE` is MIT; if you prefer a different license for your own code, change it before sharing.