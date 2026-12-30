import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// swiftc -parse-as-library iOS/TiktokOfMyself/DiagramAPI.swift iOS/Tests/DiagramAPITests.swift -o check-diagram
@main
struct DiagramAPITests {
    static func main() async throws {
        for address in ["192.168.0.104:26388", "172.16.1.2:1", "172.31.255.254:65535", "10.0.0.8:9000"] {
            let url = "http://\(address)/"
            precondition(DiagramAPI(url)?.base.absoluteString == url)
            precondition(DiagramAPI(" \(url.dropLast())\n")?.base.absoluteString == url)
        }
        let token = String(repeating: "a", count: 48)
        for invalid in [
            "http://192.168.0.1:57831/#\(token)", "http://10.0.0.1:80/#x", "http://10.0.0.1:80/?x",
            "https://10.0.0.1:80/", "http://10.0.0.1:80/data", "http://10.0.0.1:80@10.1.1.1:80",
            "http://u:p@10.0.0.1:80", "http://10.0.0.1:0", "http://10.0.0.1:65536", "http://10.0.0.1/",
            "http://10.0.0.01:80", "http://10..0.0.1:80", "http://10.0.0.256:80",
            "http://172.15.1.1:1", "http://172.32.1.1:1", "http://192.169.0.1:1",
            "http://127.0.0.1:80", "http://[::1]:80", "http://example.com:80", "http://8.8.8.8:80"
        ] { precondition(DiagramAPI(invalid) == nil, invalid) }

        let json = """
        {"now":"2026-12-30T01:07:12.1234567","hours":6,"status":"补算历史","errors":{"30":"缺数据"},
        "expected":648,"points":[
          {"minutes":2,"end":"2026-12-29T23:28:00","l5":0.19,"s5":0.81},
          {"minutes":2,"end":"2026-12-30T00:00:00","l5":0,"s5":1},
          {"minutes":3,"end":"2026-12-30T00:00:00","l5":0.88,"s5":0.12},
          {"minutes":5,"end":"2026-12-30T00:00:00","l5":0.24,"s5":0.76},
          {"minutes":2,"end":"2026-12-30T00:32:00","l5":0.56,"s5":0.44},
          {"minutes":3,"end":"2026-12-30T00:48:00","l5":0.23,"s5":0.77}
        ]}
        """
        let result = try DiagramSnapshot.decode(Data(json.utf8))
        precondition(result.status == "补算历史" && result.errors[30] == "缺数据")
        precondition(result.hours == 6 && result.count == 6 && result.expected == 648)
        let utc = ISO8601DateFormatter()
        let midnight = utc.date(from: "2026-12-29T16:00:00Z")!
        precondition(abs(result.now.timeIntervalSince(midnight) - 4032.1234567) < 0.002)
        precondition(result.series[2]?[1] == DiagramPoint(end: midnight, l5: 0, s5: 1))
        precondition(result.series[16] == result.series[2]) // No synthetic point at 00:16.
        precondition(result.series[32] == result.series[2])
        precondition(result.series[18]?.count == 1 && result.series[24] == result.series[3])
        precondition(result.series[36]?.count == 1 && result.series[48] == result.series[3])
        precondition(result.series[40] == result.series[5] && result.series[45] == result.series[5])
        precondition(result.series[30]?.isEmpty == true)
        for (source, replacement) in [
            ("23:28:00", "23:29:00"), ("23:28:00", "18:28:00"), ("00:32:00", "01:08:00"),
            ("00:32:00", "00:00:00"), ("00:32:00", "00:32:00Z"), ("0.56", "1.1"),
            ("0.44", "-1"), ("\"minutes\":5", "\"minutes\":7"), ("\"hours\":6", "\"hours\":169"),
            ("\"expected\":648", "\"expected\":1"), ("\"points\":", "\"other\":")
        ] {
            let invalid = json.replacingOccurrences(of: source, with: replacement)
            precondition((try? DiagramSnapshot.decode(Data(invalid.utf8))) == nil, replacement)
        }
        try await addressReuse(json: json, snapshot: result)
        try fullWeek()
        print("Diagram URL, previous service, Beijing time, gap, sampling and full-week checks passed")
    }

    // Isolated preferences and an injected transport. No request leaves the test process.
    private static func addressReuse(json: String, snapshot: DiagramSnapshot) async throws {
        let suite = "diagram-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let old = DiagramAPI("http://10.0.0.7:9000/")!
        let replacement = DiagramAPI("http://10.0.0.8:9000/")!
        let empty = """
        {"now":"2026-12-30T01:07:12","hours":6,"status":"加载中","errors":{},"expected":648,"points":[]}
        """
        let loading = try DiagramSnapshot.decode(Data(empty.utf8))
        old.rememberIfValid(loading, in: defaults)
        let absent = await DiagramAPI.previousIfOnline(in: defaults) { _ in
            preconditionFailure("No probe without a verified address")
        }
        precondition(absent == nil)

        old.rememberIfValid(snapshot, in: defaults)
        replacement.rememberIfValid(loading, in: defaults)
        func probe(_ body: String, status: Int = 200, type: String = "application/json; charset=utf-8",
                   redirected: Bool = false) async -> URL? {
            let service = await DiagramAPI.previousIfOnline(in: defaults) { request in
                precondition(request.httpMethod == "GET" && request.url == old.base.appending(path: "data"))
                precondition(request.timeoutInterval == 3 && request.cachePolicy == .reloadIgnoringLocalCacheData)
                let url = redirected ? replacement.base.appending(path: "data") : request.url!
                let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                               headerFields: ["Content-Type": type])!
                return (Data(body.utf8), response)
            }
            return service?.base
        }
        let online = await probe(json)
        precondition(online == old.base)
        let timeout = await DiagramAPI.previousIfOnline(in: defaults) { _ in throw URLError(.timedOut) }
        precondition(timeout == nil)
        let failed = [await probe(json, status: 404), await probe(json, status: 302),
                      await probe(json, redirected: true), await probe(json, type: "text/html"),
                      await probe("{}"), await probe(empty), await probe(json.replacingOccurrences(of: "0.56", with: "2.5"))]
        precondition(failed.allSatisfy { $0 == nil })
        let recovered = await probe(json)
        precondition(recovered == old.base)

        replacement.rememberIfValid(snapshot, in: defaults)
        let changed = await DiagramAPI.previousIfOnline(in: defaults) { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json"])!
            return (Data(json.utf8), response)
        }
        precondition(changed?.base == replacement.base)
    }

    private static func fullWeek() throws {
        var rows: [String] = []
        for minute in 0..<(7 * 1440) {
            let stamp = String(format: "2026-12-%02dT%02d:%02d:00", 24 + minute / 1440,
                               minute / 60 % 24, minute % 60)
            for period in DiagramPeriods.base where minute % period == 0 {
                rows.append("""
                {"minutes":\(period),"end":"\(stamp)","l5":0.\(period),"s5":0.1234}
                """)
            }
        }
        let json = """
        {"now":"2026-12-30T23:59:00","hours":168,"status":"ok","errors":{},
         "expected":18144,"points":[\(rows.joined(separator: ","))]}
        """
        let result = try DiagramSnapshot.decode(Data(json.utf8))
        precondition(result.count == 18144 && result.series.count == 19)
        for period in DiagramPeriods.all {
            let samples = result.series[period]!
            precondition(samples.count == 7 * 1440 / period)
            let source = DiagramPeriods.sources[period] ?? period
            precondition(samples.first == result.series[source]?.first)
            precondition(samples[1].end.timeIntervalSince(samples[0].end) == Double(period * 60))
        }
    }
}
