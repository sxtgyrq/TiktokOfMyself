"""Loopback-only test double for the desktop diagram service on the simulator runner."""

import json
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from math import sin


PERIODS = (2, 3, 4, 5, 6, 10, 12, 15, 20, 30, 60)
BEIJING = timezone(timedelta(hours=8))
NOW = datetime.now(BEIJING).replace(tzinfo=None, second=0, microsecond=0)
MONITORED = (60, 45, 30, 24, 20, 15)
SOURCE = {45: 5, 24: 3}


def close(period):
    return NOW - timedelta(minutes=(NOW.hour * 60 + NOW.minute) % period)


def alerts():
    rule = dict(id="a"*32, name="预警规则 1", periods=MONITORED, minutes=75,
                enabled=True, allowLong=True, allowShort=True)
    traces = []
    for period in MONITORED:
        end = close(period)
        missing = end if period == 15 else end - timedelta(minutes=20) if period == 20 else None
        status = "missing" if missing else "cross" if period == 30 else "short" if period == 45 else "long"
        pair = {} if period == 15 else dict(l5=0.35, s5=0.65) if period == 45 else dict(l5=0.65, s5=0.35)
        trace = dict(minutes=period, end=end.isoformat(), start=(end - timedelta(minutes=75)).isoformat(),
                     status=status, missing=missing.isoformat() if missing else None, **pair)
        if status == "cross":
            trace.update(crossing=(end - timedelta(minutes=15)).isoformat(), crossingValue=0.5)
        traces.append(trace)
    result = dict(id=rule["id"], status="missing", delivery="等待完整数据", traces=traces)
    return dict(revision=1, rules=[rule], results=[result], muted=False, canEdit=False)


def snapshot():
    now = NOW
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
            if (period == 15 and end == close(15)) or (period == 20 and end == close(20) - timedelta(minutes=20)):
                continue
            l5, s5 = round(0.46 + wave, 4), round(0.49 - wave + 0.03 * sin(t * 0.71), 4)
            for m in MONITORED:
                if SOURCE.get(m, m) == period and minute % m == 0 and offset <= 75 + 2 * m:
                    reverse = m == 45 or (m == 30 and (close(m) - end).seconds // 1800 % 2)
                    l5, s5 = (0.35, 0.65) if reverse else (0.65, 0.35)
            points.append(dict(minutes=period, end=end.isoformat(), l5=l5, s5=s5))
    return dict(now=now.isoformat(), hours=24, status="模拟数据 · 24 小时", errors={},
                expected=24 * sum(60 // p for p in PERIODS), points=points)


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/health":
            self.send_response(204)
            self.end_headers()
            return
        if self.path not in ("/data", "/alerts"):
            self.send_error(404)
            return
        payload = json.dumps(snapshot() if self.path == "/data" else alerts(), separators=(",", ":")).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(payload)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(payload)
        print("Served diagram snapshot" if self.path == "/data" else "Served alert rules", flush=True)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 26388), Handler) as server:
        server.serve_forever()
