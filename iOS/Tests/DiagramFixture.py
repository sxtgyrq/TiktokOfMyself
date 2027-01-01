"""Loopback-only test double for the desktop diagram service on the simulator runner."""

import json
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from math import sin
import time
from threading import Lock


PERIODS = (1, 2, 3, 4, 5, 6, 10, 12, 15, 20, 30, 60)
BEIJING = timezone(timedelta(hours=8))
NOW = datetime.now(BEIJING).replace(tzinfo=None, second=0, microsecond=0)
MONITORED = (60, 59, 45, 30, 24, 20, 15, 7, 1)
SOURCE = {45: 5, 24: 3}
EPOCH = datetime(2000, 1, 1)


def close(period):
    return NOW - (NOW - EPOCH) % timedelta(minutes=period)


def alerts():
    rule = dict(id="a"*32, name="预警规则 1", periods=MONITORED, minutes=75,
                enabled=True, allowLong=True, allowShort=False, version="1.1",
                startTime="06:00", endTime="22:00")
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
    return dict(revision=1, rules=[rule], results=[result], muted=False)


def toggle_alerts(revision):
    source = alerts()
    rules, results = [], []
    for index, char in enumerate("abc"):
        enabled = revision == 44 or (revision == 46 and index == 0)
        rule = dict(source["rules"][0], id=char * 32, name=f"预警规则 {index + 1}",
                    periods=list(MONITORED), enabled=enabled)
        if revision > 44 and index == 0:
            rule.update(startTime="16:00", endTime="05:00")
        rules.append(rule)
        results.append(dict(source["results"][0], id=rule["id"]) if enabled else
                       dict(id=rule["id"], status="disabled", delivery="已停用", traces=[]))
    return dict(revision=revision, rules=rules, results=results, muted=False)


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
                source = SOURCE.get(m, m) if 1440 % m == 0 else max(p for p in PERIODS if minute % p == 0)
                if source == period and (end - EPOCH) % timedelta(minutes=m) == timedelta(0) and offset <= 75 + 2 * m:
                    reverse = m == 45 or (m == 30 and (close(m) - end).seconds // 1800 % 2)
                    l5, s5 = (0.35, 0.65) if reverse else (0.65, 0.35)
            points.append(dict(minutes=period, end=end.isoformat(), l5=l5, s5=s5))
    return dict(now=now.isoformat(), hours=24, status="模拟数据 · 24 小时", errors={},
                expected=24 * sum(60 // p for p in PERIODS), points=points)


def preview(rule):
    # Exercise both sides of a match, including mixed daily and rolling sources.
    matches, points = [], {}
    direction = "long" if rule["allowLong"] else "short"
    for age, duration in [(28, 36), (84, 17)]:
        when = (NOW - timedelta(hours=age)).replace(minute=0)
        traces = []
        for offset in range(-rule["minutes"]-240, 241):
            time = when + timedelta(minutes=offset)
            wave = 0.05 * sin(offset / 7) + 0.03 * sin(offset / 17)
            rising = -rule["minutes"]-120 <= offset < duration
            l5 = round((0.64 if rising == rule["allowLong"] else 0.31) + wave, 4)
            for source in PERIODS:
                if time.minute % source == 0:
                    points[time, source] = dict(minutes=source, end=time.isoformat(),
                                                l5=l5, s5=round(0.95-l5, 4))
        for period in rule["periods"]:
            end = when - (when - EPOCH) % timedelta(minutes=period)
            pair = points[end, 1]
            traces.append(dict(minutes=period, end=end.isoformat(), status=direction,
                               start=(end - timedelta(minutes=rule["minutes"])).isoformat(),
                               l5=pair["l5"], s5=pair["s5"]))
        matches.append(dict(time=when.isoformat(), direction=direction, durationMinutes=duration,
                            incomplete=False, ongoing=False, traces=traces))
    return dict(start=(NOW-timedelta(days=7)).isoformat(), end=NOW.isoformat(), total=2,
                dailyAverage=2/7, shortestMinutes=17, longestMinutes=36, averageMinutes=26.5,
                coveredMinutes=9450, windowMinutes=10080, coverage=9450/10080,
                matches=matches, points=[points[key] for key in sorted(points)])


def check_breakout(rule):
    assert set(rule) == {"id", "name", "periods", "enabled", "version", "indicator", "threshold",
                         "strongThreshold", "consecutiveCount", "startTime", "endTime"}
    assert rule["version"] == "2.0" and rule["indicator"] in ("L5", "S5")
    assert 0 < rule["threshold"] < rule["strongThreshold"] <= 1
    assert 1 <= rule["consecutiveCount"] <= 168


def breakout_trace(rule, period, when, value, status):
    l5, s5 = (value, 1-value) if rule["indicator"] == "L5" else (1-value, value)
    width = max(1, rule["consecutiveCount"]-1) * period
    return dict(minutes=period, end=when.isoformat(), start=(when - timedelta(minutes=width)).isoformat(),
                status=status, streak=1, inWindow=True, l5=l5, s5=s5)


def breakout_preview(rule):
    # Same timestamp, two different periods. The phone must navigate to the
    # selected match, not the first item at that timestamp.
    check_breakout(rule)
    when = (NOW - timedelta(days=2)).replace(hour=20, minute=0)
    matches, points = [], []
    direction = "long" if rule["indicator"] == "L5" else "short"
    for period, kind, value in [(60, "alarm", 0.76), (30, "silent", 0.64)]:
        assert period in rule["periods"]
        for i, sample in enumerate([0.31, 0.46, 0.55, value, 0.47, 0.56, 0.45]):
            time = when + timedelta(minutes=(i-3) * period)
            pair = breakout_trace(rule, period, time, sample, kind)
            points.append(dict(minutes=period, end=time.isoformat(), l5=pair["l5"], s5=pair["s5"]))
        matches.append(dict(time=when.isoformat(), period=period, kind=kind, value=value, direction=direction,
                            durationMinutes=period, ongoing=False, incomplete=False,
                            traces=[breakout_trace(rule, period, when, value, kind)]))
    matches[0]["simulation"] = dict(status="open", entryPrice=46000)
    return dict(start=(NOW-timedelta(days=7)).isoformat(), end=NOW.isoformat(), total=2,
                alarmTotal=1, silentTotal=1, matchLimit=20, dailyAverage=2/7,
                shortestMinutes=30, longestMinutes=60, averageMinutes=45,
                coveredMinutes=10080, windowMinutes=10080, coverage=1,
                simulationSummary=dict(takeProfit=0, liquidation=0, open=1, pending=0, missing=0, ambiguous=0),
                matches=matches, points=sorted(points, key=lambda p: p["end"]))


def result_for_edit(rule):
    if rule.get("version") == "2.0":
        check_breakout(rule)
        if rule["enabled"]:
            traces = [breakout_trace(rule, p, close(p), 0.62, "silent") for p in rule["periods"]]
            return dict(id=rule["id"], status="silent", delivery="监测中", traces=traces)
    else:
        assert not rule["enabled"] and rule["allowLong"] != rule["allowShort"]
    return dict(id=rule["id"], status="disabled", delivery="已停用", traces=[])


settings = alerts()
toggle_mode = False
edit_lock = Lock()


class Handler(BaseHTTPRequestHandler):
    def allowed(self):
        return (self.headers.get("X-Diagram-Alert") == "1"
                and "Origin" not in self.headers and "Authorization" not in self.headers)

    def reply(self, obj, status=200):
        payload = json.dumps(obj, separators=(",", ":")).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(payload)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(payload)

    def do_POST(self):
        global settings, toggle_mode
        if self.path.startswith("/uploads/"):
            if self.headers.get("X-Upload-Key") != "0" * 32:
                return self.reply({}, 403)
            if not self.path.endswith("/stream"):
                return self.reply(dict(offset=getattr(self.server, "native_offset", 0), saved=False, chunkSize=4194304))
            offset = int(self.headers["X-Upload-Offset"])
            length = int(self.headers["Content-Length"])
            if offset == 0:
                print("Native stream started", flush=True)
                time.sleep(5)
            if self.rfile.read(length) != b"S" * (5242880 - offset):
                return self.reply({}, 400)
            if offset == 0:
                self.server.native_offset = 4194304
                print("Native first request interrupted", flush=True)
                return self.reply({}, 503)
            if offset != 4194304 or length != 1048576:
                return self.reply({}, 400)
            print("Native resumed from 4194304 and saved", flush=True)
            self.send_response(200)
            self.send_header("X-Upload-Saved", "1")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if self.path == "/prepare-toggle":
            with edit_lock:
                settings = toggle_alerts(44)
                toggle_mode = True
            return self.reply({"revision": 44})
        if self.path not in ("/alerts?v=3", "/alerts/test?v=3", "/alerts/preview?v=3", "/alerts/preview?v=4",
                             "/alerts?v=6", "/alerts/test?v=6", "/alerts/preview?v=6"):
            return self.reply({"error": "unknown route"}, 404)
        if not self.allowed():
            return self.reply({"error": "permission"}, 403)
        if self.headers.get_content_type() != "application/json":
            return self.reply({"error": "content type"}, 415)
        data = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if self.path.startswith("/alerts/preview?"):
            assert set(data) == {"rule"}
            rule = data["rule"]
            if rule.get("version") == "2.0":
                assert self.path == "/alerts/preview?v=6"
                return self.reply(breakout_preview(rule))
            assert rule["allowLong"] != rule["allowShort"]
            if self.path.endswith("v=6"):
                assert rule["version"] == "1.1" and rule["startTime"] and rule["endTime"]
            else:
                assert not {"version", "startTime", "endTime"}.intersection(rule)
            modern = not self.path.endswith("v=3")
            if modern and rule["name"] in ("legacy403", "legacy404", "error422"):
                return self.reply({"error": "fixture failure"}, int(rule["name"][-3:]))
            result = preview(rule)
            if modern and rule["name"] != "missingLimit":
                result["matchLimit"] = 7 if rule["name"] == "limit7" else 20
                result["simulationSummary"] = dict(takeProfit=1, liquidation=0, open=0, pending=0,
                                                   missing=1, ambiguous=0)
                first, second = result["matches"]
                rules = dict(version="1.0", ruleType="priceRatio",
                             long=dict(entryPrice="high", takeProfitNumerator=46,
                                       takeProfitDenominator=45, liquidationExponent=0.6),
                             short=dict(entryPrice="low", takeProfitNumerator=45,
                                        takeProfitDenominator=46, liquidationExponent=0.6))
                if rule["name"] == "customRatio":
                    rules["long"].update(entryPrice="open", takeProfitNumerator=47.5,
                                         takeProfitDenominator=46.5, liquidationExponent=0.75)
                    rules["short"].update(entryPrice="high", takeProfitNumerator=45.5,
                                          takeProfitDenominator=46.5, liquidationExponent=0.4)
                if rule["name"] != "originalV4":
                    result["simulationRules"] = rules
                side = rules["long" if rule["allowLong"] else "short"]
                ratio = side["takeProfitNumerator"] / side["takeProfitDenominator"]
                first["simulation"] = dict(
                    status="takeProfit", entryPrice=46000, takeProfitPrice=46000 * ratio,
                    liquidationPrice=46000 * ratio ** -side["liquidationExponent"], missingTime=None,
                    exitTime=(datetime.fromisoformat(first["time"]) + timedelta(minutes=42)).isoformat(),
                    exitHigh=47100 if rule["allowLong"] else 45600,
                    exitLow=46500 if rule["allowLong"] else 44900,
                )
                second["simulation"] = dict(status="missing", missingTime=second["time"])
            print("Served read-only draft preview", flush=True)
            return self.reply(result)
        if self.path.startswith("/alerts/test?"):
            if data != {}:
                return self.reply({"error": "expected an empty object"}, 400)
            return self.reply({"message": "simulated"})
        with edit_lock:
            if data["revision"] != settings["revision"]:
                return self.reply({"error": "revision"}, 409)
            rules = data["rules"]
            revision = settings["revision"] + 1
            if toggle_mode:
                expected = toggle_alerts(revision)
                if revision not in (45, 46) or rules != expected["rules"]:
                    return self.reply({"error": "unexpected toggle edit"}, 422)
                # Publish a complete snapshot in one assignment for concurrent GETs.
                settings = expected
                print(f"Toggle saved revision={revision} enabled={sum(r['enabled'] for r in rules)}", flush=True)
            else:
                if self.path.endswith("v=6"):
                    assert all(r["version"] in ("1.1", "2.0") and r["startTime"] and r["endTime"] for r in rules)
                    if data.get("scope") == "2.0":
                        assert ([r for r in rules if r["version"] == "1.1"] ==
                                [r for r in settings["rules"] if r["version"] == "1.1"])
                else:
                    assert all(not {"version", "startTime", "endTime"}.intersection(r) for r in rules)
                results = [result_for_edit(r) for r in rules]
                settings = dict(settings, revision=revision, rules=rules, results=results)
            saved = settings
        self.reply(dict(saved, canEdit=True, supportsBreakout=self.path.endswith("v=6"),
                        supportsTimedTrend=self.path.endswith("v=6")))

    def do_GET(self):
        # Standalone host stub to exercise the app's WebKit route without a PC.
        if self.path == "/static/htmlpage.html":
            html = b"""<!doctype html><meta name="viewport" content="width=device-width">
            <script>window.addEventListener('load', () => {
              if (location.hash === '#upload=' + '0'.repeat(32))
                window.webkit.messageHandlers.uploadState.postMessage('idle');
            });</script>"""
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("X-Duying-Upload", "1")
            self.send_header("Content-Length", str(len(html)))
            self.end_headers()
            self.wfile.write(html)
            return
        if self.path == "/health":
            self.send_response(204)
            self.end_headers()
            return
        if self.path not in ("/data?v=3", "/alerts?v=3", "/alerts?v=6"):
            self.send_error(404)
            return
        is_data = self.path.startswith("/data?")
        self.reply(snapshot() if is_data else dict(settings, canEdit=self.allowed(),
                                                  supportsBreakout=self.path.endswith("v=6"),
                                                  supportsTimedTrend=self.path.endswith("v=6")))
        print("Served diagram snapshot" if is_data else "Served alert rules", flush=True)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 26388), Handler) as server:
        server.serve_forever()
