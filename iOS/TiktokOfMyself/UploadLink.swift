import Foundation

/// A QR from the upload server is distinct from both the feed and the chart.
struct UploadLink: Equatable {
    let url: URL
    let address: String

    init?(_ input: String) {
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard raw.utf8.count < 130,
              let parts = URLComponents(string: raw), let host = parts.host,
              let port = parts.port, (1...65535).contains(port),
              let fragment = parts.fragment,
              fragment.range(of: #"^upload=[0-9a-f]{32}$"#, options: .regularExpression) != nil,
              raw == "http://\(host):\(port)/static/htmlpage.html#\(fragment)",
              let url = parts.url else { return nil }
        let ip = host.split(separator: ".").compactMap { UInt8($0) }
        guard ip.count == 4, ip.map(String.init).joined(separator: ".") == host,
              ip[0] == 10 || (ip[0] == 192 && ip[1] == 168) ||
              (ip[0] == 172 && (16...31).contains(ip[1])) else { return nil }
        self.url = url
        self.address = "\(host):\(port)"
    }

    func accepts(_ destination: URL?) -> Bool {
        guard let next = destination,
              let host = next.host, let port = next.port ?? (next.scheme == "http" ? 80 : nil) else { return false }
        return next.scheme == "http" && "\(host):\(port)" == address &&
            next.user == nil && next.password == nil && next.query == nil &&
            next.path == "/static/htmlpage.html" &&
            (next.fragment == nil || next.fragment == url.fragment)
    }

    #if targetEnvironment(simulator)
    private init(fixture: URL) { url = fixture; address = "localhost:26388" }
    static let fixture = UploadLink(fixture: URL(string: "http://localhost:26388/static/htmlpage.html#upload=00000000000000000000000000000000")!)
    #endif
}
