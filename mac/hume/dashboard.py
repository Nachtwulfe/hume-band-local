"""Local dashboard: JSON API + mobile-friendly UI over the band database.

Serves on the LAN so any phone's browser can open it. Stdlib only — no
pip dependencies beyond what the collector needs.
"""
from __future__ import annotations

import json
import sqlite3
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

from . import metrics

STATIC = Path(__file__).parent / "static"


class Handler(BaseHTTPRequestHandler):
    db_path: str = "data/hume.db"  # set by serve()

    def log_message(self, fmt, *args):  # keep it quiet
        pass

    def _send(self, code: int, body: bytes, ctype: str):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def _json(self, obj):
        self._send(200, json.dumps(obj).encode(), "application/json")

    def _file(self, name: str, ctype: str):
        p = STATIC / name
        if p.exists():
            self._send(200, p.read_bytes(), ctype)
        else:
            self._send(404, b"not found", "text/plain")

    def do_GET(self):
        u = urlparse(self.path)
        q = {k: v[0] for k, v in parse_qs(u.query).items()}
        try:
            con = sqlite3.connect(self.db_path)
            con.row_factory = sqlite3.Row
            try:
                if u.path == "/" :
                    self._file("index.html", "text/html; charset=utf-8")
                elif u.path == "/api/summary":
                    counts = dict(con.execute(
                        "SELECT type, COUNT(*) FROM history GROUP BY type").fetchall())
                    live = con.execute(
                        "SELECT COUNT(*) c, MAX(ts) last FROM live").fetchone()
                    batt = con.execute(
                        "SELECT pct FROM battery ORDER BY ts DESC LIMIT 1").fetchone()
                    bp_live = con.execute(
                        "SELECT ts, bp_sys, bp_dia FROM live WHERE bp_sys > 0 "
                        "AND bp_dia > 0 ORDER BY ts DESC LIMIT 1").fetchone()
                    self._json({"history": counts, "live_count": live["c"],
                                "live_last": live["last"],
                                "battery": batt["pct"] if batt else None,
                                "bp_latest": metrics.bp_latest(con),
                                "bp_live": {"t": bp_live["ts"], "sys": bp_live["bp_sys"],
                                            "dia": bp_live["bp_dia"]} if bp_live else None})
                elif u.path == "/api/days":
                    n = int(q.get("n", "7"))
                    self._json(metrics.daily_series(con, n, q.get("end")))
                elif u.path == "/api/sleep":
                    self._json(metrics.sleep_nights(con)[: int(q.get("n", "14"))])
                elif u.path == "/api/hrv":
                    base = metrics.hrv_baseline(con, int(q.get("days", "30")), q.get("end"))
                    self._json(base or {})
                elif u.path == "/api/recovery":
                    self._json(metrics.recovery(con, q.get("day") or
                                                __import__("datetime").date.today().isoformat()))
                elif u.path == "/manifest.json":
                    self._file("manifest.json", "application/manifest+json")
                elif u.path == "/icon.png":
                    self._file("icon.png", "image/png")
                elif u.path == "/band":
                    self._file("band.html", "text/html; charset=utf-8")
                else:
                    self._send(404, b"not found", "text/plain")
            finally:
                con.close()
        except Exception as e:  # never leak a stack to the LAN
            self._send(500, json.dumps({"error": str(e)}).encode(), "application/json")


def serve(db_path: str, host: str = "0.0.0.0", port: int = 8341):
    Handler.db_path = db_path
    httpd = ThreadingHTTPServer((host, port), Handler)
    print(f"hume dashboard on http://{host}:{port}  (db: {db_path})")
    print("phone: open the same URL in your phone's browser while on this network")
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        print("\nstopped")