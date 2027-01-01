import Foundation

@main
struct UploadLinkTests {
    static func main() {
        let key = "0000000000000000abcdef1234567890"
        let suffix = "/static/htmlpage.html#upload=" + key
        for address in ["192.168.0.104:12002", "10.0.1.10:8080", "172.16.0.8:1", "172.31.255.254:65535"] {
            let root = "http://" + address
            let raw = root + suffix
            let page = UploadLink(" \n" + raw + "\n")!
            precondition(page.address == address && page.url.absoluteString == raw)
            precondition(page.accepts(page.url))
            precondition(page.accepts(URL(string: root + "/static/htmlpage.html")))
            for bad in [root + "/", root + "/static/upload.js", root + "/static/htmlpage.html?x=1",
                        "http://10.11.12.13:80" + suffix, "https://example.com" + suffix, "file:///tmp/test"] {
                precondition(!page.accepts(URL(string: bad)))
            }
        }
        for host in ["127.0.0.1", "localhost", "0.0.0.0", "172.32.1.2", "172.15.1.2","192.169.0.1",
                     "169.254.1.1", "8.8.8.8", "192.168.01.4", "10.1.1.1.evil", "name@10.1.1.1", "[::1]"] {
            precondition(UploadLink("http://" + host + ":12002" + suffix) == nil)
        }
        let base = "http://192.168.0.2"
        for port in ["", ":0", ":65536", ":-1", ":012002"] {
            precondition(UploadLink(base + port + suffix) == nil)
        }
        for path in ["/", "/#upload=" + key, "/static/htmlpage.html", suffix + "a",
                     String(suffix.dropLast()), "/static/htmlpage.html#upload=" + String(repeating: "x", count: 32)] {
            precondition(UploadLink(base + ":12002" + path) == nil)
        }
        print("Upload QR and navigation tests passed")
    }
}
