import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum DiagramPeriods {
    static let base = [1, 2, 3, 4, 5, 6, 10, 12, 15, 20, 30, 60]
    static let sources = [8: 2, 9: 3, 16: 2, 18: 3, 24: 3, 32: 2, 36: 3, 40: 5, 45: 5, 48: 3]
    static let extra = sources.keys.sorted()
    static let all = Array(1...60)
    static let cycles = all.filter { 1440 % $0 != 0 }

    // 2000-01-01 00:00:00 UTC+8. The base and daily periods also divide a whole day.
    private static let origin = Date(timeIntervalSince1970: 946_656_000)
    private static let sourceAtMinute = (0..<60).map { minute in
        base.last { minute.isMultiple(of: $0) }!
    }

    static func isAligned(_ end: Date, minutes: Int) -> Bool {
        (1...60).contains(minutes) &&
            end.timeIntervalSince(origin).truncatingRemainder(dividingBy: Double(minutes * 60)) == 0
    }

    // Use the original L5/S5 pair at each exact Beijing close. Never interpolate a gap.
    static func addExtras(to series: inout [Int: [DiagramPoint]], start: Date, hours: Int) {
        for (minutes, source) in sources {
            series[minutes] = (series[source] ?? []).filter { isAligned($0.end, minutes: minutes) }
        }

        // Index the eligible base point once per minute. A missing larger period leaves
        // an empty slot even if a shorter period closed at exactly the same time.
        let first = Int(floor(start.timeIntervalSince(origin) / 60)) + 1
        var aligned = [DiagramPoint?](repeating: nil, count: hours * 60)
        for source in base {
            for point in series[source] ?? [] {
                let minute = Int(point.end.timeIntervalSince(origin) / 60)
                if sourceAtMinute[(minute % 60 + 60) % 60] == source {
                    aligned[minute - first] = point
                }
            }
        }
        for minutes in cycles {
            let offset = (-first % minutes + minutes) % minutes
            series[minutes] = stride(from: offset, to: aligned.count, by: minutes).compactMap { aligned[$0] }
        }
    }
}

struct DiagramPoint: Equatable {
    let end: Date
    let l5, s5: Double
}

struct DiagramSnapshot {
    let now: Date
    let hours: Int
    let status: String
    let errors: [Int: String]
    let expected: Int
    let series: [Int: [DiagramPoint]]
    let count: Int

    private struct Payload: Decodable {
        let now, status: String
        let hours, expected: Int
        let errors: [Int: String]
        let points: [Sample]

        struct Sample: Decodable {
            let minutes: Int
            let end: String
            let l5, s5: Double
        }
    }

    private static let wholeSeconds = Date.ISO8601FormatStyle(timeZoneSeparator: .colon)
    private static let fractionalSeconds = Date.ISO8601FormatStyle(timeZoneSeparator: .colon,
                                                                   includingFractionalSeconds: true)

    // DiagramRunner.Now() is DateTimeKind.Unspecified in Beijing, regardless of the phone's zone.
    static func beijing(_ value: String) throws -> Date {
        let size = value.utf8.count
        if size != 19 {
            let tail = value.utf8.dropFirst(19)
            guard (21...27).contains(size), tail.first == UInt8(ascii: "."),
                  tail.dropFirst().allSatisfy({ (48...57).contains($0) }) else { throw DiagramError.invalidData }
        }
        let style = size == 19 ? wholeSeconds : fractionalSeconds
        guard let date = try? style.parse(value + "+08:00") else { throw DiagramError.invalidData }
        return date
    }

    static func decode(_ data: Data) throws -> DiagramSnapshot {
        guard data.count <= 4 * 1024 * 1024,
              let payload = try? JSONDecoder().decode(Payload.self, from: data),
              (6...168).contains(payload.hours), payload.expected > 0,
              payload.expected <= DiagramPeriods.base.reduce(0, { $0 + 60 / $1 }) * payload.hours,
              payload.points.count <= payload.expected else { throw DiagramError.invalidData }

        let now = try beijing(payload.now)
        let start = now.addingTimeInterval(-Double(payload.hours * 3600))
        var series = Dictionary(uniqueKeysWithValues: DiagramPeriods.base.map { ($0, [DiagramPoint]()) })
        // The server sorts by end time. All periods closing at the same instant share one parse.
        var lastStamp: String?
        var end = start
        for p in payload.points {
            if lastStamp != p.end {
                end = try beijing(p.end)
                lastStamp = p.end
            }
            guard DiagramPeriods.base.contains(p.minutes), (0...1).contains(p.l5), (0...1).contains(p.s5),
                  start < end, end <= now,
                  DiagramPeriods.isAligned(end, minutes: p.minutes),
                  (series[p.minutes]?.last?.end ?? start) < end else { throw DiagramError.invalidData }
            series[p.minutes]?.append(DiagramPoint(end: end, l5: p.l5, s5: p.s5))
        }
        DiagramPeriods.addExtras(to: &series, start: start, hours: payload.hours)
        return DiagramSnapshot(now: now, hours: payload.hours, status: payload.status,
                               errors: payload.errors, expected: payload.expected,
                               series: series, count: payload.points.count)
    }
}

private enum DiagramError: LocalizedError {
    case invalidData, invalidHours, updateFailed

    var errorDescription: String? {
        switch self {
        case .invalidData: return "未收到有效的 BTC/USDT 图表数据，请检查电脑端的图表地址。"
        case .invalidHours: return "请输入 6～168 的整数小时数。"
        case .updateFailed: return "电脑端未接受新的图表时长。"
        }
    }
}

// Never follow a redirect out of a scanned LAN address, including for a change of time range.
private final class DiagramNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct DiagramAPI {
    let base: URL

    #if targetEnvironment(simulator) || DIAGRAM_FIXTURE
    // Only the simulator smoke test can opt into loopback. Never accept it from a QR code.
    static let simulatorFixture = DiagramAPI()
    static let testReuse = ProcessInfo.processInfo.arguments.contains("--test-btc-reuse")
    private init() { base = URL(string: "http://localhost:26388/")! }
    #endif

    static let session = makeSession(request: 8, resource: 12)
    static let previewSession = makeSession(request: 30, resource: 60)
    private static let probeSession = makeSession(request: 3, resource: 3)
    private static let lastAddress = "btc.lastWorkingDiagram"

    private static func makeSession(request: TimeInterval, resource: TimeInterval) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = request
        config.timeoutIntervalForResource = resource
        return URLSession(configuration: config, delegate: DiagramNoRedirect(), delegateQueue: nil)
    }

    init?(_ link: String) {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 30, let parts = URLComponents(string: text),
              let host = parts.host, let port = parts.port, (1...65535).contains(port) else { return nil }
        let ip = host.split(separator: ".").compactMap { UInt8($0) }
        guard ip.count == 4, ip.map({ String($0) }).joined(separator: ".") == host,
              ip[0] == 10 || (ip[0] == 192 && ip[1] == 168) || (ip[0] == 172 && (16...31).contains(ip[1]))
        else { return nil }
        // An exact origin also excludes the video QR's #token, userinfo, paths and query strings.
        let origin = "http://\(host):\(port)"
        guard text == origin || text == origin + "/", let base = URL(string: origin + "/") else { return nil }
        self.base = base
    }

    // Never replace a working address just because another QR code was scanned.
    func rememberIfValid(_ snapshot: DiagramSnapshot, in defaults: UserDefaults = .standard) {
        guard snapshot.count > 0, defaults.string(forKey: Self.lastAddress) != base.absoluteString,
              DiagramAPI(base.absoluteString) != nil else { return }
        defaults.set(base.absoluteString, forKey: Self.lastAddress)
    }

    static func previousIfOnline(in defaults: UserDefaults = .standard,
                                 load: (URLRequest) async throws -> (Data, URLResponse) = {
                                     try await DiagramAPI.probeSession.data(for: $0)
                                 }) async -> DiagramAPI? {
        let saved = defaults.string(forKey: lastAddress).flatMap { DiagramAPI($0) }
        #if targetEnvironment(simulator)
        guard let api = testReuse ? simulatorFixture : saved else { return nil }
        #else
        guard let api = saved else { return nil }
        #endif
        // A different device could be using this IP now. Validate a fresh diagram rather than a ping.
        let request = URLRequest(url: api.dataURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
        guard let (data, response) = try? await load(request),
              let snapshot = try? api.decode(data, response), snapshot.count > 0 else { return nil }
        return api
    }

    private var dataURL: URL {
        base.appending(path: "data").appending(queryItems: [URLQueryItem(name: "v", value: "3")])
    }

    private func decode(_ data: Data, _ response: URLResponse) throws -> DiagramSnapshot {
        guard response.url == dataURL, (response as? HTTPURLResponse)?.statusCode == 200,
              response.mimeType == "application/json" else { throw DiagramError.invalidData }
        return try DiagramSnapshot.decode(data)
    }

    func snapshot() async throws -> DiagramSnapshot {
        let (data, response) = try await Self.session.data(from: dataURL)
        return try decode(data, response)
    }

    func setHours(_ hours: Int) async throws {
        guard (6...168).contains(hours) else { throw DiagramError.invalidHours }
        var request = URLRequest(url: base.appending(path: "hours")
            .appending(queryItems: [URLQueryItem(name: "value", value: String(hours))]))
        request.httpMethod = "POST"
        let (_, response) = try await Self.session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 204 else { throw DiagramError.updateFailed }
    }
}
