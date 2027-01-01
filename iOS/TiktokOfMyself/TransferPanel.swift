import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct TransferPanel: View {
    let link: UploadLink?
    @ObservedObject private var manager = BackgroundUploads.shared
    @Environment(\.dismiss) private var dismiss
    @State private var drafts: [TransferFile] = []
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var importing = 0
    @State private var warning = ""
    @State private var abandoning = false
    @State private var cancelling: TransferJob?

    var body: some View {
        NavigationStack {
            List {
                if let link {
                    Section {
                        HStack(spacing: 12) {
                            Button { showPhotos = true } label: {
                                Label("照片与视频", systemImage: "photo.on.rectangle")
                                    .frame(maxWidth: .infinity, minHeight: 40)
                            }
                            Button { showFiles = true } label: {
                                Label("文件", systemImage: "folder")
                                    .frame(maxWidth: .infinity, minHeight: 40)
                            }
                        }.buttonStyle(.bordered).disabled(importing != 0)
                        if importing > 0 {
                            HStack { ProgressView(); Text("正在准备 \(importing) 个文件，请留在此页") }
                        }
                        ForEach(drafts) { file in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(file.name).lineLimit(2)
                                    Text(size(file.size)).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("移除") {
                                    drafts.removeAll { $0.id == file.id }
                                    file.discard()
                                }.buttonStyle(.borderless)
                            }
                        }
                        if !drafts.isEmpty {
                            Button {
                                manager.submit(drafts, to: link)
                                drafts = []
                            } label: {
                                Text("开始后台上传 · \(drafts.count) 个文件").fontWeight(.semibold)
                                    .frame(maxWidth: .infinity, minHeight: 34).foregroundStyle(Color.ink)
                            }.buttonStyle(.borderedProminent).disabled(importing > 0)
                        }
                    } header: { Text("发送到 \(link.address)") }
                    footer: {
                        Text("交给系统后可以切换 App。请保持 Wi-Fi 和电脑程序开启，勿强制退出独映。上传临时副本在电脑确认后清理，相册原件保留。")
                    }
                }
                if !warning.isEmpty { Text(warning).foregroundStyle(.orange) }
                if !manager.jobs.isEmpty {
                    Section("传输记录") {
                        ForEach(manager.jobs) { job in
                            VStack(alignment: .leading, spacing: 9) {
                                HStack {
                                    Text(job.file.name).font(.subheadline.weight(.medium)).lineLimit(2)
                                    Spacer()
                                    if job.done {
                                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.mintAccent)
                                    } else {
                                        if job.failed {
                                            Button("继续") { manager.retry(job.id) }.buttonStyle(.borderless)
                                        }
                                        Button { cancelling = job } label: {
                                            Image(systemName: "xmark.circle").foregroundStyle(.secondary)
                                        }.buttonStyle(.borderless).accessibilityLabel("取消上传")
                                    }
                                }
                                ProgressView(value: Double(job.sent), total: Double(job.file.size))
                                HStack {
                                    Text(job.message).foregroundStyle(job.failed ? Color.orange : Color.secondary)
                                    Spacer()
                                    Text(size(job.sent) + " / " + size(job.file.size)).monospacedDigit()
                                }.font(.caption)
                                if job.endpoint.host != link?.url.host {
                                    Text(job.endpoint.host ?? "").font(.caption2).foregroundStyle(.secondary)
                                }
                            }.padding(.vertical, 4)
                        }
                    }
                }
            }
            .navigationTitle("后台上传").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        if drafts.isEmpty { dismiss() } else { abandoning = true }
                    }.disabled(importing != 0)
                }
            }
            .interactiveDismissDisabled(importing > 0 || !drafts.isEmpty)
            .confirmationDialog("放弃尚未上传的选择？", isPresented: $abandoning) {
                Button("放弃选择", role: .destructive) {
                    drafts.forEach { $0.discard() }
                    drafts = []
                    dismiss()
                }
            }
            .confirmationDialog("取消这个上传任务？", isPresented: Binding(
                get: { cancelling != nil }, set: { if !$0 { cancelling = nil } }), presenting: cancelling) { job in
                Button("取消上传", role: .destructive) { manager.cancel(job.id) }
            } message: { _ in Text("仅清理独映内的临时副本，保留手机原件和电脑已保存的文件。") }
            .sheet(isPresented: $showPhotos) {
                MediaSelection { results in
                    showPhotos = false
                    warning = ""
                    importing = results.count
                    for result in results {
                        let provider = result.itemProvider
                        let type = provider.registeredTypeIdentifiers.first {
                            guard let t = UTType($0) else { return false }
                            return t.conforms(to: .movie) || t.conforms(to: .image)
                        }
                        guard let type else { imported(nil); continue }
                        let name = provider.suggestedName
                        provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                            let file = url.flatMap { try? TransferFile.stage($0, suggested: name) }
                            DispatchQueue.main.async { imported(file) }
                        }
                    }
                }.ignoresSafeArea()
            }
            .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                guard let urls = try? result.get() else { return }
                importing = urls.count
                warning = ""
                Task {
                    for url in urls {
                        let file = await Task.detached(priority: .userInitiated) {
                            let access = url.startAccessingSecurityScopedResource()
                            defer { if access { url.stopAccessingSecurityScopedResource() } }
                            return try? TransferFile.stage(url)
                        }.value
                        imported(file)
                    }
                }
            }
        }.tint(.mintAccent).preferredColorScheme(.dark)
    }

    private func imported(_ file: TransferFile?) {
        importing -= 1
        if let file { drafts.append(file) }
        else { warning = "部分文件未能读取，请确认原件已下载到手机，并检查剩余空间。" }
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

private struct MediaSelection: UIViewControllerRepresentable {
    let picked: ([PHPickerResult]) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(picked) }
    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .any(of: [.images, .videos])
        config.preferredAssetRepresentationMode = .current
        config.selectionLimit = 0
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}
    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let picked: ([PHPickerResult]) -> Void
        init(_ picked: @escaping ([PHPickerResult]) -> Void) { self.picked = picked }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) { picked(results) }
    }
}
