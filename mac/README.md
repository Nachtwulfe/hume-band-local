# Hume Band — optional collector (macOS/Linux)

This folder is the optional collector side of the project. The iPhone app can read the band directly (Direct BLE) without it. The collector bridge reads the band over BLE, stores data in SQLite, and serves a dashboard/WebSocket; the app's **Collector** mode connects with a URL + bearer token. Use this if you want the data on a computer, a dashboard, or history served from there.

## Requirements / one central

- A computer with Bluetooth: macOS has one built in; Linux needs BlueZ and a USB BLE dongle if it has no adapter. Python 3.12 is recommended.
- A Hume Band (J2208 / 2301B / X3B / "Hume Band V2").
- **One central only.** Force-quit the vendor Hume app (and turn off its Bluetooth) before using the bridge. Don't run the bridge and the iPhone app's Direct BLE at the same time — the band can be held by only one central. The app's Today screen warns about this too.
- The bridge reads HR/HRV/SpO2/skin temperature/sleep/steps and the band's cuffless blood-pressure estimate. The detailed sleep analysis (duration, awakenings, REM/stage breakdown) is computed in the iPhone app's `HumeCore` layer from the stored stage blocks, not by the collector's Python metrics; see [`docs/SLEEP.md`](../docs/SLEEP.md). Blood pressure is an optical estimate, not a cuff measurement, and is not medical advice. Firmware limits: raw PPG returns zeros on V2 firmware; the live channel is ~2 Hz; the band itself keeps ~4–5 days of history.

## Quick setup (macOS)

1. Copy this folder to the Mac (e.g. `~/hume-local`).
2. **Option A (easy):** run `./install-bridge.sh`. It creates `.venv-bridge`, installs `bridge-requirements.txt`, generates a token at `~/.hume-bridge-token` (chmod 600), writes a launchd agent (`com.hume.local-bridge` by default; override with `HUME_BRIDGE_LABEL=...`), starts it, and configures Tailscale Serve HTTPS on 8443 → 127.0.0.1:8765. It prints the collector URL and token file. Keep the token private.
3. **Option B (manual):**
   ```bash
   python3 -m venv .venv-bridge
   .venv-bridge/bin/pip install -r bridge-requirements.txt
   export HUME_BRIDGE_TOKEN="$(cat ~/.hume-bridge-token)"   # or generate one
   .venv-bridge/bin/python hume/bridge.py --host 127.0.0.1 --port 8765 --db data/hume.db
   ```
   The bridge binds loopback. The phone needs an HTTPS URL to reach it. With Tailscale:
   ```bash
   tailscale serve --bg --https=8443 8765
   ```
   then use the resulting `https://...:8443` URL in the app. Without Tailscale, use another trusted HTTPS reverse tunnel; don't expose the bridge plainly.
4. Dashboard: `.venv-bridge/bin/python humectl serve` (dashboard on `:8341` by default). The bridge's API/WebSocket is on `:8765` (or `:8443` through Tailscale).
5. In Hume: **Settings → Collector**, enter the URL and token, and connect. The app can fetch history from the bridge.

The `install-bridge.sh` script is macOS launchd-specific. On Linux, run the bridge manually or under systemd; use a USB dongle/BlueZ. The app's collector URL/token are separate from the bridge token file; generate/rotate the token with the installer or your own secret store.

## Live stream watchdog

The V2 firmware stops pushing the 0x28 heart stream on its own, and history sweeps interrupt it. The bridge watches for quiet: after `--live-idle` seconds (default 6, env `HUME_BRIDGE_LIVE_IDLE`) without a frame it re-sends the start command, resumes live after every history sweep, and reconnects the BLE link if the band stays silent after `--live-max-restarts` attempts (default 5, env `HUME_BRIDGE_LIVE_RESTARTS`) or if CoreBluetooth reports a disconnect. `/api/status` exposes `live_frame_age_s` and `live_restarts` for diagnosis; the bridge logs each re-arm to `~/.hume-bridge/bridge.out.log`. Zero-HR frames (off-wrist/warm-up) are still not stored as readings. Status messages (REST, WebSocket snapshot and broadcasts) also carry `battery`; on startup it is seeded from the last stored battery reading so the phone can show a charge level before the band is reacquired.

## Remote access / keeping it up

The bridge is a LaunchAgent (`com.hume.local-bridge` by default). It starts when you log in; the script runs it under `caffeinate -i -s`, which prevents idle sleep while the agent is running. The Mac must be awake and logged in for the collector to be reachable. If the Mac reboots or you log out, the agent starts at the next login; for always-on access enable auto-login, or install the bridge as a boot LaunchDaemon (or use a process that keeps the Mac awake/logged in). The Tailscale Serve route on 8443 → 127.0.0.1:8765 must remain configured; check `tailscale serve status`. The app now saves the collector URL/token/mode and auto-connects in Collector mode; use the Tailscale HTTPS URL, not the LAN IP, when away. The band must be held by the bridge (one central); if the bridge loses the band, it shows `no-band` and the app's collector status reflects it.

## Web Bluetooth route (Android)

`hume/static/band.html` can read the band directly in Chrome on Android with no server; it stores data in the phone's IndexedDB and streams live HR. iOS Safari/Chrome do not expose Web Bluetooth, so this route is Android-only; the iPhone app (Direct or Collector) is the iPhone route.

## humectl / data

Run the CLI with the venv, e.g. `.venv-bridge/bin/python humectl ...`:

- `scan` — find the band's MAC (force-close the vendor app/phone Bluetooth first).
- `collect <MAC>` — history mode, low drain; `collect <MAC> --mode live` — live streaming.
- `auto <MAC> --set hr --interval 5` — raise the band's own logging resolution (e.g. HR every 5 min instead of 10); costs battery.
- `report` — text report from the DB.
- `serve` — dashboard on `:8341`.
- `seed-demo` — synthetic data (clearly labelled) for pipeline tests; not real health data.

The bridge keeps running for live data; the CLI can collect/archive. The database is `data/hume.db` (health data — keep it private and back it up). The band itself keeps ~4–5 days; the collector can archive more if it runs.

## Verification / limits

- `tests/test_protocol.py`: 34/34 pass — framing, checksums, BCD timestamps, every record layout (HR/HRV/SpO2/temp/totals/sleep), °C/°F rollups, fresh in-progress steps, tuple/Row DB compatibility, and the metrics layer, all against synthetic frames built to the documented protocol.
- `tests/test_live_watchdog.py`: 10/10 pass — collector re-arms the live stream on silence, resumes it after history sweeps, and handles a silent BLE disconnect (fake band, no hardware).
- Pipeline verified end-to-end with `humectl seed-demo` (synthetic data, clearly labelled): DB → metrics → report → HTTP API → dashboard.
- The protocol was verified against a real Hume Band V2 by the upstream author; the bridge/app have been used with real hardware (live HR, etc.). Firmware differences are possible on V1/2.0. Raw PPG returns zeros on V2; live is ~2 Hz; band history is ~4–5 days.
- Blood pressure is the band's cuffless optical estimate, not a cuff measurement; the docs note it has not been confirmed against a cuff. It is not medical advice. The iOS app offers optional cuff-based offset calibration and median smoothing for its own display; the collector serves the band's raw BP bytes unchanged. The recovery heuristic is transparent weights, not clinical. Wire temperature values are Celsius (`temp_c` / `temp_mean_c`); `temp_mean_f` and the Web Bluetooth page display °F.

## Security / privacy / legal

- The bearer token grants access to the collector. Keep it private (`chmod 600`, rotate if exposed). The bridge binds loopback; use Tailscale/another HTTPS tunnel for the phone; don't expose it plainly. The dashboard/LAN exposure needs its own protection. The DB contains health data; use filesystem permissions/backups appropriately.
- The radio link is open/unencrypted by design; reading your own device for interoperability is permitted in many jurisdictions (EU Software Directive Art. 6, US 17 U.S.C. §1201(f), AU Copyright Act s47D). Nothing here circumvents protection. The vendor's ToS may still object; that's a contract question. Not legal advice.
- Upstream: [brendangooden/j2208-band-tools](https://github.com/brendangooden/j2208-band-tools) (MIT, Copyright (c) 2026 Brendan Gooden), vendored unchanged. This stack is MIT; see the top-level `LICENSE`.