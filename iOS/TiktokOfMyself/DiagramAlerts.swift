import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension DiagramAPI {
    // Phones only read the desktop monitor's results. Keep its request independent of /data.
    func alerts() async throws -> DiagramAlertSnapshot {
        let url = base.appending(path: "alerts")
        let (data, response) = try await Self.session.data(from: url)
        guard response.url == url, (response as? HTTPURLResponse)?.statusCode == 200,
              response.mimeType == "application/json" else { throw URLError(.badServerResponse) }
        return try DiagramAlertSnapshot.decode(data)
    }
}

struct DiagramAlertSnapshot: Decodable, Equatable {
    let revision: Int64
    let rules: [DiagramAlertRule]
    let results: [DiagramAlertResult]
    let muted: Bool
    let error: String?

    static func decode(_ data: Data) throws -> DiagramAlertSnapshot {
        guard data.count <= 512 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            return try DiagramSnapshot.beijing(text)
        }
        let snapshot = try decoder.decode(Self.self, from: data)
        let rules = snapshot.rules, results = snapshot.results
        guard snapshot.revision >= 0, rules.count <= 12, results.count == rules.count,
              Set(rules.map(\.id)).count == rules.count else { throw URLError(.cannotParseResponse) }

        for rule in rules {
            guard rule.id.utf8.count == 32, rule.id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  !rule.name.isEmpty, rule.name.utf16.count <= 30,
                  (1...10080).contains(rule.minutes), rule.allowLong || rule.allowShort,
                  !rule.periods.isEmpty, rule.periods.count <= DiagramPeriods.all.count,
                  rule.periods.allSatisfy({ DiagramPeriods.all.contains($0) }),
                  Set(rule.periods).count == rule.periods.count,
                  let result = results.first(where: { $0.id == rule.id }) else {
                throw URLError(.cannotParseResponse)
            }
            if rule.enabled {
                guard ["long", "short", "neutral", "missing"].contains(result.status),
                      result.traces.count == rule.periods.count,
                      Set(result.traces.map(\.minutes)) == Set(rule.periods),
                      result.traces.allSatisfy({ $0.isValid(lookback: rule.minutes) })
                else { throw URLError(.cannotParseResponse) }
            } else if result.status != "disabled" || !result.traces.isEmpty {
                throw URLError(.cannotParseResponse)
            }
        }
        return snapshot
    }
}

struct DiagramAlertRule: Identifiable, Decodable, Equatable {
    let id, name: String
    let periods: [Int]
    let minutes: Int
    let allowLong, allowShort, enabled: Bool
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

    fileprivate func isValid(lookback: Int) -> Bool {
        let step = TimeInterval(minutes * 60)
        let local = end.timeIntervalSince1970 + 8 * 3600
        guard local.truncatingRemainder(dividingBy: step) == 0,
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
        guard let oldest = points.last, crossing != nil || missing != nil else {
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
