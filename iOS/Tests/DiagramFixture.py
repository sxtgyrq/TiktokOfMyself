"""Loopback-only test double for the desktop diagram service on the simulator runner."""

import json
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from math import sin


PERIODS = (2, 3, 4, 5, 6, 10, 12, 15, 20, 30, 60)
BEIJING = timezone(timedelta(hours=8))


def snapshot():
    now = datetime.now(BEIJING).replace(tzinfo=None)
    latest = now.replace(second=0, microsecond=0)
    points = []
    for offset in reversed(range(24 * 60)):
        end = latest - timedelta(minutes=offset)
        minute = end.hour * 60 + end.minute
        for period in PERIODS:
            if minute % period:
                continue
            t = minute / period
            wave = 0.14 * sin(minute / 79) + 0.09 * sin(t * 1.17) + 0.07 * sin(t * 2.61)
            points.append(dict(minutes=period, end=end.isoformat(),
                               l5=round(0.46 + wave, 4),
                               s5=round(0.49 - wave + 0.03 * sin(t * 0.71), 4)))
    return dict(now=now.isoformat(), hours=24, status="模拟数据 · 24 小时", errors={},
                expected=24 * sum(60 // p for p in PERIODS), points=points)


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/health":
            self.send_response(204)
            self.end_headers()
            return
        if self.path != "/data":
            self.send_error(404)
            return
        payload = json.dumps(snapshot(), separators=(",", ":")).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(payload)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(payload)
        print("Served diagram snapshot", flush=True)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 26388), Handler) as server:
        server.serve_forever()
