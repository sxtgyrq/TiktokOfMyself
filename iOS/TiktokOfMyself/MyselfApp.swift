import SwiftUI
import AVFoundation
import VisionKit

extension Color {
    static let mintAccent = Color(red: 0.47, green: 0.965, blue: 0.81)
    static let ink = Color(red: 0.063, green: 0.086, blue: 0.098)
}

// Keep the video feed in portrait. Only the chart opts in to landscape.
final class OrientationDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        if identifier == BackgroundUploads.identifier {
            BackgroundUploads.shared.completion = completionHandler
        } else { completionHandler() }
    }

    var orientations: UIInterfaceOrientationMask = .portrait

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        orientations
    }

    @MainActor func showDiagram(_ active: Bool) {
        orientations = active ? .allButUpsideDown : .portrait
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
            if !active { scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) }
        }
    }
}

@main
struct MyselfApp: App {
    @UIApplicationDelegateAdaptor(OrientationDelegate.self) private var orientation
    @State private var feed: Feed?
    @State private var diagram: DiagramAPI?
    @State private var upload: UploadLink?
    @ObservedObject private var transfers = BackgroundUploads.shared
    @State private var showJobs = false

    var body: some Scene {
        WindowGroup {
            Group {
                if let upload {
                    UploadView(link: upload) { self.upload = nil }
                } else if let diagram {
                    DiagramView(api: diagram) { self.diagram = nil }
                } else if let feed {
                    FeedView(feed: feed) { self.feed = nil }
                } else {
                    PairingView(paired: { feed = Feed(api: $0) }, chart: { diagram = $0 }, transfer: { upload = $0 })
                }
            }
            .safeAreaInset(edge: .bottom) {
                if upload == nil && feed == nil && diagram == nil && !transfers.jobs.isEmpty {
                    Button { showJobs = true } label: {
                        Label(transfers.pendingCount > 0 ? "查看后台上传 · \(transfers.pendingCount)" : "查看传输记录",
                              systemImage: "arrow.up.circle").font(.subheadline)
                    }.padding(.bottom, 6)
                }
            }
            .sheet(isPresented: $showJobs) { TransferPanel(link: nil) }
            .onChange(of: diagram != nil) { _, active in orientation.showDiagram(active) }
            #if targetEnvironment(simulator)
            .onAppear {
                if ProcessInfo.processInfo.arguments.contains("--test-native-upload") {
                    upload = UploadLink.fixture
                    let file = FileManager.default.temporaryDirectory.appendingPathComponent("test.mp4")
                    try? Data(repeating: 83, count: 5 * 1024 * 1024).write(to: file)
                    if let draft = try? TransferFile.stage(file) { transfers.submit([draft], to: .fixture) }
                } else if ProcessInfo.processInfo.arguments.contains("--test-upload-page") {
                    upload = UploadLink.fixture
                } else if ProcessInfo.processInfo.arguments.contains("--test-btc-diagram") {
                    diagram = DiagramAPI.simulatorFixture
                }
            }
            #endif
            .tint(.mintAccent)
            .preferredColorScheme(.dark)
        }
    }
}

struct PairingView: View {
    private enum Target: String, Identifiable {
        case video, btc, upload
        var instruction: String {
            switch self {
            case .video: "扫描独映电脑端二维码"
            case .btc: "扫描 BTC/USDT 图表上的局域网二维码"
            case .upload: "扫描电脑上「上传到电脑」的二维码"
            }
        }
        var placeholder: String {
            switch self {
            case .video: "粘贴电脑端配对链接"
            case .btc: "粘贴 BTC/USDT 局域网地址"
            case .upload: "粘贴上传程序显示的完整链接"
            }
        }
        var id: String { rawValue }
    }
    private struct ScanRequest: Equatable {
        let target: Target
        var checkPrevious = false
    }
    var paired: (LibraryAPI) -> Void
    var chart: (DiagramAPI) -> Void
    var transfer: (UploadLink) -> Void
    @State private var link = ""
    @State private var preparing: ScanRequest?
    @State private var previous: DiagramAPI?
    @State private var scanning: Target?
    @State private var scanned: (String, Target)?
    @State private var entering: Target?
    @State private var problem: String?

    var body: some View {
        ZStack {
            Color.ink.ignoresSafeArea()
            RadialGradient(colors: [.mintAccent.opacity(0.17), .clear],
                           center: .topTrailing, startRadius: 0, endRadius: 430).ignoresSafeArea()
            GeometryReader { area in
                ScrollView {
                    content.frame(minHeight: area.size.height).disabled(preparing != nil)
                }.scrollBounceBehavior(.basedOnSize)
            }
        }
        #if targetEnvironment(simulator)
        .onAppear {
            if DiagramAPI.testReuse { preparing = ScanRequest(target: .btc, checkPrevious: true) }
        }
        #endif
        .task(id: preparing) {
            guard let request = preparing else { return }
            await prepareScanner(request)
        }
        .alert("是否扫描新的 BTC/USDT 地址？", isPresented: Binding(
            get: { previous != nil }, set: { if !$0 { previous = nil } }
        ), presenting: previous) { api in
            Button("否，使用上次地址") { chart(api) }.keyboardShortcut(.defaultAction)
            Button("是，重新扫码") { preparing = ScanRequest(target: .btc) }
        } message: { api in
            Text("上次的图表服务在线，已收到有效数据。\n\(api.base.absoluteString)")
        }
        .sheet(item: $scanning, onDismiss: {
            guard let (value, target) = scanned else { return }
            scanned = nil
            connect(value, to: target)
        }) { target in
            ZStack(alignment: .bottom) {
                QRScanner { value in
                    guard scanning == target else { return }
                    scanned = (value, target)
                    scanning = nil
                }.ignoresSafeArea()
                VStack(spacing: 12) {
                    Text(target.instruction)
                    Button("取消") { scanning = nil }
                }.padding().background(.ultraThinMaterial, in: .rect(cornerRadius: 20)).padding()
            }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image("Mark").resizable().frame(width: 44, height: 44).clipShape(.rect(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("独映").font(.title2.bold())
                        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                           let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
                            Text("v\(version) (\(build))")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                .accessibilityLabel("版本 \(version)，构建号 \(build)")
                        }
                    }
                    Text("TiktokOfMyself").foregroundStyle(.secondary).font(.subheadline)
                }
            }
            Spacer()
            Text("只刷自己的\n视频。").font(.system(size: 46, weight: .bold)).lineSpacing(2)
            Text("让 iPhone 和电脑连接同一 Wi-Fi，\n扫描对应电脑程序中的二维码。")
                .lineSpacing(6).foregroundStyle(.secondary)
            Spacer()
            if let problem { Text(problem).font(.footnote).foregroundStyle(.orange) }
            if let target = entering {
                TextField(target.placeholder, text: $link)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .keyboardType(.URL).padding().background(.white.opacity(0.08), in: .rect(cornerRadius: 14))
                    .onSubmit { connect(link, to: target) }
            }
            VStack(spacing: 12) {
                Button {
                    if let entering { connect(link, to: entering) } else { preparing = ScanRequest(target: .video) }
                } label: {
                    Label(entering == nil ? "扫描电脑二维码" : entering == .btc ? "连接 BTC/USDT" : entering == .upload ? "打开上传页" : "连接电脑",
                          systemImage: entering == nil ? "qrcode.viewfinder" : "link")
                        .frame(maxWidth: .infinity).font(.headline).padding(.vertical, 17)
                        .foregroundStyle(Color.ink).background(Color.mintAccent, in: .rect(cornerRadius: 16))
                }
                if entering == nil {
                    Button { preparing = ScanRequest(target: .upload) } label: {
                        Label("扫码上传到电脑", systemImage: "arrow.up.doc")
                            .frame(maxWidth: .infinity).font(.headline).padding(.vertical, 16)
                            .background(Color.mintAccent.opacity(0.09), in: .rect(cornerRadius: 16))
                            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.mintAccent.opacity(0.7)))
                    }
                    Button { preparing = ScanRequest(target: .btc, checkPrevious: true) } label: {
                        Label(preparing?.checkPrevious == true ? "正在检查上次地址…" : "扫描 BTC/USDT",
                              systemImage: "qrcode.viewfinder")
                            .frame(maxWidth: .infinity).font(.headline).padding(.vertical, 16)
                            .background(Color.mintAccent.opacity(0.09), in: .rect(cornerRadius: 16))
                            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.mintAccent.opacity(0.7)))
                    }
                }
            }
            HStack(spacing: 18) {
                if entering == nil {
                    Menu {
                        Button("粘贴配对链接") { enter(.video) }
                        Button("粘贴上传链接") { enter(.upload) }
                        Button("粘贴图表地址") { enter(.btc) }
                    } label: {
                        Label("手动连接", systemImage: "link")
                            .frame(minHeight: 44)
                    }
                } else {
                    Button("返回扫码") { enter(nil) }
                }
            }.frame(maxWidth: .infinity)
            Text("仅在可信局域网使用，HTTP 传输未加密。")
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
        }.padding(28)
    }

    private func enter(_ target: Target?) {
        entering = target
        problem = nil
        link = ""
    }

    private func connect(_ value: String, to target: Target) {
        if target != .btc, let endpoint = UploadLink(value) {
            link = ""
            transfer(endpoint)
            return
        }
        if target == .upload {
            problem = "请启动电脑上的 UploadToComputer，扫描上传二维码或粘贴完整链接。"
            return
        }
        if target == .btc {
            guard let api = DiagramAPI(value) else {
                problem = "请扫描 BTC/USDT 图表左上角的二维码，或粘贴图表的局域网地址。"
                return
            }
            chart(api)
            return
        }
        guard let api = LibraryAPI(value) else {
            problem = "请使用独映电脑端的配对二维码。查看图表请选「扫描 BTC/USDT」。"
            return
        }
        paired(api)
    }

    @MainActor private func prepareScanner(_ request: ScanRequest) async {
        defer { if !Task.isCancelled { preparing = nil } }
        problem = nil
        if request.checkPrevious, let api = await DiagramAPI.previousIfOnline() {
            if !Task.isCancelled { previous = api }
            return
        }
        // Reusing a verified address does not require access to the camera.
        guard !Task.isCancelled else { return }
        let target = request.target
        let supported = DataScannerViewController.isSupported
        let permitted = supported ? await AVCaptureDevice.requestAccess(for: .video) : false
        guard !Task.isCancelled else { return }
        guard permitted, DataScannerViewController.isAvailable else {
            enter(target)
            problem = "相机不可用，请" + target.placeholder + "。"
            return
        }
        scanning = target
    }
}

struct QRScanner: UIViewControllerRepresentable {
    let receive: (String) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(receive) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                               recognizesMultipleItems: false, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        if !scanner.isScanning { try? scanner.startScanning() }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let receive: (String) -> Void
        var finished = false
        init(_ receive: @escaping (String) -> Void) { self.receive = receive }
        func dataScanner(_ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            guard !finished, case .barcode(let code)? = addedItems.first,
                  let value = code.payloadStringValue else { return }
            finished = true
            scanner.stopScanning()
            receive(value)
        }
    }
}
