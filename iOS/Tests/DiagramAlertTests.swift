import Foundation

// DIAGRAM_FIXTURE uses only the local simulator service. No real notifications are sent.
@main
struct DiagramAlertTests {
    static func main() async throws {
        try validatePayload()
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
        precondition(view.canEdit == true && view.rules.count == 1)
        var rule = view.rules[0]
        var draft = rule
        draft.minutes = 59
        draft.periods = Array(1...60)
        draft.allowLong = false
        draft.allowShort = true
        draft.enabled = false
        let trial = try await api.preview(draft)
        precondition(trial.total == 2 && trial.matches.count == 2 && trial.coverage == 0.9375)
        precondition(trial.matches[0].time > trial.matches[1].time)
        precondition(trial.matches[0].direction == "short" && trial.matches[0].durationMinutes == 36)
        precondition(trial.matches[0].traces.count == 60 && trial.averageMinutes == 26.5)
        for trace in trial.matches[0].traces {
            precondition(trace.end.timeIntervalSince(trace.start) == 59 * 60)
            precondition(trial.series[trace.minutes]!.contains { $0.end == trace.end && $0.s5 > $0.l5 })
        }
        let afterTrial = try await api.alerts()
        precondition(view == afterTrial)
        print("Unsaved, disabled preview with all 60 periods and unchanged server rules passed")
        rule.name = "测试做空"
        rule.allowLong = false
        rule.allowShort = true
        rule.minutes = 59
        rule.periods = Array(1...60)
        rule.enabled = false
        let next = try await api.saveAlerts([rule], revision: view.revision)
        precondition(next.canEdit == true && next.revision == view.revision + 1 && next.rules == [rule])
        let reloaded = try await api.alerts()
        precondition(reloaded == next)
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
    }
    #endif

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
