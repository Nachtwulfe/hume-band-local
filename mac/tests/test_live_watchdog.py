#!/usr/bin/env python3
"""Regression test for the collector's live-stream watchdog.

No hardware needed. Simulates a band that stops pushing 0x28 frames unless
the start command is re-sent (which is what the V2 firmware does), plus a
history sweep that interrupts the stream.

Run: .venv-bridge/bin/python tests/test_live_watchdog.py
"""
import asyncio
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent.parent))
sys.path.insert(0, str(Path(__file__).parent.parent / "vendor" / "j2208-band-tools" / "tools"))

import hume.bridge as B

PASS = 0
FAIL = 0


def check(name, cond, detail=""):
    global PASS, FAIL
    if cond:
        PASS += 1
        print(f"  ok  {name}")
    else:
        FAIL += 1
        print(f"  FAIL {name} {detail}")


class FakeStore:
    def __init__(self):
        self.live_rows = []

    def battery(self, *a):
        pass

    def live(self, rec):
        self.live_rows.append(rec)
        return 1


START = ("start",)
STOP = ("stop",)


class FakeSession:
    """A band that emits a short burst after each start, then goes silent."""

    def __init__(self, client, store, stop):
        self.client = client
        self.store = store
        self.stop = stop
        self.inbox = asyncio.Queue()
        self.commands = []

    async def setup(self):
        pass

    async def read_battery(self):
        return 90

    async def sync_history(self, htype):
        self.commands.append(("sync", htype))
        return 0

    async def send(self, packet):
        self.commands.append(packet)
        if packet == START:
            # Two frames then silence, like the firmware's short bursts.
            for _ in range(2):
                self.inbox.put_nowait(bytes([0x28, 2, 80, 0, 0, 0, 0, 0, 0, 0] + [0] * 6))


class FakeClient:
    address = "FAKE-BAND"
    is_connected = True


def fake_frame(op, mtype, start):
    return START if start else STOP


async def run_case(disconnect=False):
    store = FakeStore()
    bridge = B.Bridge(store, "t", ["hr"], history_sync=0.3,
                      live_idle=0.05, live_max_restarts=3)
    session_box = {}
    real_session, real_frame, real_decode = B.BandSession, B.frame, B.decode

    def make_session(client, store, stop):
        session_box["session"] = FakeSession(client, store, stop)
        return session_box["session"]

    B.BandSession = make_session
    B.frame = fake_frame
    B.decode = lambda data: {"ts": "now", "hr": data[2], "spo2": 0, "hrv": 0,
                             "stress": 0, "bp_sys": 0, "bp_dia": 0, "temp_c": 36.0}
    disconnected = asyncio.Event()
    try:
        task = asyncio.create_task(bridge.run_session(FakeClient(), disconnected))
        if disconnect:
            await asyncio.sleep(0.12)
            disconnected.set()
            await asyncio.wait_for(task, timeout=2)
        else:
            await asyncio.sleep(0.8)
            bridge.stop.set()
            await asyncio.wait_for(task, timeout=2)
    finally:
        B.BandSession, B.frame, B.decode = real_session, real_frame, real_decode
    return bridge, session_box["session"], disconnected


def main():
    print("live watchdog")
    bridge, session, _ = asyncio.run(run_case())
    starts = [i for i, c in enumerate(session.commands) if c == START]
    stops = [i for i, c in enumerate(session.commands) if c == STOP]
    syncs = [i for i, c in enumerate(session.commands) if isinstance(c, tuple) and c[0] == "sync"]
    check("measurement armed on connect", len(starts) >= 1)
    check("stream re-armed after silence (watchdog)", len(starts) >= 4, starts)
    check("live readings stored", len(bridge.store.live_rows) >= 4,
          len(bridge.store.live_rows))
    check("history sweep ran", len(syncs) >= 1, syncs)
    check("live resumed after each sweep", all(any(s > i for s in starts) for i in syncs),
          (starts, stops, syncs))
    check("state reported disconnected on exit", bridge.state == "disconnected")
    check("no error left behind", bridge.last_error is None, bridge.last_error)

    print("silent BLE disconnect")
    bridge2, session2, disc = asyncio.run(run_case(disconnect=True))
    check("disconnect event ends session promptly", disc.is_set())
    check("disconnect recorded as last_error", bridge2.last_error == "BLE link lost",
          bridge2.last_error)
    check("no stop command sent on dead link",
          STOP not in session2.commands[-1:], session2.commands[-3:])

    print(f"\n{PASS} passed, {FAIL} failed")
    return 1 if FAIL else 0


if __name__ == "__main__":
    raise SystemExit(main())
