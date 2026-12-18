#!/usr/bin/env python3
"""HumeBridge — keep a J2208 Hume Band connected and serve it to the iPhone.

Runs on the Mac mini (BLE built in) or HermesPC (with a USB BLE dongle). It holds
the one and only BLE central, records live 0x28 readings and archives history,
and exposes:

  GET  /api/status         connection/battery/client/db summary (Bearer)
  GET  /api/live           latest live reading (Bearer)
  GET  /api/history        daily/sleep/recovery JSON for a date range (Bearer)
  GET  /api/records         raw history rows for the app archive (Bearer)
  WS   /ws                 live JSON stream (Bearer in Authorization header)

The iPhone app connects here when it is not in direct-BLE range. Only one central
can hold the band, so the app should use Remote mode when this service is running.

Environment/args:
  --address   band MAC/address; default: auto-scan for the J2208 service
  --db        SQLite path (default data/hume.db next to this file)
  --host/--port  bind address (default 127.0.0.1:8765; use 0.0.0.0 for LAN)
  --token     bearer token (required; the installer generates one)
  --history-sync  seconds between full history sweeps (default 1800)
  --types     history types to sync (default: hr temp_axil spo2_auto hrv steps total sleep)
"""
from __future__ import annotations

import argparse
import asyncio
import json
import os
import secrets
import sys
import time
from contextlib import asynccontextmanager
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from typing import Any

import uvicorn
from bleak import BleakClient, BleakScanner
from fastapi import Depends, FastAPI, Header, HTTPException, WebSocket, WebSocketDisconnect
from fastapi.responses import JSONResponse

HERE = Path(__file__).resolve().parent
PROJECT = HERE.parent
VENDOR = PROJECT / "vendor" / "j2208-band-tools" / "tools"
sys.path.insert(0, str(PROJECT))
sys.path.insert(0, str(VENDOR))

import hume.metrics as metrics  # noqa: E402
from j2208 import (  # noqa: E402
    CHAR_NOTIFY,
    MODE_CONTINUE,
    OP_GET_BATTERY,
    OP_MEASUREMENT_WITH_TYPE,
    SERVICE,
    decode,
    frame,
)
from j2208_daemon import POLL_TYPES, BandSession, Store  # noqa: E402

DEFAULT_TYPES = ["hr", "temp_axil", "spo2_auto", "hrv", "steps", "total", "sleep"]


def now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


class Bridge:
    def __init__(self, store: Store, token: str, types: list[str],
                 history_sync: float, live_idle: float = 6.0,
                 live_max_restarts: int = 5) -> None:
        self.store = store
        self.token = token
        self.types = types
        self.history_sync = history_sync
        self.live_idle = live_idle
        self.live_max_restarts = live_max_restarts
        self.clients: set[WebSocket] = set()
        self.stop = asyncio.Event()
        self.address: str | None = None
        self.battery: int | None = None
        # Show the last known charge level until the band reports a fresh one
        # (e.g. right after a restart, before the band is reacquired).
        try:
            row = store.db.execute(
                "SELECT pct FROM battery ORDER BY ts DESC LIMIT 1").fetchone()
            if row:
                self.battery = row[0]
        except Exception:
            pass
        self.last_live: dict[str, Any] | None = None
        self.last_error: str | None = None
        self.started = time.monotonic()
        self.state = "starting"
        self.live_restarts = 0
        self.last_frame_at: float | None = None  # monotonic; any 0x28 frame
        self.last_frame_iso: str | None = None

    def frame_age_s(self) -> float | None:
        if self.last_frame_at is None:
            return None
        return round(time.monotonic() - self.last_frame_at, 1)

    async def broadcast(self, payload: dict[str, Any]) -> None:
        if not self.clients:
            return
        data = json.dumps(payload, separators=(",", ":"))
        dead: list[WebSocket] = []
        for ws in list(self.clients):
            try:
                await ws.send_text(data)
            except Exception:
                dead.append(ws)
        for ws in dead:
            self.clients.discard(ws)

    async def broadcast_status(self, detail: str = "") -> None:
        await self.broadcast({
            "type": "status",
            "state": self.state,
            "address": self.address,
            "battery": self.battery,
            "clients": len(self.clients),
            "last_live": self.last_live,
            "last_error": self.last_error,
            "live_frame_age_s": self.frame_age_s(),
            "live_restarts": self.live_restarts,
            "detail": detail,
        })

    async def sync_all(self, session: BandSession) -> int:
        total = 0
        for htype in self.types:
            try:
                total += await session.sync_history(htype)
            except Exception as exc:
                self.last_error = f"{htype}: {type(exc).__name__}: {exc}"
                await self.broadcast({"type": "error", "where": htype, "message": self.last_error})
        return total

    async def run_session(self, client: BleakClient,
                          disconnected: asyncio.Event) -> None:
        """Hold one BLE connection: archive history and keep 0x28 live flowing.

        The firmware stops pushing the heart stream on its own (and history
        sweeps interrupt it), so a single start command is not enough. Watch
        for silence, re-arm the measurement, and reconnect if the band stays
        quiet or the link drops.
        """
        session = BandSession(client, self.store, self.stop)
        await session.setup()
        self.state = "connected"
        self.address = client.address
        self.live_restarts = 0
        self.last_frame_at = None
        self.last_frame_iso = None
        await self.broadcast_status("connected")
        print(f"HumeBridge: connected to {client.address}", flush=True)

        pct = await session.read_battery()
        if pct is not None:
            self.battery = pct
            self.store.battery(pct, "bridge")
        await self.broadcast_status(f"battery={pct}%")

        # Archive whatever the band has before going live.
        await self.sync_all(session)
        await self.broadcast_status("history archived; starting live")

        async def start_live() -> None:
            # Continuous heart stream: 0x28 type=2 start=1. Stop with start=0.
            await session.send(frame(OP_MEASUREMENT_WITH_TYPE, 2, 1))
            self.last_frame_at = time.monotonic()
            print("HumeBridge: live measurement armed", flush=True)

        async def stop_live() -> None:
            try:
                await session.send(frame(OP_MEASUREMENT_WITH_TYPE, 2, 0))
            except Exception:
                pass

        await start_live()
        measuring = True
        last_sync = time.monotonic()
        try:
            while not self.stop.is_set():
                # CoreBluetooth can drop the link without raising anything in
                # this loop; without this check we would report "connected"
                # forever while the inbox stays empty.
                if disconnected.is_set() or not client.is_connected:
                    self.last_error = "BLE link lost"
                    await self.broadcast_status(self.last_error)
                    break
                now = time.monotonic()
                if now - last_sync >= self.history_sync:
                    # Pause live during the sweep, then resume unconditionally.
                    if measuring:
                        await stop_live()
                        measuring = False
                    await self.sync_all(session)
                    last_sync = time.monotonic()
                    await start_live()
                    measuring = True
                    await self.broadcast_status("history sweep complete; live resumed")
                    continue

                try:
                    # Poll often enough to notice the stream going quiet.
                    poll = min(1.0, max(0.05, self.live_idle / 2))
                    data = await asyncio.wait_for(session.inbox.get(), timeout=poll)
                except asyncio.TimeoutError:
                    idle = now - (self.last_frame_at or now)
                    if idle >= self.live_idle:
                        if self.live_restarts >= self.live_max_restarts:
                            self.last_error = "live stream stalled; reconnecting"
                            await self.broadcast_status(self.last_error)
                            print("HumeBridge: live stream stalled; reconnecting", flush=True)
                            break
                        self.live_restarts += 1
                        print(f"HumeBridge: live idle {idle:.1f}s; "
                              f"re-arming measurement (#{self.live_restarts})", flush=True)
                        await start_live()
                        await self.broadcast_status("restarting live measurement")
                    continue
                if not data or data[0] != OP_MEASUREMENT_WITH_TYPE or len(data) < 10:
                    continue
                self.last_frame_at = time.monotonic()
                self.last_frame_iso = now_iso()
                self.live_restarts = 0
                rec = decode(data)
                if rec.get("hr"):
                    self.last_live = rec
                    self.store.live(rec)
                    await self.broadcast({
                        "type": "live",
                        "ts": rec.get("ts"),
                        "hr": rec.get("hr"),
                        "spo2": rec.get("spo2"),
                        "hrv": rec.get("hrv"),
                        "stress": rec.get("stress"),
                        "sys": rec.get("bp_sys"),
                        "dia": rec.get("bp_dia"),
                        "temp_c": rec.get("temp_c"),
                    })
        finally:
            if measuring and not disconnected.is_set():
                await stop_live()
            self.state = "disconnected"
            await self.broadcast_status("session ended")


async def find_band(timeout: float = 12.0) -> str | None:
    """Return the best-visible J2208 address, or a Hume-named device."""
    try:
        found = await BleakScanner.discover(timeout=timeout, return_adv=True)
    except Exception:
        return None
    candidates: list[tuple[int, str]] = []
    fallback: list[tuple[int, str]] = []
    all_devices: list[tuple[int, str, str]] = []
    for key, advs in found.items():
        # bleak 3.x on macOS maps address -> (BLEDevice, AdvertisementData, ...);
        # older versions map device -> AdvertisementData. Handle both.
        if isinstance(advs, (tuple, list)):
            adv = next((a for a in advs if hasattr(a, "service_uuids")), None)
            dev = next((d for d in advs if hasattr(d, "address")), None)
        else:
            adv, dev = advs, key
        if adv is None:
            continue
        address = getattr(dev, "address", None) or str(key)
        uuids = [u.lower() for u in (adv.service_uuids or [])]
        name = adv.local_name or getattr(dev, "name", None) or ""
        all_devices.append((adv.rssi or -999, address, name or address))
        if SERVICE in uuids:
            candidates.append((adv.rssi or -999, address))
        elif "hume" in name.lower() or "2301b" in name.lower() or "x3b" in name.lower():
            fallback.append((adv.rssi or -999, address))
    pool = candidates or fallback
    if not pool:
        nearest = ", ".join(
            f"{name} ({rssi} dBm)" for rssi, _, name in sorted(all_devices, reverse=True)[:5]
        )
        print(f"HumeBridge: no band matched; nearest: {nearest or 'nothing'}", flush=True)
        return None
    pool.sort(reverse=True)
    return pool[0][1]


async def collector(settings: argparse.Namespace, store: Store, bridge: Bridge) -> None:
    backoff = 5
    while not bridge.stop.is_set():
        try:
            address = settings.address or await find_band(timeout=settings.scan_seconds)
            if not address:
                bridge.state = "no-band"
                bridge.last_error = "no Hume band found"
                await bridge.broadcast_status("waiting for band")
                await asyncio.sleep(settings.scan_interval)
                continue
            bridge.state = "connecting"
            bridge.last_error = None
            await bridge.broadcast_status(f"connecting to {address}")
            disconnected = asyncio.Event()
            loop = asyncio.get_running_loop()

            def on_disconnect(_client=None):
                # bleak calls this from its own event/callback thread.
                loop.call_soon_threadsafe(disconnected.set)

            async with BleakClient(address, disconnected_callback=on_disconnect,
                                   timeout=settings.connect_timeout) as client:
                await bridge.run_session(client, disconnected)
            backoff = 5
        except asyncio.CancelledError:
            break
        except Exception as exc:
            bridge.last_error = f"{type(exc).__name__}: {exc}"
            bridge.state = "disconnected"
            await bridge.broadcast_status(bridge.last_error)
            try:
                await asyncio.wait_for(bridge.stop.wait(), timeout=backoff)
            except asyncio.TimeoutError:
                pass
            backoff = min(backoff * 2, 120)
    bridge.state = "stopped"


def verify_token(authorization: str | None = Header(default=None)) -> str:
    expected = f"Bearer {BRIDGE.token}"
    if not authorization or not secrets.compare_digest(authorization, expected):
        raise HTTPException(status_code=401, detail="unauthorized")
    return authorization


def ws_token(websocket: WebSocket) -> bool:
    authorization = websocket.headers.get("authorization", "")
    return secrets.compare_digest(authorization, f"Bearer {BRIDGE.token}")


BRIDGE: Bridge


@asynccontextmanager
async def lifespan(app: FastAPI):
    task = asyncio.create_task(collector(ARGS, BRIDGE.store, BRIDGE))
    yield
    BRIDGE.stop.set()
    task.cancel()
    try:
        await task
    except asyncio.CancelledError:
        pass


app = FastAPI(title="HumeBridge", lifespan=lifespan)


@app.get("/api/health")
async def health():
    return {"ok": True, "service": "hume-bridge"}


@app.get("/api/status")
async def status(_=Depends(verify_token)):
    return {
        "state": BRIDGE.state,
        "address": BRIDGE.address,
        "battery": BRIDGE.battery,
        "clients": len(BRIDGE.clients),
        "last_live": BRIDGE.last_live,
        "last_error": BRIDGE.last_error,
        "uptime_s": round(time.monotonic() - BRIDGE.started, 1),
        "types": BRIDGE.types,
        "live_frame_age_s": BRIDGE.frame_age_s(),
        "live_restarts": BRIDGE.live_restarts,
    }


@app.get("/api/live")
async def live(_=Depends(verify_token)):
    return {"live": BRIDGE.last_live}


@app.get("/api/history")
async def history(days: int = 7, end: str | None = None, _=Depends(verify_token)):
    end_d = end or datetime.now().date().isoformat()
    try:
        days_data = metrics.daily_series(BRIDGE.store.db, days=max(1, min(days, 90)), end=end_d)
        nights = metrics.sleep_nights(BRIDGE.store.db)[-max(1, min(days, 14)):]
        rec = metrics.recovery(BRIDGE.store.db, end_d)
        return {
            "end": end_d,
            "days": days_data,
            "nights": nights,
            "recovery": rec,
            "bp_latest": metrics.bp_latest(BRIDGE.store.db),
        }
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"{type(exc).__name__}: {exc}")


@app.get("/api/records")
async def records(days: int = 7, end: str | None = None, _=Depends(verify_token)):
    end_d = end or datetime.now().date().isoformat()
    start = (date.fromisoformat(end_d) - timedelta(days=max(1, min(days, 90)) - 1)).isoformat()
    try:
        rows = BRIDGE.store.db.execute(
            "SELECT type, device_time, payload FROM history "
            "WHERE substr(device_time, 1, 10) >= ? ORDER BY device_time ASC",
            (start,),
        ).fetchall()
        out = []
        for htype, device_time, payload in rows:
            try:
                parsed = json.loads(payload) if isinstance(payload, str) else payload
            except Exception:
                parsed = {}
            out.append({"type": htype, "device_time": device_time, "payload": parsed})
        return {"end": end_d, "records": out}
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"{type(exc).__name__}: {exc}")


@app.websocket("/ws")
async def websocket(websocket: WebSocket):
    if not ws_token(websocket):
        await websocket.close(code=1008, reason="unauthorized")
        return
    await websocket.accept()
    BRIDGE.clients.add(websocket)
    await BRIDGE.broadcast_status("client connected")
    try:
        # Send an immediate snapshot, then keep receiving (and ignoring) pings/texts.
        await websocket.send_text(json.dumps({
            "type": "status",
            "state": BRIDGE.state,
            "address": BRIDGE.address,
            "battery": BRIDGE.battery,
            "clients": len(BRIDGE.clients),
            "last_live": BRIDGE.last_live,
            "last_error": BRIDGE.last_error,
            "live_frame_age_s": BRIDGE.frame_age_s(),
            "live_restarts": BRIDGE.live_restarts,
        }))
        while True:
            msg = await websocket.receive_text()
            if msg == "ping":
                await websocket.send_text(json.dumps({"type": "pong"}))
    except WebSocketDisconnect:
        pass
    except Exception:
        pass
    finally:
        BRIDGE.clients.discard(websocket)
        await BRIDGE.broadcast_status("client disconnected")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--address", default=os.environ.get("HUME_BRIDGE_ADDRESS"))
    parser.add_argument("--db", default=os.environ.get("HUME_BRIDGE_DB", str(PROJECT / "data" / "hume.db")))
    parser.add_argument("--host", default=os.environ.get("HUME_BRIDGE_HOST", "127.0.0.1"))
    parser.add_argument("--port", type=int, default=int(os.environ.get("HUME_BRIDGE_PORT", "8765")))
    parser.add_argument("--token", default=os.environ.get("HUME_BRIDGE_TOKEN"))
    parser.add_argument("--history-sync", type=float, default=float(os.environ.get("HUME_BRIDGE_HISTORY_SYNC", "1800")))
    parser.add_argument("--types", nargs="+", default=DEFAULT_TYPES)
    parser.add_argument("--scan-seconds", type=float, default=12.0)
    parser.add_argument("--scan-interval", type=float, default=30.0)
    parser.add_argument("--connect-timeout", type=float, default=20.0)
    parser.add_argument("--live-idle", type=float,
                        default=float(os.environ.get("HUME_BRIDGE_LIVE_IDLE", "6")),
                        help="seconds of 0x28 silence before re-arming live measurement")
    parser.add_argument("--live-max-restarts", type=int,
                        default=int(os.environ.get("HUME_BRIDGE_LIVE_RESTARTS", "5")),
                        help="consecutive failed re-arms before reconnecting")
    args = parser.parse_args()
    if not args.token:
        print("HumeBridge: --token or HUME_BRIDGE_TOKEN is required", file=sys.stderr)
        return 2
    global BRIDGE, ARGS
    ARGS = args
    store = Store(Path(args.db))
    BRIDGE = Bridge(store, args.token, args.types, args.history_sync,
                    live_idle=args.live_idle,
                    live_max_restarts=args.live_max_restarts)
    print(f"HumeBridge on {args.host}:{args.port} db={args.db} types={args.types}", flush=True)
    uvicorn.run(app, host=args.host, port=args.port, log_level="info")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
