import SwiftUI
import WebKit

struct UploadView: View {
    let link: UploadLink
    let close: () -> Void
    @State private var loading = true
    @State private var failed = false
    @State private var draft = "idle"
    @State private var leaving = false
    @State private var attempt = 0
    @ObservedObject private var transfers = BackgroundUploads.shared
    @State private var showTransfers = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    if draft == "idle" { close() } else { leaving = true }
                } label: {
                    Image(systemName: "chevron.left").font(.headline).frame(width: 44, height: 44)
                }.accessibilityLabel("返回独映首页")
                VStack(alignment: .leading, spacing: 2) {
                    Text("上传到电脑").font(.headline)
                    Text(link.address).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer()
                if draft == "busy" {
                    ProgressView().tint(.mintAccent).accessibilityLabel("传输中")
                } else {
                    Image(systemName: "wifi").foregroundStyle(Color.mintAccent).accessibilityHidden(true)
                }
            }.padding(.leading, 4).padding(.trailing, 18).padding(.vertical, 8)
            Divider()
            if !loading && !failed {
                Button { showTransfers = true } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.up.circle.fill").font(.title2)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("后台上传").font(.headline)
                            Text(transfers.pendingCount > 0 ? "查看 \(transfers.pendingCount) 个待完成的任务" : "选择照片、视频或文件，切换 App 也能传")
                                .font(.caption)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.subheadline)
                    }.padding(14).background(Color.mintAccent, in: .rect(cornerRadius: 15))
                }.foregroundStyle(Color.ink).padding(.horizontal, 16).padding(.top, 14)
            }
            ZStack {
                if failed {
                    ContentUnavailableView {
                        Label("无法打开上传页", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text("请确认手机和电脑连接同一局域网，电脑端上传程序仍在运行。重启程序后请返回首页重新扫码。")
                    } actions: {
                        Button("重新连接") {
                            loading = true
                            draft = "idle"
                            attempt += 1
                            failed = false
                        }.buttonStyle(.borderedProminent).foregroundStyle(Color.ink)
                    }
                } else {
                    UploadPage(link: link, loading: $loading, failed: $failed, draft: $draft)
                        .id(attempt).opacity(loading ? 0 : 1)
                    if loading { ProgressView("正在连接电脑…").tint(.mintAccent) }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.ink.ignoresSafeArea())
        .sheet(isPresented: $showTransfers) { TransferPanel(link: link) }
        .alert(draft == "busy" ? "正在传输，确定离开？" : "放弃尚未发送的内容？", isPresented: $leaving) {
            Button("留在这里", role: .cancel) {}
            Button("离开", role: .destructive) { close() }
        } message: {
            Text("离开会结束本次连接，不会删除手机上的原文件。")
        }
    }
}

private struct UploadPage: UIViewRepresentable {
    let link: UploadLink
    @Binding var loading: Bool
    @Binding var failed: Bool
    @Binding var draft: String

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // The native picker owns file uploads. Leave paste and text in the standalone page.
        configuration.userContentController.addUserScript(WKUserScript(source: """
            document.getElementById('uploadInput')?.closest('label')?.setAttribute('hidden','');
            document.documentElement.classList.add('native-transfers');
            """, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        configuration.userContentController.add(context.coordinator, name: "uploadState")
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.isOpaque = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.allowsLinkPreview = false
        view.load(URLRequest(url: link.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.navigationDelegate = nil
        view.configuration.userContentController.removeScriptMessageHandler(forName: "uploadState")
        view.stopLoading()
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let page: UploadPage
        init(_ page: UploadPage) { self.page = page }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let accepted = action.targetFrame?.isMainFrame == true && page.link.accepts(action.request.url)
            if !accepted && page.loading { page.failed = true }
            decisionHandler(accepted ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            guard let http = response.response as? HTTPURLResponse, response.isForMainFrame,
                  page.link.accepts(http.url), http.statusCode == 200, http.mimeType == "text/html",
                  http.value(forHTTPHeaderField: "X-Duying-Upload") == "1" else {
                page.failed = true
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, page.link.accepts(message.webView?.url),
                  let state = message.body as? String, ["idle", "draft", "busy"].contains(state) else { return }
            page.draft = state
            #if targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("--test-upload-page") {
                let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("upload-ready")
                try? Data(state.utf8).write(to: url)
            }
            #endif
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { page.loading = false }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            page.failed = true
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            page.failed = true
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { page.failed = true }
    }
}
