import Foundation
import SwiftUI

struct Video: Decodable {
    let id: String
    let title: String
    let folder: String
    var liked: Bool
    let hidden: Bool
    let reason: String
}

struct FeedPage: Decodable {
    let items: [Video]
    let total, libraryCount, hiddenCount, likedCount: Int
    var visibleCount: Int { libraryCount - hiddenCount }
}

struct Event: Encodable {
    let id: String
    let kind: String
    var value = false
    var watched = 0.0
    var duration = 0.0
}

enum Category: String, CaseIterable {
    case mix, latest, liked, hidden

    var title: String {
        switch self {
        case .mix: return "推荐"
        case .latest: return "最新"
        case .liked: return "收藏"
        case .hidden: return "已隐藏"
        }
    }
}

struct LibraryAPI {
    let base: URL
    private let key: String
    private let session = URLSession(configuration: .ephemeral)

    init?(_ link: String) {
        guard let parts = URLComponents(string: link.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme == "http", parts.path == "/", parts.query == nil,
              parts.user == nil, parts.password == nil, parts.port == 57831,
              let host = parts.host, let token = parts.fragment, token.utf8.count == 48,
              token.allSatisfy({ $0.isHexDigit }) else { return nil }
        let ip = host.split(separator: ".").compactMap { UInt8($0) }
        guard ip.count == 4, ip.map({ String($0) }).joined(separator: ".") == host,
              ip[0] == 10 || (ip[0] == 192 && ip[1] == 168) ||
              (ip[0] == 172 && (16...31).contains(ip[1])),
              let base = URL(string: "http://\(host):57831") else { return nil }
        self.base = base
        key = token
    }

    func stream(_ video: Video) -> URL {
        base.appending(path: "v/\(video.id)").appending(queryItems: [.init(name: "key", value: key)])
    }

    private func send(_ path: String, body: some Encodable) async throws -> Data {
        var req = URLRequest(url: base.appending(path: "api/\(path)"))
        req.timeoutInterval = 12
        req.httpMethod = "POST"
        req.httpBody = try JSONEncoder().encode(body)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 401 { throw URLError(.userAuthenticationRequired) }
        guard (200...299).contains(http.statusCode) else { throw URLError(.badServerResponse) }
        return data
    }

    private struct Request: Encodable {
        let mode, query: String
        let exclude: [String]
        let limit = 6
    }

    func page(_ mode: Category, _ query: String, _ exclude: Set<String>) async throws -> FeedPage {
        let data = try await send("feed", body: Request(mode: mode.rawValue, query: query, exclude: Array(exclude)))
        return try JSONDecoder().decode(FeedPage.self, from: data)
    }

    func record(_ event: Event) async throws {
        _ = try await send("event", body: event)
    }
}

// The same video may occur in two different passes through a small library.
struct Entry: Identifiable {
    let id = UUID()
    var video: Video
}

@MainActor
final class Feed: ObservableObject {
    let api: LibraryAPI
    @Published var mode = Category.mix
    @Published var query = ""
    @Published var entries: [Entry] = []
    @Published var position: UUID?
    @Published var stats: FeedPage?
    @Published var loading = false
    @Published var error: String?
    @Published var saving = false
    private var pass: Set<String> = []
    private var revision = 0

    init(api: LibraryAPI) { self.api = api }

    // An empty page can also mean a filter returned no results or a request failed.
    var allHiddenCount: Int? {
        guard !loading, error == nil, entries.isEmpty, query.isEmpty,
              mode == .mix || mode == .latest, let stats,
              stats.hiddenCount > 0, stats.visibleCount == 0 else { return nil }
        return stats.hiddenCount
    }

    func reset(_ category: Category, search: String = "") async {
        revision += 1
        entries = []
        position = nil
        stats = nil
        pass = []
        mode = category
        query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        loading = false
        await more()
    }

    func more() async {
        guard !loading else { return }
        let version = revision
        loading = true
        error = nil
        defer { if revision == version { loading = false } }
        do {
            var page = try await api.page(mode, query, pass)
            guard revision == version else { return }
            if page.items.isEmpty && !pass.isEmpty && page.total > 1 {
                let tail = entries.last?.video.id
                page = try await api.page(mode, query, [])
                guard revision == version else { return }
                pass.removeAll()
                if page.items.first?.id == tail && page.items.count > 1 {
                    var rotated = page.items
                    rotated.swapAt(0, 1)
                    append(rotated, stats: page)
                    return
                }
            }
            append(page.items, stats: page)
        } catch {
            guard revision == version, !Task.isCancelled else { return }
            self.error = (error as? URLError)?.code == .userAuthenticationRequired
                ? "配对已失效，请断开后重新扫码。"
                : "连接失败，请检查电脑共享和 Wi-Fi。"
        }
    }

    private func append(_ videos: [Video], stats: FeedPage) {
        self.stats = stats
        pass.formUnion(videos.map(\.id))
        entries.append(contentsOf: videos.map { Entry(video: $0) })
        if entries.count > 120, let index = entries.firstIndex(where: { $0.id == position }), index > 70 {
            entries.removeFirst(60)
        }
        if position == nil { position = entries.first?.id }
    }

    func reached(_ id: UUID?) {
        guard let id, let index = entries.firstIndex(where: { $0.id == id }),
              index >= entries.count - 2, (stats?.total ?? 0) > 1 else { return }
        Task { await more() }
    }

    func change(_ video: Video, hide: Bool = false, like: Bool = true) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            try await api.record(Event(id: video.id, kind: hide ? "hide" : "like",
                                       value: hide ? !video.hidden : like))
            if hide || (mode == .liked && !like) || video.hidden {
                await reset(mode, search: query)
            } else {
                for index in entries.indices where entries[index].video.id == video.id {
                    entries[index].video.liked = like
                }
            }
        } catch {
            self.error = "保存失败，请检查电脑端连接。"
        }
    }
}
