"""Local-only metrics over the J2208/Hume band SQLite database.

Reads the database written by the vendored collector (j2208_daemon.py):
  history(type, device_time, payload_json, fetched_at)
  live(ts, hr, spo2, hrv, stress, bp_sys, bp_dia, temp_c)
  battery(ts, pct, mode)

Everything here is computed on your machine. No cloud, no account, no cost.
Health scores are transparent heuristics, NOT medical advice.
"""
from __future__ import annotations

import json
import sqlite3
from datetime import date, datetime, timedelta
from statistics import mean, pstdev

HISTORY_TYPES = ("total", "steps", "sleep", "hr", "hrv", "spo2_auto", "temp_axil")


def connect(db_path: str) -> sqlite3.Connection:
    con = sqlite3.connect(db_path)
    con.row_factory = sqlite3.Row
    return con


def _history(con: sqlite3.Connection, htype: str, since: str | None = None) -> list[dict]:
    sql = "SELECT payload FROM history WHERE type = ?"
    args: list = [htype]
    if since:
        sql += " AND device_time >= ?"
        args.append(since)
    sql += " ORDER BY device_time"
    # The bridge passes the collector's connection (plain tuples); the CLI's
    # metrics.connect() passes sqlite3.Row. Index by position for both.
    return [json.loads(row[0]) for row in con.execute(sql, args)]


def _day(ts: str) -> str:
    return ts[:10]


# ---------------------------------------------------------------- sleep

def sleep_nights(con: sqlite3.Connection, since: str | None = None) -> list[dict]:
    """One entry per night the band recorded. Stage minutes come from the
    band's own per-minute stage bytes (codes 1=deep 2=light 3=rem 5=awake)."""
    nights: dict[str, dict] = {}
    for rec in _history(con, "sleep", since):
        d = _day(rec.get("device_time") or "")
        if not d or d == "2026-07-07":  # firmware epoch row, not a real night
            continue
        n = nights.setdefault(d, {"date": d, "deep_min": 0, "light_min": 0,
                                  "rem_min": 0, "awake_min": 0, "blocks": 0})
        for k in ("deep_min", "light_min", "rem_min", "awake_min"):
            n[k] += rec.get(k, 0) or 0
        n["blocks"] += 1
    out = []
    for n in nights.values():
        asleep = n["deep_min"] + n["light_min"] + n["rem_min"]
        n["total_min"] = asleep
        n["efficiency"] = round(100.0 * asleep / (asleep + n["awake_min"]), 1) if (asleep + n["awake_min"]) else None
        out.append(n)
    out.sort(key=lambda n: n["date"], reverse=True)
    return out


# ---------------------------------------------------------------- daily rollups

def daily(con: sqlite3.Connection, day: str) -> dict:
    """Everything the band knows about one calendar day."""
    out: dict = {"date": day}

    totals = [r for r in _history(con, "total") if _day(r.get("device_time") or "") == day]
    if totals:
        t = totals[0]
        out.update(steps=t.get("steps"), calories_kcal=t.get("calories_kcal"),
                   distance_km=t.get("distance_km"), active_minutes=t.get("active_minutes"),
                   goal=t.get("goal"))

    # The 0x51 cumulative total can be stale while the day is in progress.
    # Detailed 0x52 records sum to the same value on completed days; take the
    # larger of the two so today's count keeps advancing between total writes.
    detailed = sum(r.get("steps") or 0 for r in _history(con, "steps")
                   if _day(r.get("device_time") or "") == day)
    if detailed:
        out["steps"] = max(out.get("steps") or 0, detailed)

    hrs = [r["value"] for r in _history(con, "hr")
           if _day(r.get("device_time") or "") == day and r.get("value")]
    if hrs:
        out["hr_min"], out["hr_max"], out["hr_mean"] = min(hrs), max(hrs), round(mean(hrs), 1)

    hrvs = [r["hrv"] for r in _history(con, "hrv")
            if _day(r.get("device_time") or "") == day and r.get("hrv")]
    if hrvs:
        out["hrv_mean"] = round(mean(hrvs), 1)
        stresses = [r["stress"] for r in _history(con, "hrv")
                    if _day(r.get("device_time") or "") == day and r.get("stress") is not None]
        if stresses:
            out["stress_mean"] = round(mean(stresses), 1)

    # Blood pressure rides in the hourly HRV record. It is the band's own
    # cuffless optical ESTIMATE; zeros mean "firmware sent nothing".
    bps = [(r["bp_sys"], r["bp_dia"]) for r in _history(con, "hrv")
           if _day(r.get("device_time") or "") == day
           and r.get("bp_sys") and r.get("bp_dia")]
    if bps:
        sys_v, dia_v = [s for s, _ in bps], [d for _, d in bps]
        out.update(bp_n=len(bps),
                   bp_sys_mean=round(mean(sys_v)), bp_dia_mean=round(mean(dia_v)),
                   bp_sys_min=min(sys_v), bp_sys_max=max(sys_v),
                   bp_dia_min=min(dia_v), bp_dia_max=max(dia_v))

    spo2 = [r["value"] for r in _history(con, "spo2_auto")
            if _day(r.get("device_time") or "") == day and r.get("value")]
    if spo2:
        out["spo2_mean"] = round(mean(spo2), 1)

    temps = [r["value"] for r in _history(con, "temp_axil")
             if _day(r.get("device_time") or "") == day and r.get("value")]
    if temps:
        out["temp_mean_c"] = round(mean(temps), 2)
        out["temp_mean_f"] = round(mean(temps) * 9 / 5 + 32, 2)

    nights = {n["date"]: n for n in sleep_nights(con)}
    # a night is attributed to the day you woke up
    out["sleep"] = nights.get(day)
    return out


def bp_latest(con: sqlite3.Connection) -> dict | None:
    """Most recent non-zero blood pressure estimate in the stored history."""
    for r in reversed(_history(con, "hrv")):
        if r.get("bp_sys") and r.get("bp_dia"):
            return {"t": r.get("device_time"), "sys": r["bp_sys"], "dia": r["bp_dia"]}
    return None


def daily_series(con: sqlite3.Connection, days: int = 7, end: str | None = None) -> list[dict]:
    end_d = date.fromisoformat(end) if end else date.today()
    return [daily(con, (end_d - timedelta(days=i)).isoformat()) for i in range(days - 1, -1, -1)]


# ---------------------------------------------------------------- baselines & recovery

def hrv_baseline(con: sqlite3.Connection, days: int = 14, end: str | None = None) -> dict | None:
    end_d = date.fromisoformat(end) if end else date.today()
    start = (end_d - timedelta(days=days - 1)).isoformat()
    vals = [r["hrv"] for r in _history(con, "hrv")
            if (r.get("device_time") or "")[:10] >= start and r.get("hrv")]
    if len(vals) < 3:
        return None
    return {"n": len(vals), "mean": round(mean(vals), 1), "sd": round(pstdev(vals), 1)}


def resting_hr(con: sqlite3.Connection, day: str) -> int | None:
    """Lowest HR recorded in the sleep window (00:00-09:00) — the best
    resting-HR proxy the band's stored data allows."""
    hrs = [r["value"] for r in _history(con, "hr")
           if _day(r.get("device_time") or "") == day and r.get("value")]
    night = [r["value"] for r in _history(con, "hr")
             if _day(r.get("device_time") or "") == day and r.get("value")
             and 0 <= int(((r.get("device_time") or "")[11:13] or "0")) < 9]
    return min(night) if night else (min(hrs) if hrs else None)


def recovery(con: sqlite3.Connection, day: str) -> dict:
    """Transparent heuristic, 0-100. Not a medical instrument.

    Components (all vs your own trailing 14-day baseline):
      hrv  (40%): today's mean HRV vs baseline
      rhr  (20%): resting HR vs baseline resting HR
      sleep(40%): total sleep minutes vs a 420 min (7 h) target
    """
    base = hrv_baseline(con, 14, end=day)
    d = daily(con, day)
    parts: dict[str, float] = {}
    notes: list[str] = []

    hrv_mean = d.get("hrv_mean")
    if base and hrv_mean is not None and base["sd"] > 0:
        # +1 sd above baseline -> 100, symmetric, clamped
        parts["hrv"] = max(0.0, min(100.0, 50 + 50 * (hrv_mean - base["mean"]) / base["sd"]))
    elif hrv_mean is not None:
        parts["hrv"] = 50.0
        notes.append("no HRV baseline yet")
    else:
        parts["hrv"] = 0.0
        notes.append("no HRV data for this day")

    rhr = resting_hr(con, day)
    base_rhr_vals = [v for v in (_resting_hr_series(con, 14, day))]
    if rhr is not None and len(base_rhr_vals) >= 3:
        bmean, bsd = mean(base_rhr_vals), pstdev(base_rhr_vals) or 1
        # lower resting HR than baseline is good -> inverted z
        parts["rhr"] = max(0.0, min(100.0, 50 - 50 * (rhr - bmean) / bsd))
    elif rhr is not None:
        parts["rhr"] = 50.0
    else:
        parts["rhr"] = 0.0

    sleep = d.get("sleep")
    if sleep and sleep["total_min"]:
        parts["sleep"] = max(0.0, min(100.0, 100 * sleep["total_min"] / 420.0))
    else:
        parts["sleep"] = 0.0
        notes.append("no sleep recorded")

    weights = {"hrv": 0.4, "rhr": 0.2, "sleep": 0.4}
    score = round(sum(parts[k] * weights[k] for k in weights), 0)
    return {"date": day, "score": score, "parts": {k: round(v, 1) for k, v in parts.items()},
            "weights": weights, "notes": notes}


def _resting_hr_series(con: sqlite3.Connection, days: int, end: str) -> list[int]:
    end_d = date.fromisoformat(end)
    out = []
    for i in range(days):
        v = resting_hr(con, (end_d - timedelta(days=i)).isoformat())
        if v:
            out.append(v)
    return out


# ---------------------------------------------------------------- report

def text_report(con: sqlite3.Connection, days: int = 7) -> str:
    counts = dict(con.execute("SELECT type, COUNT(*) FROM history GROUP BY type").fetchall())
    live_n = con.execute("SELECT COUNT(*) FROM live").fetchone()[0]
    batt = con.execute("SELECT pct FROM battery ORDER BY ts DESC LIMIT 1").fetchone()
    today = date.today().isoformat()
    rec = recovery(con, today)
    lines = [
        "HUME BAND — LOCAL REPORT (all data on this machine)",
        f"stored: " + ", ".join(f"{t}={counts.get(t, 0)}" for t in HISTORY_TYPES)
        + f", live={live_n}, battery={batt[0] if batt else '?'}%",
        "",
        f"TODAY {today}: recovery heuristic {rec['score']:.0f}/100 "
        f"(hrv {rec['parts']['hrv']:.0f}, rhr {rec['parts']['rhr']:.0f}, sleep {rec['parts']['sleep']:.0f})",
    ]
    if rec["notes"]:
        lines.append("  notes: " + "; ".join(rec["notes"]))
    d = daily(con, today)
    if any(k in d for k in ("steps", "hr_mean", "hrv_mean")):
        lines.append("  " + json.dumps({k: v for k, v in d.items()
                                        if k not in ("date", "temp_mean_c") and v is not None}))
    lines.append("")
    lines.append("LAST NIGHTS")
    for n in sleep_nights(con)[:3]:
        lines.append(f"  {n['date']}: total {n['total_min']}min "
                     f"(deep {n['deep_min']}, light {n['light_min']}, rem {n['rem_min']}, "
                     f"awake {n['awake_min']}) eff {n['efficiency']}%")
    base = hrv_baseline(con, 14)
    if base:
        lines.append(f"HRV baseline (14d): mean {base['mean']} ms, sd {base['sd']} (n={base['n']})")
    return "\n".join(lines)