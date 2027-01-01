import Foundation
import UIKit
import Combine

// Only app-owned copies are staged. Never delete or modify a picker URL.
struct TransferFile: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let size: Int64

    static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LANTransfers", isDirectory: true)
    var source: URL { Self.folder.appendingPathComponent(id + ".source") }
    var tail: URL { Self.folder.appendingPathComponent(id + ".tail") }

    static func stage(_ url: URL, suggested: String? = nil) throws -> TransferFile {
        let fm = FileManager.default
        var directory = folder
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        var attrs = URLResourceValues()
        attrs.isExcludedFromBackup = true
        try directory.setResourceValues(attrs)
        var name = (suggested ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { name = url.lastPathComponent }
        if (name as NSString).pathExtension.isEmpty && !url.pathExtension.isEmpty {
            name += "." + url.pathExtension
        }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let file = TransferFile(id: UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
                                name: name, size: Int64(size))
        do {
            try fm.copyItem(at: url, to: file.source)
            try fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                 ofItemAtPath: file.source.path)
            return file
        } catch {
            file.discard()
            throw error
        }
    }

    func discard() {
        try? FileManager.default.removeItem(at: source)
        try? FileManager.default.removeItem(at: tail)
    }

    // A background upload task needs a file, not an input stream. On retry,
    // materialize only the missing suffix. Keep memory use independent of video size.
    func remainder(from offset: Int64) throws -> URL {
        if offset == 0 { return source }
        try? FileManager.default.removeItem(at: tail)
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        try input.seek(toOffset: UInt64(offset))
        try Data().write(to: tail, options: .completeFileProtectionUntilFirstUserAuthentication)
        let output = try FileHandle(forWritingTo: tail)
        defer { try? output.close() }
        while let bytes = try input.read(upToCount: 1_048_576), !bytes.isEmpty {
            try Task.checkCancellation()
            try output.write(contentsOf: bytes)
        }
        guard try output.offset() == UInt64(size - offset) else { throw CocoaError(.fileReadCorruptFile) }
        return tail
    }
}

struct TransferJob: Codable, Identifiable {
    let file: TransferFile
    let endpoint: URL
    var id: String { file.id }
    var sent: Int64 = 0
    var offset: Int64 = 0
    var retries = 0
    var message = "正在交给系统"
    var failed = false
    var done = false

    func request(stream: Bool) -> URLRequest {
        let path = "/uploads/" + id + (stream ? "/stream" : "")
        var request = URLRequest(url: URL(string: path, relativeTo: endpoint)!.absoluteURL)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(String(endpoint.fragment!.dropFirst(7)), forHTTPHeaderField: "X-Upload-Key")
        request.setValue(file.name.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
                         forHTTPHeaderField: "X-Upload-Name")
        request.setValue(String(file.size), forHTTPHeaderField: "X-Upload-Size")
        if stream {
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            request.setValue(String(offset), forHTTPHeaderField: "X-Upload-Offset")
            request.setValue(String(file.size - offset), forHTTPHeaderField: "Content-Length")
        }
        return request
    }
}

@MainActor
final class BackgroundUploads: NSObject, ObservableObject, URLSessionTaskDelegate {
    static let shared = BackgroundUploads()
    static let identifier = "com.sxtgyrq.TiktokOfMyself.upload.v1"
    @Published private(set) var jobs: [TransferJob] = []
    var completion: (() -> Void)?
    private var live: [String: URLSessionTask] = [:]
    private var checks: [String: Task<Void, Never>] = [:]
    private var lastProgress: [String: Date] = [:]
    private let manifest = TransferFile.folder.appendingPathComponent("queue.json")
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.allowsCellularAccess = false
        config.httpMaximumConnectionsPerHost = 2
        config.timeoutIntervalForResource = 24 * 3600
        config.timeoutIntervalForRequest = 90
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()

    var pendingCount: Int { jobs.filter { !$0.done }.count }

    private override init() {
        super.init()
        if let data = try? Data(contentsOf: manifest),
           let saved = try? JSONDecoder().decode([TransferJob].self, from: data) {
            jobs = saved.filter { UploadLink($0.endpoint.absoluteString) != nil }
        }
        let restored = Set(jobs.map(\.id))
        session.getAllTasks { [weak self] tasks in
            Task { @MainActor in
                guard let self else { return }
                for task in tasks {
                    guard let id = task.taskDescription, restored.contains(id), self.index(id) != nil else { continue }
                    self.live[id] = task
                    if task.state == .suspended { task.resume() }
                }
                for id in restored where self.live[id] == nil && self.checks[id] == nil {
                    if let i = self.index(id), !self.jobs[i].failed { self.reconcile(id) }
                }
                self.removeAbandonedCopies()
            }
        }
    }

    private func removeAbandonedCopies() {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: TransferFile.folder,
                    includingPropertiesForKeys: [.creationDateKey])) ?? []
        let keep = Set(jobs.map(\.id))
        for url in files where ["source", "tail"].contains(url.pathExtension) {
            let id = url.deletingPathExtension().lastPathComponent
            if !keep.contains(id), id.count == 32, id.allSatisfy(\.isHexDigit),
               let date = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate,
               date.timeIntervalSinceNow < -86400 {
                try? fm.removeItem(at: url)
            }
        }
    }

    @discardableResult private func persist() -> Bool {
        do {
            let pending = jobs.filter { !$0.done }
            if pending.isEmpty { try? FileManager.default.removeItem(at: manifest); return true }
            try JSONEncoder().encode(pending).write(to: manifest, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch { return false }
    }

    func submit(_ files: [TransferFile], to link: UploadLink) {
        jobs.removeAll { $0.done }
        jobs += files.map { TransferJob(file: $0, endpoint: link.url) }
        guard persist() else {
            for file in files { fail(file.id, "无法保存队列，请检查 iPhone 空间") }
            return
        }
        for file in files { enqueue(file.id, at: 0, body: file.source) }
    }

    private func index(_ id: String) -> Int? { jobs.firstIndex { $0.id == id && !$0.done } }

    private func enqueue(_ id: String, at offset: Int64, body: URL) {
        guard let i = index(id), live[id] == nil else { return }
        jobs[i].offset = offset
        jobs[i].sent = offset
        jobs[i].failed = false
        jobs[i].message = offset == 0 ? "已交给系统，可切换 App" : "正在断点续传"
        let task = session.uploadTask(with: jobs[i].request(stream: true), fromFile: body)
        task.taskDescription = id
        live[id] = task
        persist()
        task.resume()
    }

    func cancel(_ id: String) {
        checks.removeValue(forKey: id)?.cancel()
        live.removeValue(forKey: id)?.cancel()
        lastProgress[id] = nil
        if let i = index(id) { jobs.remove(at: i).file.discard() }
        persist()
    }

    func retry(_ id: String) {
        guard let i = index(id), jobs[i].failed else { return }
        jobs[i].failed = false
        jobs[i].retries = 0
        reconcile(id)
    }

    private func finish(_ id: String) {
        guard let i = index(id) else { return }
        jobs[i].sent = jobs[i].file.size
        jobs[i].message = "电脑已保存"
        jobs[i].done = true
        jobs[i].file.discard()
        lastProgress[id] = nil
        persist()
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--test-native-upload") {
            let marker = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("native-upload-ready")
            try? Data("saved".utf8).write(to: marker)
        }
        #endif
    }

    private func fail(_ id: String, _ reason: String) {
        guard let i = index(id) else { return }
        jobs[i].message = reason
        jobs[i].failed = true
        persist()
    }

    private struct Receipt: Decodable { let offset: Int64; let saved: Bool }

    private func reconcile(_ id: String) {
        guard let i = index(id), checks[id] == nil, live[id] == nil else { return }
        jobs[i].message = "正在核对电脑进度"
        let job = jobs[i]
        checks[id] = Task {
            let background = UIApplication.shared.beginBackgroundTask(withName: "Prepare upload retry") {
                Task { @MainActor in self.checks[id]?.cancel() }
            }
            defer {
                self.checks[id] = nil
                if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
            }
            for attempt in 0..<4 {
                do {
                    if attempt > 0 { try await Task.sleep(nanoseconds: UInt64(1 << attempt) * 1_000_000_000) }
                    var request = job.request(stream: false)
                    request.timeoutInterval = 12
                    request.allowsCellularAccess = false
                    let (data, response) = try await URLSession.shared.data(for: request)
                    try Task.checkCancellation()
                    let code = (response as? HTTPURLResponse)?.statusCode
                    if code == 403 { fail(id, "配对已失效，请重新扫码并选择文件"); return }
                    if code == 404 { fail(id, "请先更新电脑上传程序"); return }
                    guard code == 200, let receipt = try? JSONDecoder().decode(Receipt.self, from: data),
                          receipt.offset >= 0, receipt.offset <= job.file.size else { throw URLError(.badServerResponse) }
                    if receipt.saved && receipt.offset == job.file.size { finish(id); return }
                    guard let current = index(id), receipt.offset < job.file.size else { throw URLError(.badServerResponse) }
                    jobs[current].sent = receipt.offset
                    jobs[current].message = "正在准备剩余部分"
                    let worker = Task.detached(priority: .utility) { try job.file.remainder(from: receipt.offset) }
                    let body = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                                     onCancel: { worker.cancel() })
                    try Task.checkCancellation()
                    enqueue(id, at: receipt.offset, body: body)
                    return
                } catch {
                    if Task.isCancelled { fail(id, "请回到前台点继续"); return }
                    if error is CocoaError { fail(id, "请检查 iPhone 空间和临时文件"); return }
                }
            }
            fail(id, "连接中断，恢复 Wi-Fi 后可继续")
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask,
                                didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
                                totalBytesExpectedToSend: Int64) {
        guard let id = task.taskDescription else { return }
        Task { @MainActor in
            guard let i = index(id), live[id] === task,
                  Date().timeIntervalSince(lastProgress[id] ?? .distantPast) >= 0.25 else { return }
            lastProgress[id] = Date()
            jobs[i].sent = min(jobs[i].file.size, jobs[i].offset + totalBytesSent)
            jobs[i].message = jobs[i].sent == jobs[i].file.size ? "等待电脑确认" : "后台传输中"
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let id = task.taskDescription else { return }
        let http = task.response as? HTTPURLResponse
        let code = http?.statusCode
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--test-native-upload") {
            let ns = error as NSError?
            let result = "Upload HTTP \(code ?? 0), \(ns?.domain ?? "-") \(ns?.code ?? 0), \(ns?.localizedDescription ?? "-")"
            let destination = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("native-status-\(task.taskIdentifier).txt")
            try? Data((result + "\n").utf8).write(to: destination)
        }
        #endif
        let saved = code == 200 && http?.value(forHTTPHeaderField: "X-Upload-Saved") == "1"
        Task { @MainActor in
            guard let i = index(id), live[id] == nil || live[id] === task else { return }
            live[id] = nil
            if saved { finish(id); return }
            if code == 403 { fail(id, "配对已失效，请重新扫码并选择文件"); return }
            if code == 404 { fail(id, "请先更新电脑上传程序"); return }
            if code == 400 { fail(id, "请检查文件名、大小和电脑程序版本"); return }
            if code == 507 { fail(id, "电脑无法写入，请检查磁盘空间"); return }
            guard jobs[i].retries < 4 else { fail(id, "等待网络恢复后继续"); return }
            jobs[i].retries += 1
            reconcile(id)
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            let handler = completion
            completion = nil
            handler?()
        }
    }
}
