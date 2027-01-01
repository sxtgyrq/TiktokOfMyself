import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum DiagramEditError: LocalizedError {
    case readOnly, conflict, message(String)

    var errorDescription: String? {
        switch self {
        case .readOnly: return "当前仅可查看，请确认监测电脑已更新并开启局域网模式。"
        case .conflict: return "预警设置已在其他设备更新。请重置并核对最新设置后再保存。"
        case .message(let text): return text
        }
    }
}

extension DiagramAPI {
    private struct Edit: Encodable {
        let revision: Int64
        let rules: [DiagramAlertRule]
        let scope: String?
    }
    private struct Problem: Decodable { let error: String }
    private enum PreviewError: Error { case tryLegacy }

    private func alertRequest(_ path: String, body: Data? = nil, version: String = "3") async throws -> Data {
        let url = base.appending(path: path).appending(queryItems: [URLQueryItem(name: "v", value: version)])
        var request = URLRequest(url: url)
        request.setValue("1", forHTTPHeaderField: "X-Diagram-Alert")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.timeoutInterval = 25
        }
        let preview = path == "alerts/preview"
        let (data, response) = try await (preview ? Self.previewSession : Self.session).data(for: request)
        if response.url == url, let status = (response as? HTTPURLResponse)?.statusCode {
            if version == "6", body == nil, [403, 404].contains(status) { throw PreviewError.tryLegacy }
            // Earlier monitors reject a newer query version before decoding the draft.
            if preview, version == "4", status == 403 || status == 404 { throw PreviewError.tryLegacy }
            if preview, status == 404 {
                throw DiagramEditError.message("请先将监测电脑更新到支持「查找匹配位置」的版本。")
            }
        }
        guard response.url == url, let http = response as? HTTPURLResponse,
              http.mimeType == "application/json" else { throw URLError(.badServerResponse) }
        if http.statusCode == 409 && path == "alerts" { throw DiagramEditError.conflict }
        if http.statusCode == 403 { throw DiagramEditError.readOnly }
        guard http.statusCode == 200 else {
            let problem = try? JSONDecoder().decode(Problem.self, from: data)
            if preview, http.statusCode == 422 {
                throw DiagramEditError.message(problem?.error ?? "电脑未接受试算参数，请检查模拟规则。")
            }
            throw DiagramEditError.message(problem?.error ?? "电脑未接受请求，请检查服务版本和网络。")
        }
        return data
    }

    func alerts() async throws -> DiagramAlertSnapshot {
        // Older servers may return a filtered 200 response to an unknown version.
        // Never edit that partial view or silently retry a mutation as a legacy write.
        do {
            let data = try await alertRequest("alerts", version: "6")
            struct Capabilities: Decodable { let supportsBreakout, supportsTimedTrend: Bool? }
            let capabilities = try JSONDecoder().decode(Capabilities.self, from: data)
            if capabilities.supportsBreakout == true && capabilities.supportsTimedTrend == true {
                return try DiagramAlertSnapshot.decode(data)
            }
        } catch PreviewError.tryLegacy {}
        try Task.checkCancellation()
        return try DiagramAlertSnapshot.decode(try await alertRequest("alerts"))
    }

    func saveAlerts(_ rules: [DiagramAlertRule], revision: Int64, modern: Bool = true,
                    baseline: [DiagramAlertRule]? = nil) async throws -> DiagramAlertSnapshot {
        let onlyBreakouts = modern && DiagramAlertRule.onlyBreakoutsChanged(from: baseline, to: rules)
        guard rules.allSatisfy({ $0.allowLong != $0.allowShort || (modern && $0.retainsDualDirection(from: baseline)) }) else {
            throw DiagramEditError.message("每条规则只能选做多或做空。")
        }
        guard rules.allSatisfy({ $0.validSchedule && (!$0.isBreakout || (modern && $0.validBreakout)) }) else {
            throw DiagramEditError.message("请检查推送时段、突破参数及电脑端版本。")
        }
        let edit = Edit(revision: revision, rules: rules, scope: onlyBreakouts ? "2.0" : nil)
        let body = try DiagramAlertRule.encoder(modern: modern).encode(edit)
        let data = try await alertRequest("alerts", body: body, version: modern ? "6" : "3")
        return try DiagramAlertSnapshot.decode(data)
    }

    func testAlertSound(modern: Bool = true) async throws {
        _ = try await alertRequest("alerts/test", body: Data("{}".utf8), version: modern ? "6" : "3")
    }

    func preview(_ rule: DiagramAlertRule, modern: Bool = true) async throws -> DiagramAlertPreview {
        guard rule.allowLong != rule.allowShort, !rule.periods.isEmpty, rule.validSchedule,
              rule.isBreakout ? (modern && rule.validBreakout) : (1...10080).contains(rule.minutes),
              rule.periods.allSatisfy({ DiagramPeriods.all.contains($0) }) else {
            throw DiagramEditError.message("请检查预警参数、监测周期及电脑端版本。")
        }
        let body = try DiagramAlertRule.encoder(modern: modern).encode(["rule": rule])
        let data: Data
        let legacy: Bool
        do {
            data = try await alertRequest("alerts/preview", body: body, version: modern ? "6" : "4")
            legacy = false
        } catch PreviewError.tryLegacy {
            try Task.checkCancellation()
            data = try await alertRequest("alerts/preview", body: body)
            legacy = true
        }
        try Task.checkCancellation()
        return try DiagramAlertPreview.decode(data, rule: rule, legacy: legacy)
    }
}

/// Read-only snapshot for one draft. The monitor makes every alert decision;
/// the client only aligns its raw scores for plotting.
struct DiagramAlertPreview {
    // These hypothetical prices and outcomes come only from the monitor's replay.
    struct SimulationRules: Decodable {
        struct Side: Decodable {
            enum Entry: String, Decodable {
                case high, low, opening = "open"

                var title: String {
                    switch self {
                    case .high: return "最高价"
                    case .low: return "最低价"
                    case .opening: return "开盘价"
                    }
                }
            }

            let entryPrice: Entry
            let takeProfitNumerator, takeProfitDenominator, liquidationExponent: Decimal

            var valid: Bool {
                [takeProfitNumerator, takeProfitDenominator, liquidationExponent]
                    .allSatisfy { $0.isFinite && $0 > 0 }
            }
            var takeProfitFormula: String { "P × \(takeProfitNumerator)/\(takeProfitDenominator)" }
            var liquidationFormula: String {
                "P × (\(takeProfitDenominator)/\(takeProfitNumerator))^\(liquidationExponent)"
            }
        }

        let version, ruleType: String
        let long, short: Side

        func side(isLong: Bool) -> Side { isLong ? long : short }

        // Only the first v4 monitors returned simulation results without the rule snapshot.
        static let original = Self(
            version: "1.0", ruleType: "priceRatio",
            long: Side(entryPrice: .high, takeProfitNumerator: 46, takeProfitDenominator: 45,
                       liquidationExponent: Decimal(6) / 10),
            short: Side(entryPrice: .low, takeProfitNumerator: 45, takeProfitDenominator: 46,
                        liquidationExponent: Decimal(6) / 10)
        )
    }

    enum Outcome: String, Decodable, CaseIterable {
        case takeProfit, liquidation, untouched = "open", pending, missing, ambiguous
    }

    struct SimulationSummary: Decodable {
        let takeProfit, liquidation, open, pending, missing, ambiguous: Int

        subscript(outcome: Outcome) -> Int {
            switch outcome {
            case .takeProfit: return takeProfit
            case .liquidation: return liquidation
            case .untouched: return open
            case .pending: return pending
            case .missing: return missing
            case .ambiguous: return ambiguous
            }
        }
    }

    struct Simulation: Decodable {
        let status: Outcome
        let entryPrice, takeProfitPrice, liquidationPrice: Double?
        let exitTime, missingTime: Date?
        let exitHigh, exitLow: Double?
    }

    struct Match: Decodable, Identifiable {
        struct ID: Hashable {
            let time: Date
            let period: Int?
        }
        var id: ID { ID(time: time, period: period) }
        let time: Date
        let direction: String
        let period: Int?
        let kind: String?
        let value: Double?
        let durationMinutes: Int
        let ongoing, incomplete: Bool
        let traces: [DiagramAlertTrace]
        let simulation: Simulation?
    }

    private struct Payload: Decodable {
        struct Sample: Decodable {
            let minutes: Int
            let end: Date
            let l5, s5: Double
        }
        let start, end: Date
        let total: Int
        let silentTotal, alarmTotal: Int?
        let matchLimit: Int?
        let simulationRules: SimulationRules?
        let simulationSummary: SimulationSummary?
        let dailyAverage: Double
        let shortestMinutes, longestMinutes, averageMinutes: Double?
        let coveredMinutes, windowMinutes: Int
        let coverage: Double
        let matches: [Match]
        let points: [Sample]
    }

    let start, end: Date
    let total, matchLimit: Int
    let silentTotal, alarmTotal: Int?
    let simulationRules: SimulationRules?
    let simulationSummary: SimulationSummary?
    let dailyAverage: Double
    let shortestMinutes, longestMinutes, averageMinutes: Double?
    let coveredMinutes, windowMinutes: Int
    let coverage: Double
    let matches: [Match]
    let series: [Int: [DiagramPoint]]

    static func decode(_ data: Data, rule: DiagramAlertRule, legacy: Bool = false) throws -> Self {
        guard data.count <= 12 * 1024 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            try DiagramSnapshot.beijing(decoder.singleValueContainer().decode(String.self))
        }
        let p: Payload
        do {
            p = try decoder.decode(Payload.self, from: data)
        } catch DecodingError.dataCorrupted(let context) where context.codingPath.first?.stringValue == "simulationRules" {
            throw DiagramEditError.message("无法识别电脑返回的模拟规则，请检查规则或更新独映。")
        }
        let invalid = URLError(.cannotParseResponse)
        // Only old v3 monitors may omit the limit. v4 always supplies the current setting.
        let limit = p.matchLimit ?? (legacy ? 10 : 0)
        guard p.windowMinutes == 10080, p.end.timeIntervalSince(p.start) == 604800,
              (0...p.windowMinutes).contains(p.coveredMinutes), (0...1).contains(p.coverage),
              (1...p.windowMinutes).contains(limit), !legacy || limit == 10,
              (0...(p.windowMinutes * (rule.isBreakout ? rule.periods.count : 1))).contains(p.total),
              p.matches.count == min(p.total, limit),
              p.dailyAverage >= 0, rule.isBreakout ? rule.validBreakout : (1...10080).contains(rule.minutes),
              !rule.periods.isEmpty, rule.allowLong != rule.allowShort,
              Set(rule.periods).count == rule.periods.count,
              rule.periods.allSatisfy({ DiagramPeriods.all.contains($0) }) else { throw invalid }
        if rule.isBreakout {
            guard !legacy, let silent = p.silentTotal, let alarm = p.alarmTotal,
                  (0...p.total).contains(silent), alarm == p.total - silent,
                  p.matches.filter({ $0.kind == "silent" }).count <= silent,
                  p.matches.filter({ $0.kind == "alarm" }).count <= alarm else { throw invalid }
        }
        var rules = p.simulationRules
        if let supplied = rules {
            guard supplied.version == "1.0", supplied.ruleType == "priceRatio",
                  supplied.long.valid, supplied.short.valid else {
                throw DiagramEditError.message("电脑返回的模拟规则版本或参数不受支持，请检查规则或更新独映。")
            }
        } else if !legacy && (p.simulationSummary != nil || p.matches.contains(where: { $0.simulation != nil })) {
            rules = .original
        }
        if let summary = p.simulationSummary {
            let counts = Outcome.allCases.map { summary[$0] }
            guard counts.allSatisfy({ (0...p.total).contains($0) }),
                  counts.reduce(0, +) == (rule.isBreakout ? (p.alarmTotal ?? 0) : p.total) else { throw invalid }
        }
        var previous = p.end.addingTimeInterval(60)
        var identities = Set<Match.ID>()
        for match in p.matches {
            guard match.time >= p.start, match.time <= previous, match.time <= p.end,
                  identities.insert(match.id).inserted,
                  match.direction == (rule.allowLong ? "long" : "short"),
                  (0...p.windowMinutes).contains(match.durationMinutes) else { throw invalid }
            if rule.isBreakout {
                guard let period = match.period, rule.periods.contains(period),
                      match.kind == "silent" || match.kind == "alarm",
                      match.kind == "alarm" || match.simulation == nil,
                      let value = match.value, (0...1).contains(value),
                      match.traces.count == 1, let trace = match.traces.first,
                      trace.minutes == period, trace.end == match.time,
                      trace.isValidBreakout(rule) else { throw invalid }
            } else {
                guard match.time < previous, match.traces.count == rule.periods.count,
                      Set(match.traces.map(\.minutes)) == Set(rule.periods),
                      match.traces.allSatisfy({
                          $0.status == match.direction && $0.isValid(lookback: rule.minutes) &&
                          $0.end <= match.time && match.time.timeIntervalSince($0.end) < Double($0.minutes * 60)
                      }) else { throw invalid }
            }
            if let s = match.simulation {
                let prices = [s.entryPrice, s.takeProfitPrice, s.liquidationPrice, s.exitHigh, s.exitLow]
                guard prices.compactMap({ $0 }).allSatisfy({ $0.isFinite && $0 > 0 }),
                      [s.exitTime, s.missingTime].compactMap({ $0 }).allSatisfy({
                          $0 >= match.time && $0 <= p.end
                      }) else { throw invalid }
                if let high = s.exitHigh, let low = s.exitLow, low > high { throw invalid }
            }
            previous = match.time
        }

        // The first match may need up to a week of preceding samples plus
        // two alignment steps. Keep this separate from the live 168 h limit.
        let hours = 341
        let lower = p.end.addingTimeInterval(-Double(hours * 3600))
        var series = Dictionary(uniqueKeysWithValues: DiagramPeriods.base.map { ($0, [DiagramPoint]()) })
        for sample in p.points {
            guard DiagramPeriods.base.contains(sample.minutes), sample.end > lower, sample.end <= p.end,
                  (0...1).contains(sample.l5), (0...1).contains(sample.s5),
                  DiagramPeriods.isAligned(sample.end, minutes: sample.minutes),
                  (series[sample.minutes]?.last?.end ?? lower) < sample.end else { throw invalid }
            series[sample.minutes, default: []].append(DiagramPoint(end: sample.end, l5: sample.l5, s5: sample.s5))
        }
        DiagramPeriods.addExtras(to: &series, start: lower, hours: hours)
        return Self(start: p.start, end: p.end, total: p.total, matchLimit: limit,
                    silentTotal: p.silentTotal, alarmTotal: p.alarmTotal,
                    simulationRules: rules, simulationSummary: p.simulationSummary, dailyAverage: p.dailyAverage,
                    shortestMinutes: p.shortestMinutes, longestMinutes: p.longestMinutes,
                    averageMinutes: p.averageMinutes, coveredMinutes: p.coveredMinutes,
                    windowMinutes: p.windowMinutes, coverage: p.coverage, matches: p.matches, series: series)
    }
}

struct DiagramAlertSnapshot: Decodable, Equatable {
    let revision: Int64
    let rules: [DiagramAlertRule]
    let results: [DiagramAlertResult]
    let muted: Bool
    let canEdit: Bool?
    let error: String?
    let supportsBreakout: Bool?
    let supportsTimedTrend: Bool?

    static func decode(_ data: Data) throws -> DiagramAlertSnapshot {
        guard data.count <= 1024 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            return try DiagramSnapshot.beijing(text)
        }
        let snapshot = try decoder.decode(Self.self, from: data)
        let rules = snapshot.rules, results = snapshot.results
        let breakoutCount = rules.filter(\.isBreakout).count
        guard snapshot.revision >= 0, breakoutCount <= 12, rules.count - breakoutCount <= 12,
              breakoutCount == 0 || snapshot.supportsBreakout == true, results.count == rules.count,
              Set(rules.map(\.id)).count == rules.count else { throw URLError(.cannotParseResponse) }

        for rule in rules {
            guard rule.id.utf8.count == 32, rule.id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  !rule.name.isEmpty, rule.name.utf16.count <= 30,
                  rule.isBreakout ? rule.validBreakout : (1...10080).contains(rule.minutes),
                  rule.validSchedule, rule.allowLong || rule.allowShort,
                  !rule.periods.isEmpty, rule.periods.count <= DiagramPeriods.all.count,
                  rule.periods.allSatisfy({ DiagramPeriods.all.contains($0) }),
                  Set(rule.periods).count == rule.periods.count,
                  let result = results.first(where: { $0.id == rule.id }) else {
                throw URLError(.cannotParseResponse)
            }
            if rule.enabled {
                let statuses = rule.isBreakout ? DiagramAlertTrace.breakoutStates : ["long", "short", "neutral", "missing"]
                guard statuses.contains(result.status),
                      result.traces.count == rule.periods.count,
                      Set(result.traces.map(\.minutes)) == Set(rule.periods),
                      result.traces.allSatisfy({ rule.isBreakout ? $0.isValidBreakout(rule) : $0.isValid(lookback: rule.minutes) })
                else { throw URLError(.cannotParseResponse) }
            } else if result.status != "disabled" || !result.traces.isEmpty {
                throw URLError(.cannotParseResponse)
            }
        }
        return snapshot
    }
}

struct DiagramAlertRule: Identifiable, Codable, Equatable {
    var id, name: String
    var periods: [Int]
    var minutes: Int
    var allowLong, allowShort, enabled: Bool
    var isBreakout = false
    var threshold = 0.6, strongThreshold = 0.7
    var consecutiveCount = 2
    var startTime = "06:00", endTime = "22:00"
    var isTimedTrend = false

    var version: String { isBreakout ? "2.0" : (isTimedTrend ? "1.1" : "1.0") }
    var hasSchedule: Bool { isTimedTrend || isBreakout }
    var validSchedule: Bool { !hasSchedule || (Self.validTime(startTime) && Self.validTime(endTime)) }
    var isHistoricalDual: Bool { isTimedTrend && allowLong && allowShort }
    func retainsDualDirection(from baseline: [Self]?) -> Bool {
        isHistoricalDual && baseline?.contains(where: { $0.id == id && $0.isHistoricalDual }) == true
    }
    var indicator: String { allowLong ? "L5" : "S5" }
    var validBreakout: Bool {
        threshold > 0 && threshold < strongThreshold && strongThreshold <= 1 &&
        (1...168).contains(consecutiveCount) && validSchedule
    }
    var windowLabel: String {
        if startTime == "00:00" && endTime == "23:59" { return "全天" }
        return startTime + " – " + (startTime > endTime ? "次日 " : "") + endTime
    }
    func lookback(_ period: Int) -> Int {
        isBreakout ? max(1, consecutiveCount - 1) * period : minutes
    }
    static func onlyBreakoutsChanged(from baseline: [Self]?, to rules: [Self]) -> Bool {
        guard let baseline, baseline.contains(where: \.isBreakout) || rules.contains(where: \.isBreakout) else {
            return false
        }
        return baseline.filter { !$0.isBreakout } == rules.filter { !$0.isBreakout }
    }
    private static func validTime(_ text: String) -> Bool {
        let fields = text.split(separator: ":", omittingEmptySubsequences: false)
        guard fields.count == 2, fields.allSatisfy({ $0.utf8.count == 2 && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let h = Int(fields[0]), let m = Int(fields[1]) else { return false }
        return h < 24 && m < 60
    }
}

// Keep the two JSON schemas disjoint. In particular, no trend lookback or
// direction flags can leak into a 2.0 draft, even during a mixed-rule save.
extension DiagramAlertRule {
    private enum Key: String, CodingKey {
        case version, id, name, periods, enabled, minutes, allowLong, allowShort
        case indicator, threshold, consecutiveCount, strongThreshold, startTime, endTime
    }
    private static let legacy = CodingUserInfoKey(rawValue: "legacyDiagramRules")!

    static func encoder(modern: Bool) -> JSONEncoder {
        let encoder = JSONEncoder()
        if !modern { encoder.userInfo[legacy] = true }
        return encoder
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        let version = try c.decodeIfPresent(String.self, forKey: .version) ?? "1.0"
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        periods = try c.decode([Int].self, forKey: .periods)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        switch version {
        case "1.0", "1.1":
            isTimedTrend = version == "1.1"
            minutes = try c.decode(Int.self, forKey: .minutes)
            allowLong = try c.decode(Bool.self, forKey: .allowLong)
            allowShort = try c.decode(Bool.self, forKey: .allowShort)
        case "2.0":
            isBreakout = true
            let series = try c.decode(String.self, forKey: .indicator)
            guard series == "L5" || series == "S5" else { throw URLError(.cannotParseResponse) }
            allowLong = series == "L5"
            allowShort = series == "S5"
            minutes = 0
            threshold = try c.decode(Double.self, forKey: .threshold)
            strongThreshold = try c.decode(Double.self, forKey: .strongThreshold)
            consecutiveCount = try c.decode(Int.self, forKey: .consecutiveCount)
        default:
            throw DiagramEditError.message("预警规则版本不受支持，请更新独映。")
        }
        if hasSchedule {
            startTime = try c.decode(String.self, forKey: .startTime)
            endTime = try c.decode(String.self, forKey: .endTime)
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        if encoder.userInfo[Self.legacy] == nil {
            try c.encode(version, forKey: .version)
            if hasSchedule {
                try c.encode(startTime, forKey: .startTime)
                try c.encode(endTime, forKey: .endTime)
            }
        } else if isBreakout { throw DiagramEditError.readOnly }
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(periods, forKey: .periods)
        try c.encode(enabled, forKey: .enabled)
        if isBreakout {
            try c.encode(indicator, forKey: .indicator)
            try c.encode(threshold, forKey: .threshold)
            try c.encode(strongThreshold, forKey: .strongThreshold)
            try c.encode(consecutiveCount, forKey: .consecutiveCount)
        } else {
            try c.encode(minutes, forKey: .minutes)
            try c.encode(allowLong, forKey: .allowLong)
            try c.encode(allowShort, forKey: .allowShort)
        }
    }
}

struct DiagramAlertResult: Decodable, Equatable {
    let id, status, delivery: String
    let traces: [DiagramAlertTrace]
}

struct DiagramTracePath: Equatable {
    // Both arrays run from the newest close towards the past.
    let points, hits: [DiagramPoint]
}

struct DiagramAlertTrace: Decodable, Equatable {
    let minutes: Int
    let end, start: Date
    let status: String
    let crossing: Date?
    let crossingValue: Double?
    let missing: Date?
    let l5, s5: Double?
    var streak: Int? = nil
    var inWindow: Bool? = nil

    fileprivate static let breakoutStates = ["waiting", "silent", "pending", "alarm", "missing"]

    var breakoutLabel: String {
        switch status {
        case "alarm": return "已确认"
        case "silent": return "首达 · 静音"
        case "pending": return "连续 \(streak ?? 0) 次"
        case "missing": return "缺少数据"
        default: return "等待突破"
        }
    }

    fileprivate func isValidBreakout(_ rule: DiagramAlertRule) -> Bool {
        guard Self.breakoutStates.contains(status), DiagramPeriods.isAligned(end, minutes: minutes),
              end.timeIntervalSince(start) == Double(rule.lookback(minutes) * 60),
              crossing == nil, crossingValue == nil, (streak ?? 0) >= 0,
              [l5, s5].compactMap({ $0 }).allSatisfy({ (0...1).contains($0) }) else { return false }
        return status == "missing" || (l5 != nil && s5 != nil)
    }

    fileprivate func isValid(lookback: Int) -> Bool {
        let step = TimeInterval(minutes * 60)
        guard DiagramPeriods.isAligned(end, minutes: minutes),
              end.timeIntervalSince(start) == TimeInterval(lookback * 60),
              [l5, s5, crossingValue].compactMap({ $0 }).allSatisfy({ (0...1).contains($0) })
        else { return false }

        if status == "missing" {
            // Even the endpoint just before start may be needed for interpolation.
            guard let missing, crossing == nil, crossingValue == nil else { return false }
            return missing <= end && missing > start.addingTimeInterval(-step)
                && end.timeIntervalSince(missing).truncatingRemainder(dividingBy: step) == 0
        }
        guard missing == nil, l5 != nil, s5 != nil else { return false }
        if status == "cross" {
            guard let crossing, crossingValue != nil else { return false }
            return start <= crossing && crossing <= end
        }
        return (status == "long" || status == "short") && crossing == nil && crossingValue == nil
    }

    /// Clip the plotted series to the monitor's own window. Never use a cursor, the phone
    /// clock, or a prior close in place of a missing endpoint.
    func path(in samples: [DiagramPoint]) -> DiagramTracePath {
        let step = TimeInterval(minutes * 60)
        var points: [DiagramPoint] = []
        var next = end
        for sample in samples.reversed() {
            if sample.end > end { continue }
            guard sample.end == next, sample.end != missing else { break }
            if sample.end < start, let newer = points.last {
                let f = newer.end.timeIntervalSince(start) / step
                points.append(DiagramPoint(end: start, l5: newer.l5 + f * (sample.l5 - newer.l5),
                                          s5: newer.s5 + f * (sample.s5 - newer.s5)))
                break
            }
            points.append(sample)
            if sample.end == start { break }
            next = next.addingTimeInterval(-step)
        }
        guard let oldest = points.last, streak == nil, inWindow == nil, crossing != nil || missing != nil else {
            return DiagramTracePath(points: points, hits: [])
        }

        // The host determines the first intersection using decimals. Additional markers
        // on older continuous segments are strictly visual. Missing windows have no host hit.
        var hits: [DiagramPoint] = []
        if let crossing, let value = crossingValue, crossing >= oldest.end, crossing <= end {
            hits.append(DiagramPoint(end: crossing, l5: value, s5: value))
        }
        var previous: DiagramPoint?
        for p in points {
            defer { previous = p }
            let diff = p.l5 - p.s5
            let hit: DiagramPoint
            if diff == 0 {
                if let previous, previous.l5 == previous.s5 { continue }
                hit = p
            } else if let newer = previous, diff * (newer.l5 - newer.s5) < 0 {
                let f = diff / (diff - (newer.l5 - newer.s5))
                let time = p.end.addingTimeInterval(f * newer.end.timeIntervalSince(p.end))
                let value = p.l5 + f * (newer.l5 - p.l5)
                hit = DiagramPoint(end: time, l5: value, s5: value)
            } else { continue }
            // Do not duplicate a server timestamp truncated to milliseconds by Foundation.
            if let crossing, crossing.timeIntervalSince(hit.end) <= 0.001 { continue }
            hits.append(hit)
        }
        return DiagramTracePath(points: points, hits: hits)
    }
}
