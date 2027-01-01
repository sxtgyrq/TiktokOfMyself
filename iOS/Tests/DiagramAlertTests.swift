import Foundation

// DIAGRAM_FIXTURE uses only the local simulator service. No real notifications are sent.
@main
struct DiagramAlertTests {
    static func main() async throws {
        try validatePayload()
        try validatePreviewLimits()
        try validateBreakouts()
        checkPaths()
        #if DIAGRAM_FIXTURE
        try await checkEditor()
        #endif
        print("Diagram alert decoding, per-period windows, gaps and intersection checks passed")
    }

    #if DIAGRAM_FIXTURE
    private static func checkEditor() async throws {
        let api = DiagramAPI.simulatorFixture
        let view = try await api.alerts()
        precondition(view.canEdit == true && view.rules.count == 1 && view.supportsBreakout == true)
        var rule = view.rules[0]
        precondition(view.supportsTimedTrend == true && rule.version == "1.1")
        precondition(rule.startTime == "06:00" && rule.endTime == "22:00")
        var draft = rule
        draft.startTime = "16:00"
        draft.endTime = "05:00"
        draft.minutes = 59
        draft.periods = Array(1...60)
        draft.allowLong = false
        draft.allowShort = true
        draft.enabled = false
        let trial = try await api.preview(draft)
        precondition(trial.matchLimit == 20)
        precondition(trial.simulationRules?.version == "1.0")
        precondition(trial.simulationRules?.short.entryPrice == .low)
        precondition(trial.simulationSummary?.takeProfit == 1 && trial.simulationSummary?.missing == 1)
        let first = trial.matches[0], second = trial.matches[1]
        precondition(first.simulation?.status == .takeProfit && first.simulation?.entryPrice == 46000)
        precondition(first.simulation?.exitTime == first.time.addingTimeInterval(42 * 60))
        precondition(first.simulation?.exitLow == 44900 && first.simulation?.exitHigh == 45600)
        precondition(second.simulation?.status == .missing && second.simulation?.missingTime == second.time)
        precondition(second.simulation?.entryPrice == nil)
        precondition(trial.total == 2 && trial.matches.count == 2 && trial.coverage == 0.9375)
        precondition(trial.matches[0].time > trial.matches[1].time)
        precondition(trial.matches[0].direction == "short" && trial.matches[0].durationMinutes == 36)
        precondition(trial.matches[0].traces.count == 60 && trial.averageMinutes == 26.5)
        for trace in trial.matches[0].traces {
            precondition(trace.end.timeIntervalSince(trace.start) == 59 * 60)
            precondition(trial.series[trace.minutes]!.contains { $0.end == trace.end && $0.s5 > $0.l5 })
        }
        var probe = draft
        probe.periods = [1]
        for (name, limit) in [("legacy403", 10), ("legacy404", 10), ("limit7", 7)] {
            probe.name = name
            let result = try await api.preview(probe, modern: false)
            precondition(result.matchLimit == limit && result.matches.count == 2)
            if limit == 10 {
                precondition(result.simulationSummary == nil && result.matches[0].simulation == nil)
                precondition(result.simulationRules == nil)
            }
        }
        probe.name = "customRatio"
        let custom = try await api.preview(probe)
        precondition(custom.simulationRules?.short.entryPrice == .high)
        precondition(custom.simulationRules?.short.liquidationFormula == "P × (46.5/45.5)^0.4")
        probe.name = "originalV4"
        let original = try await api.preview(probe)
        precondition(original.simulationRules?.short.takeProfitFormula == "P × 45/46")
        // v3 would succeed in these scenarios. A fallback would hide a real failure.
        probe.name = "error422"
        do {
            _ = try await api.preview(probe)
            preconditionFailure("invalid simulation rules accepted")
        } catch DiagramEditError.message(let message) {
            precondition(message == "fixture failure")
        }
        probe.name = "missingLimit"
        let rejected = try? await api.preview(probe)
        precondition(rejected == nil)
        let afterTrial = try await api.alerts()
        precondition(view == afterTrial)
        print("Unsaved, disabled preview with all 60 periods and unchanged server rules passed")
        rule.name = "测试做空"
        rule.allowLong = false
        rule.allowShort = true
        rule.minutes = 59
        rule.periods = Array(1...60)
        rule.enabled = false
        rule.startTime = draft.startTime
        rule.endTime = draft.endTime
        let next = try await api.saveAlerts([rule], revision: view.revision)
        precondition(next.canEdit == true && next.revision == view.revision + 1 && next.rules == [rule])
        let reloaded = try await api.alerts()
        precondition(reloaded == next)
        precondition(reloaded.rules[0].windowLabel.contains("次日") && reloaded.rules[0].endTime == "05:00")
        do {
            _ = try await api.saveAlerts([], revision: view.revision)
            preconditionFailure("stale edit accepted")
        } catch DiagramEditError.conflict {}
        try await api.testAlertSound()
        let afterTest = try await api.alerts()
        precondition(afterTest == next)
        let cleared = try await api.saveAlerts([], revision: next.revision)
        precondition(cleared.rules.isEmpty && cleared.results.isEmpty && cleared.revision == next.revision + 1)
        let afterClear = try await api.alerts()
        precondition(afterClear == cleared && afterClear.canEdit == true)
        print("Direct LAN editing, 60-period save, readback, conflict, test sound and clear passed")

        var breakout = DiagramAlertRule(id: String(repeating: "b", count: 32), name: "跨夜测试",
                                        periods: [60, 30], minutes: 0, allowLong: false, allowShort: true,
                                        enabled: false, isBreakout: true, startTime: "16:00", endTime: "05:00")
        let result = try await api.preview(breakout)
        precondition(result.alarmTotal == 1 && result.silentTotal == 1 && result.total == 2)
        precondition(result.simulationSummary?.open == 1)
        let a = result.matches[0], b = result.matches[1]
        precondition(a.time == b.time && a.id != b.id && a.period == 60 && b.period == 30)
        precondition(a.kind == "alarm" && b.kind == "silent" && a.direction == "short")
        precondition(a.simulation?.status == .untouched && b.simulation == nil)
        precondition(a.traces[0].s5 == a.value && b.traces[0].s5 == b.value)
        precondition(result.series[30]?.contains { $0.end == b.time && $0.s5 == b.value } == true)
        let untouched = try await api.alerts()
        precondition(untouched == cleared)
        breakout.enabled = true
        breakout.periods = Array(1...60)
        let mixed = try await api.saveAlerts([rule, breakout], revision: cleared.revision)
        precondition(mixed.rules == [rule, breakout] && mixed.results[0].status == "disabled")
        precondition(mixed.results[1].traces.count == 60 && mixed.results[1].traces.allSatisfy { $0.streak == 1 })
        breakout.threshold = 0.61
        let revised = try await api.saveAlerts([rule, breakout], revision: mixed.revision, baseline: mixed.rules)
        precondition(revised.rules == [rule, breakout] && revised.results[0] == mixed.results[0])
        let saved = try await api.alerts()
        precondition(saved == revised)
        let restored = try await api.saveAlerts([rule], revision: saved.revision, baseline: saved.rules)
        precondition(restored.rules == [rule])
        let legacy = try await api.saveAlerts([rule], revision: restored.revision, modern: false)
        precondition(legacy.rules[0].version == "1.0" && !legacy.rules[0].hasSchedule)
        precondition(legacy.rules[0].periods == rule.periods && legacy.supportsBreakout == false)
        print("Mixed 1.1/2.0 edits, overnight schedule restore, same-time matches and legacy writes passed")
    }
    #endif

    private static func validatePreviewLimits() throws {
        let rule = DiagramAlertRule(id: String(repeating: "a", count: 32), name: "预警",
                                    periods: [1], minutes: 1, allowLong: true, allowShort: false, enabled: false)
        func decode(_ total: Int, _ count: Int, _ limit: Int?, legacy: Bool = false,
                    summary: [String: Int]? = nil, simulations: [[String: Any]] = [],
                    rules: [String: Any]? = nil) throws -> DiagramAlertPreview {
            var matches = [[String: Any]]()
            for i in 0..<count {
                let hour = String(format: "2025-01-07T%02d", 23 - i)
                let time = hour + ":30:00"
                let trace: [String: Any] = ["minutes": 1, "start": hour + ":29:00", "end": time,
                                            "status": "long", "l5": 0.7, "s5": 0.3]
                matches.append(["time": time, "direction": "long", "durationMinutes": 1,
                                "ongoing": false, "incomplete": false, "traces": [trace]])
                if i < simulations.count { matches[i]["simulation"] = simulations[i] }
            }
            var payload: [String: Any] = [
                "start": "2025-01-01T00:00:00", "end": "2025-01-08T00:00:00",
                "total": total, "dailyAverage": Double(total) / 7, "coveredMinutes": 10080,
                "windowMinutes": 10080, "coverage": 1, "matches": matches, "points": []
            ]
            if let limit { payload["matchLimit"] = limit }
            if let summary { payload["simulationSummary"] = summary }
            if let rules { payload["simulationRules"] = rules }
            return try DiagramAlertPreview.decode(JSONSerialization.data(withJSONObject: payload), rule: rule, legacy: legacy)
        }
        for (total, count, limit) in [(14, 14, 20), (30, 20, 20), (30, 21, 21), (5, 1, 1), (0, 0, 10080)] {
            let result = try decode(total, count, limit)
            precondition(result.matches.count == count && result.matchLimit == limit && result.total == total)
        }
        for limit in [nil, 10] as [Int?] {
            let old = try decode(14, 10, limit, legacy: true)
            precondition(old.matches.count == 10 && old.matchLimit == 10)
        }
        precondition((try? decode(14, 14, 20, legacy: true)) == nil)
        precondition((try? decode(14, 10, 20, legacy: true)) == nil)
        precondition((try? decode(14, 10, nil)) == nil)
        precondition((try? decode(14, 10, 20)) == nil)
        precondition((try? decode(21, 21, 20)) == nil)
        precondition((try? decode(0, 0, 0)) == nil)
        precondition((try? decode(0, 0, 10081)) == nil)

        // Week-wide counts need not equal the counts in the limited list.
        let summary = ["takeProfit": 2, "liquidation": 1, "open": 1, "pending": 1, "missing": 1, "ambiguous": 1]
        let simulations: [[String: Any]] = [
            ["status": "pending", "entryPrice": NSNull(), "exitTime": NSNull()],
            ["status": "open", "entryPrice": 45000, "takeProfitPrice": 46000, "liquidationPrice": 44410.47],
            ["status": "ambiguous", "exitTime": "2025-01-07T21:30:00", "exitHigh": 46200, "exitLow": 44400],
            ["status": "missing", "missingTime": "2025-01-07T20:31:00"],
            ["status": "liquidation", "exitTime": "2025-01-07T19:30:00"],
            ["status": "takeProfit", "exitTime": "2025-01-07T19:45:00"]
        ]
        let sample = try decode(7, 6, 6, summary: summary, simulations: simulations)
        precondition(sample.simulationRules?.long.entryPrice == .high)
        precondition(sample.simulationRules?.long.liquidationFormula == "P × (45/46)^0.6")
        let customRules: [String: Any] = [
            "version": "1.0", "ruleType": "priceRatio",
            "long": ["entryPrice": "open", "takeProfitNumerator": 47.5,
                     "takeProfitDenominator": 46.5, "liquidationExponent": 0.75] as [String: Any],
            "short": ["entryPrice": "high", "takeProfitNumerator": 45.5,
                      "takeProfitDenominator": 46.5, "liquidationExponent": 0.4] as [String: Any]
        ]
        let custom = try decode(7, 6, 6, summary: summary, simulations: simulations, rules: customRules)
        let long = custom.simulationRules?.side(isLong: true)
        precondition(long?.entryPrice == .opening && long?.takeProfitFormula == "P × 47.5/46.5")
        precondition(long?.liquidationFormula == "P × (46.5/47.5)^0.75")
        precondition(custom.simulationRules?.side(isLong: false).entryPrice == .high)
        for key in ["version", "ruleType"] {
            var unsupported = customRules
            unsupported[key] = "unknown"
            precondition((try? decode(7, 6, 6, summary: summary, rules: unsupported)) == nil)
        }
        for key in ["entryPrice", "takeProfitNumerator", "takeProfitDenominator", "liquidationExponent"] {
            var invalid = customRules
            var side = customRules["long"] as! [String: Any]
            side[key] = 0
            if key == "entryPrice" { side[key] = "close" }
            invalid["long"] = side
            precondition((try? decode(7, 6, 6, summary: summary, rules: invalid)) == nil)
        }
        precondition(sample.simulationSummary?[.takeProfit] == 2)
        precondition(sample.matches.compactMap { $0.simulation?.status } ==
                     [.pending, .untouched, .ambiguous, .missing, .liquidation, .takeProfit])
        precondition(sample.matches[0].simulation?.entryPrice == nil)
        precondition(sample.matches[1].simulation?.liquidationPrice == 44410.47)
        precondition(sample.matches[2].simulation?.exitTime == sample.matches[2].time)
        precondition((try? decode(8, 6, 6, summary: summary)) == nil)
        precondition((try? decode(1, 1, 1, simulations: [["status": "unknown"]])) == nil)
        precondition((try? decode(1, 1, 1, simulations: [["status": "open", "entryPrice": -1]])) == nil)
        precondition((try? decode(1, 1, 1, simulations: [
            ["status": "missing", "missingTime": "2025-01-07T23:29:00"]
        ])) == nil)
    }

    private static func validateBreakouts() throws {
        var trend = DiagramAlertRule(id: String(repeating: "a", count: 32), name: "持续同向",
                                    periods: [30], minutes: 20, allowLong: true, allowShort: false,
                                    enabled: true, isTimedTrend: true)
        precondition(trend.startTime == "06:00" && trend.endTime == "22:00" && trend.validSchedule)
        let single = trend
        trend.allowShort = true
        precondition(trend.retainsDualDirection(from: [trend]) && !trend.retainsDualDirection(from: [single]))
        trend.startTime = "00:00"
        trend.endTime = "23:59"
        precondition(trend.windowLabel == "全天")
        let fullDay = try JSONDecoder().decode(DiagramAlertRule.self, from: JSONEncoder().encode(trend))
        precondition(fullDay == trend && fullDay.version == "1.1")
        trend.startTime = "24:00"
        precondition(!trend.validSchedule)
        let json = """
        {"revision":2,"supportsBreakout":true,"supportsTimedTrend":true,"canEdit":true,"muted":false,
         "rules":[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","name":"测试","version":"2.0",
         "periods":[60],"indicator":"L5","threshold":0.6,"strongThreshold":0.7,"consecutiveCount":2,
         "startTime":"16:00","endTime":"05:00","enabled":true}],
         "results":[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","status":"alarm","delivery":"已处理",
         "traces":[{"minutes":60,"start":"2026-12-31T23:00:00","end":"2027-01-01T00:00:00",
         "l5":0.7,"s5":0.31,"streak":2,"inWindow":true,"status":"alarm"}]}]}
        """
        let snapshot = try DiagramAlertSnapshot.decode(Data(json.utf8))
        let rule = snapshot.rules[0]
        precondition(rule.isBreakout && rule.validBreakout && rule.allowLong && !rule.allowShort)
        precondition(rule.windowLabel.contains("次日") && rule.lookback(60) == 60)
        let trace = snapshot.results[0].traces[0]
        precondition(trace.inWindow == true && trace.streak == 2 && trace.breakoutLabel == "已确认")
        let encoded = try JSONEncoder().encode(rule)
        let roundTrip = try JSONDecoder().decode(DiagramAlertRule.self, from: encoded)
        precondition(rule == roundTrip)
        let wire = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        precondition(wire["version"] as? String == "2.0" && wire["indicator"] as? String == "L5")
        precondition(wire["minutes"] == nil && wire["allowLong"] == nil && wire["allowShort"] == nil)
        precondition((try? DiagramAlertRule.encoder(modern: false).encode(rule)) == nil)
        for (find, replace) in [
            ("2.0\"", "3.0\""), ("16:00", "24:00"), ("05:00", "05:60"), ("16:00", "6:00"),
            ("\"threshold\":0.6", "\"threshold\":0.7"), ("\"strongThreshold\":0.7", "\"strongThreshold\":1.2"),
            ("\"consecutiveCount\":2", "\"consecutiveCount\":169"), ("L5", "B5"),
            ("\"supportsBreakout\":true", "\"supportsBreakout\":false")
        ] {
            let invalid = json.replacingOccurrences(of: find, with: replace)
            precondition((try? DiagramAlertSnapshot.decode(Data(invalid.utf8))) == nil, replace)
        }
        print("2.0 schema, Beijing overnight schedule and numeric bounds passed")
    }

    private static func validatePayload() throws {
        let json = """
        {"revision":9,"muted":false,"canEdit":false,"error":null,
         "rules":[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","name":"示例","minutes":75,
         "periods":[60,45,30,16],"allowLong":true,"allowShort":true,"enabled":true}],
         "results":[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","status":"missing",
         "delivery":"等待完整数据","traces":[
          {"minutes":60,"end":"2025-01-02T13:00:00","start":"2025-01-02T11:45:00",
           "status":"long","l5":0.7,"s5":0.3},
          {"minutes":45,"end":"2025-01-02T12:45:00","start":"2025-01-02T11:30:00",
           "status":"cross","crossing":"2025-01-02T12:15:00.1234567","crossingValue":0.45,"l5":0.2,"s5":0.7},
          {"minutes":30,"end":"2025-01-02T13:00:00","start":"2025-01-02T11:45:00",
           "status":"missing","missing":"2025-01-02T11:30:00","l5":0.4,"s5":0.6},
          {"minutes":16,"end":"2025-01-02T12:48:00","start":"2025-01-02T11:33:00",
           "status":"missing","missing":"2025-01-02T12:48:00","l5":null,"s5":null}
         ]}]}
        """
        let snapshot = try DiagramAlertSnapshot.decode(Data(json.utf8))
        precondition(snapshot.canEdit == false)
        precondition(snapshot.rules.count == 1 && snapshot.results[0].id == snapshot.rules[0].id)
        let traces = snapshot.results[0].traces
        let end = ISO8601DateFormatter().date(from: "2025-01-02T05:00:00Z")!
        precondition(traces[0].end == end && traces[1].end == end.addingTimeInterval(-900))
        precondition(traces[1].start == end.addingTimeInterval(-5400))
        precondition(abs(end.timeIntervalSince(traces[1].crossing!) - 2699.8765433) < 0.002)
        precondition(traces[2].missing! < traces[2].start && traces[3].missing == traces[3].end)
        for (source, replacement) in [
            ("[60,45,30,16]", "[60,45,60,16]"), ("[60,45,30,16]", "[60,45,30,7]"),
            ("\"minutes\":75", "\"minutes\":0"), ("\"minutes\":60", "\"minutes\":45"),
            ("12:15:00.1234567", "11:29:59"), ("12:15:00.1234567", "12:15:00Z"),
            ("\"crossingValue\":0.45", "\"crossingValue\":1.1"),
            ("\"missing\":\"2025-01-02T11:30:00\"", "\"missing\":\"2025-01-02T11:29:00\""),
            ("\"enabled\":true", "\"enabled\":false"), ("\"status\":\"long\"", "\"status\":\"other\"")
        ] {
            let invalid = json.replacingOccurrences(of: source, with: replacement)
            precondition((try? DiagramAlertSnapshot.decode(Data(invalid.utf8))) == nil, replacement)
        }
        let empty = Data(#"{"revision":0,"muted":true,"rules":[],"results":[]}"#.utf8)
        let initial = try DiagramAlertSnapshot.decode(empty)
        precondition(initial.muted && initial.rules.isEmpty && initial.canEdit != true)
    }

    private static func checkPaths() {
        let end = Date(timeIntervalSince1970: 1_800_000_000)
        func ago(_ minutes: Int) -> Date { end.addingTimeInterval(-Double(minutes * 60)) }
        func p(_ minutes: Int, _ value: Double) -> DiagramPoint {
            DiagramPoint(end: ago(minutes), l5: value, s5: 1 - value)
        }
        func trace(_ minutes: Int, window: Int = 75, cross: Int? = nil,
                   missing: Int? = nil) -> DiagramAlertTrace {
            let status = missing != nil ? "missing" : (cross != nil ? "cross" : "long")
            return DiagramAlertTrace(minutes: minutes, end: end, start: ago(window), status: status,
                                     crossing: cross.map(ago), crossingValue: cross == nil ? nil : 0.5,
                                     missing: missing.map(ago), l5: nil, s5: nil)
        }

        let hourly = trace(60).path(in: [p(120, 0.25), p(60, 0.75), p(0, 0.875), p(-60, 0.125)])
        precondition(hourly.points == [p(0, 0.875), p(60, 0.75), p(75, 0.625)])
        precondition(hourly.hits.isEmpty) // A crossing at -90 min is outside the clipped window.

        let data = [p(90, 0.25), p(60, 0.75), p(30, 0.25), p(0, 0.75)]
        let three = trace(30, cross: 15).path(in: data)
        precondition(three.hits == [p(15, 0.5), p(45, 0.5), p(75, 0.5)])
        let two = trace(30, window: 59, cross: 15).path(in: data)
        precondition(two.hits == Array(three.hits.prefix(2)) && two.points.last?.end == ago(59))
        let touch = trace(45, cross: 45).path(in: [p(90, 0.75), p(45, 0.5), p(0, 0.75)])
        precondition(touch.hits == [p(45, 0.5)])
        let overlap = trace(30, cross: 0).path(in: [p(60, 0.75), p(30, 0.5), p(0, 0.5)])
        precondition(overlap.hits == [p(0, 0.5)])

        let interrupted = trace(30, missing: 60).path(in: data)
        precondition(interrupted.points == [p(0, 0.75), p(30, 0.25)])
        precondition(interrupted.hits == [p(15, 0.5)])
        precondition(trace(30, missing: 0).path(in: data).points.isEmpty)
        precondition(trace(30, cross: 15).path(in: Array(data.dropLast())).points.isEmpty)
        let gap = trace(30, cross: 15).path(in: [p(60, 0.75), p(0, 0.75)])
        precondition(gap.points.count == 1 && gap.hits.isEmpty)
    }
}
