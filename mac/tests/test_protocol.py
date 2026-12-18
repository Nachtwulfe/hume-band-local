#!/usr/bin/env python3
"""Verify the protocol decode path and the metrics layer using synthetic
frames built to the layout documented in PROTOCOL.md. No hardware needed.

Run: .venv/bin/python tests/test_protocol.py
"""
import json
import sqlite3
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent.parent))
sys.path.insert(0, str(Path(__file__).parent.parent / "vendor" / "j2208-band-tools" / "tools"))

import j2208 as J  # vendored client
from hume import metrics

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

# ---------------------------------------------------------------- framing
print("framing")
f = J.frame(0x28, 1, 1, 0, 0)
check("frame is 16 bytes", len(f) == 16)
check("checksum = additive sum", f[15] == sum(f[:15]) & 0xFF)
check("opcode placed at [0]", f[0] == 0x28)

# ---------------------------------------------------------------- BCD
print("bcd timestamps")
rec = bytearray(16)
rec[0] = 0x55
for i, v in enumerate([26, 12, 11, 14, 30, 0]):  # 2026-12-11 14:30:00
    rec[3 + i] = J.bcd(v)
rec[9] = 72  # bpm
check("record_datetime parses BCD", J.record_datetime(bytes(rec)) == "2026-12-11T14:30:00",
      J.record_datetime(bytes(rec)))

# ---------------------------------------------------------------- 0x28 live measurement
print("0x28 measurement decode")
pkt = bytearray(16)
pkt[0] = 0x28; pkt[1] = 2  # type heart
pkt[2] = 78; pkt[3] = 97; pkt[4] = 42; pkt[5] = 20
pkt[6] = 118; pkt[7] = 76
pkt[8] = 0x55; pkt[9] = 0x01  # temp 0x0155 = 34.1 C
d = J.decode(bytes(pkt))
check("hr decoded", d.get("hr") == 78)
check("spo2 decoded", d.get("spo2") == 97)
check("hrv decoded", d.get("hrv") == 42)
check("bp decoded", d.get("bp_sys") == 118 and d.get("bp_dia") == 76)
check("temp decoded", d.get("temp_c") == 34.1, d.get("temp_c"))

# ---------------------------------------------------------------- history records
print("history record parsing")
def recs(n, stride, fields, fill, date_only=False):
    buf = bytearray()
    for _ in range(n):
        buf += fill(stride)
    return J.parse_records(bytes(buf), stride, fields, date_only)

def hr_rec(stride):
    def fill(n):
        r = bytearray(n); r[0] = 0x55
        r[3:9] = [J.bcd(v) for v in (26, 12, 11, 9, 0, 0)]
        r[9] = 61
        return r
    return fill

out = recs(3, 10, "u8", hr_rec(10))
check("hr stride 10 -> 3 records", len(out) == 3)
check("hr value", all(r.get("value") == 61 for r in out))
check("hr timestamp", out[0]["device_time"] == "2026-12-11T09:00:00")

def hrv_fill(n):
    r = bytearray(n); r[0] = 0x56
    r[3:9] = [J.bcd(v) for v in (26, 12, 11, 8, 0, 0)]
    r[9] = 45; r[10] = 30; r[11] = 66; r[12] = 12; r[13] = 119; r[14] = 77
    return r

out = recs(2, 15, "hrv", hrv_fill)
check("hrv stride 15", len(out) == 2 and out[0].get("hrv") == 45
      and out[0].get("bp_sys") == 119 and out[0].get("bp_dia") == 77)

def totals_fill(n):
    r = bytearray(n); r[0] = 0x51
    r[2:5] = [J.bcd(v) for v in (26, 12, 10)]
    steps = 8123
    r[5] = steps & 0xFF; r[6] = (steps >> 8) & 0xFF
    r[9] = 3600 & 0xFF; r[10] = (3600 >> 8) & 0xFF; r[11] = 0; r[12] = 0  # exercise seconds (u32 LE)
    dist = 567
    r[13] = dist & 0xFF; r[14] = (dist >> 8) & 0xFF
    kcal = 2150
    r[17] = kcal & 0xFF; r[18] = (kcal >> 8) & 0xFF
    r[21] = 100  # goal (u8 at stride 26)
    r[n - 4:n] = [45, 0, 0, 0]  # active minutes
    return r

out = recs(1, 26, "totals", totals_fill, date_only=True)
check("totals stride 26 -> steps", out and out[0].get("steps") == 8123, out[:1])
check("totals distance", out and out[0].get("distance_km") == 5.67)
check("totals calories", out and out[0].get("calories_kcal") == 21.5)
check("totals date-only timestamp", out and out[0]["device_time"] == "2026-12-10")

# ---------------------------------------------------------------- sleep block
print("sleep block")
block = bytearray(130)
block[0] = 0x53
block[3:9] = [J.bcd(v) for v in (26, 12, 11, 23, 30, 0)]
block[9] = 10
stages = [2, 2, 1, 1, 3, 3, 5, 2, 2, 1]
block[10:20] = stages
sp = J.parse_sleep_packet(bytes(block))
check("sleep block parsed", sp is not None and len(sp) == 1)
if sp:
    check("stage minute counts", sp[0]["deep_min"] == 3 and sp[0]["light_min"] == 4
          and sp[0]["rem_min"] == 2 and sp[0]["awake_min"] == 1, sp[0])

# ---------------------------------------------------------------- metrics layer over synthetic DB
print("metrics layer (synthetic DB)")
con = metrics.connect(":memory:")
con.executescript("""
CREATE TABLE history (type TEXT, device_time TEXT, payload TEXT, fetched_at TEXT,
    PRIMARY KEY (type, device_time));
CREATE TABLE live (ts TEXT PRIMARY KEY, hr INTEGER, spo2 INTEGER, hrv INTEGER,
    stress INTEGER, bp_sys INTEGER, bp_dia INTEGER, temp_c REAL);
CREATE TABLE battery (ts TEXT PRIMARY KEY, pct INTEGER, mode TEXT);
CREATE TABLE events (ts TEXT, kind TEXT, detail TEXT);
""")
today = "2026-12-11"

def ins(htype, dt, payload):
    con.execute("INSERT OR REPLACE INTO history VALUES (?,?,?,?)",
                (htype, dt, json.dumps(payload), "now"))

# 14 days of HRV so a baseline exists, with today elevated
import random
random.seed(3)
for i in range(14, 0, -1):
    day = f"2026-{11 + (i // 24):02d}-{((i - 1) % 28) + 1:02d}" if i > 1 else today
for i in range(13, -1, -1):
    d = f"2026-12-{11 - i:02d}" if 11 - i >= 1 else f"2026-11-{30 + (11 - i):02d}"
    base = 45 if d != today else 60
    for h in range(24):
        ins("hrv", f"{d}T{h:02d}:00:00", {"device_time": f"{d}T{h:02d}:00:00",
            "hrv": base + random.randint(-3, 3), "stress": 20})
    for m in range(0, 24 * 60, 10):
        ins("hr", f"{d}T{(m // 60):02d}:{(m % 60):02d}:00",
            {"device_time": f"{d}T{(m // 60):02d}:{(m % 60):02d}:00",
             "value": random.randint(55, 75)})
ins("total", today, {"device_time": today, "steps": 9000, "calories_kcal": 2100.0,
                     "distance_km": 6.2, "active_minutes": 55, "goal": 10000})
sleep_stages = [2] * 60 + [1] * 80 + [3] * 50 + [2] * 90 + [5] * 4
mins = {"deep": sleep_stages.count(1), "light": sleep_stages.count(2),
        "rem": sleep_stages.count(3), "awake": sleep_stages.count(5)}
ins("sleep", f"{today}T23:00:00", {"device_time": f"{today}T23:00:00",
    "count": len(sleep_stages), **{f"{k}_min": v for k, v in mins.items()}})
con.commit()

b = metrics.hrv_baseline(con, 14, end=today)
check("hrv baseline computed", b and b["n"] >= 300, b)
r = metrics.recovery(con, today)
check("recovery score in range", 0 <= r["score"] <= 100, r)
check("elevated HRV today lifts score", r["parts"]["hrv"] > 50, r["parts"])
nights = metrics.sleep_nights(con)
check("sleep night found", nights and nights[0]["date"] == today, nights[:1])
check("sleep total minutes", nights and nights[0]["total_min"] == 280)
day = metrics.daily(con, today)
check("daily rollup steps", day.get("steps") == 9000, day)
check("daily rollup hr mean", day.get("hr_mean") is not None)
check("no bp keys when records carry none", "bp_n" not in day and metrics.bp_latest(con) is None, day)
for h, (s, dia) in enumerate([(118, 76), (124, 80), (0, 0)]):  # zeros = firmware sent nothing
    ins("hrv", f"{today}T{h:02d}:00:00", {"device_time": f"{today}T{h:02d}:00:00",
        "hrv": 60, "stress": 20, "bp_sys": s, "bp_dia": dia})
day = metrics.daily(con, today)
check("bp rollup skips zero readings", day.get("bp_n") == 2, day)
check("bp rollup mean/min/max", (day.get("bp_sys_mean"), day.get("bp_dia_mean"),
      day.get("bp_sys_min"), day.get("bp_sys_max")) == (121, 78, 118, 124), day)
check("bp latest is newest non-zero", metrics.bp_latest(con) ==
      {"t": f"{today}T01:00:00", "sys": 124, "dia": 80}, metrics.bp_latest(con))
ins("temp_axil", f"{today}T02:00:00", {"device_time": f"{today}T02:00:00", "value": 36.0})
ins("temp_axil", f"{today}T03:00:00", {"device_time": f"{today}T03:00:00", "value": 37.0})
day = metrics.daily(con, today)
check("temp rollup exposes celsius and fahrenheit",
      day.get("temp_mean_c") == 36.5 and day.get("temp_mean_f") == 97.7, day)
# The bridge's connection returns plain tuples; metrics must still work.
plain = sqlite3.connect(":memory:")
plain.executescript("CREATE TABLE history (type TEXT, device_time TEXT, payload TEXT, fetched_at TEXT)")
plain.execute("INSERT INTO history VALUES (?,?,?,?)",
              ("temp_axil", f"{today}T04:00:00", json.dumps({"value": 36.0}), "now"))
check("metrics works on tuple rows", metrics._history(plain, "temp_axil") == [{"value": 36.0}])
# Stale in-progress total must not mask fresher detailed step records.
ins("total", today, {"device_time": today, "steps": 11})
ins("steps", f"{today}T05:00:00", {"device_time": f"{today}T05:00:00", "steps": 20})
ins("steps", f"{today}T06:00:00", {"device_time": f"{today}T06:00:00", "steps": 31})
check("daily steps uses fresh detailed records", metrics.daily(con, today)["steps"] == 51,
      metrics.daily(con, today)["steps"])
rep = metrics.text_report(con)
check("text report renders", "RECOVERY" in rep.upper() or "recovery" in rep)

print(f"\n{PASS} passed, {FAIL} failed")
sys.exit(1 if FAIL else 0)