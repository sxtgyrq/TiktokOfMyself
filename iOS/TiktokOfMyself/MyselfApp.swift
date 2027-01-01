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
                    MarketEntry(api: diagram) { self.diagram = nil }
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
                } else if ProcessInfo.processInfo.arguments.contains("--test-btc-diagram") ||
                            ProcessInfo.processInfo.arguments.contains("--test-btc-intro") {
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

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        GeometryReader { area in
            ScrollView {
                content(in: area.size).disabled(preparing != nil)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background {
            GeometryReader { canvas in
                Image("HomeBackdrop")
                    .resizable().scaledToFill()
                    .frame(width: canvas.size.width, height: canvas.size.height)
                    .clipped()
                    .overlay {
                        LinearGradient(stops: [
                            .init(color: .black.opacity(0.38), location: 0),
                            .init(color: .clear, location: 0.24),
                            .init(color: .clear, location: 0.38),
                            .init(color: .black.opacity(0.30), location: 0.55)
                        ], startPoint: .top, endPoint: .bottom)
                    }
                    .accessibilityHidden(true)
            }
            .background(Color.ink)
            .ignoresSafeArea()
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

    private func content(in size: CGSize) -> some View {
        let compact = size.height < 680
        let spacing: CGFloat = compact ? 12 : 16
        let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: spacing),
                            count: dynamicTypeSize.isAccessibilitySize ? 1 : 2)

        return VStack(alignment: .leading, spacing: spacing) {
            brand
            Spacer(minLength: min(180, size.height * 0.20))
            if let problem {
                Text(problem).font(.footnote).foregroundStyle(.orange)
                    .padding(12).background(.black.opacity(0.72), in: .rect(cornerRadius: 14))
            }
            if let entering {
                manualConnection(to: entering)
            } else {
                LazyVGrid(columns: columns, spacing: spacing) {
                    Button { preparing = ScanRequest(target: .video) } label: {
                        HomeTile(title: "我的视频", detail: "扫描电脑二维码",
                                 symbol: "play.rectangle.fill", tint: .mintAccent)
                    }
                    Button { preparing = ScanRequest(target: .upload) } label: {
                        HomeTile(title: "文件上传", detail: "扫码上传到电脑",
                                 symbol: "arrow.up.doc.fill", tint: Color(red: 0.38, green: 0.75, blue: 1))
                    }
                    Button { preparing = ScanRequest(target: .btc, checkPrevious: true) } label: {
                        HomeTile(title: "实时行情", detail: "扫描 BTC/USDT",
                                 symbol: "chart.line.uptrend.xyaxis", tint: Color(red: 1, green: 0.72, blue: 0.32),
                                 checking: preparing?.checkPrevious == true)
                    }
                    Menu {
                        Button("粘贴配对链接") { enter(.video) }
                        Button("粘贴上传链接") { enter(.upload) }
                        Button("粘贴图表地址") { enter(.btc) }
                    } label: {
                        HomeTile(title: "手动连接", detail: "粘贴链接或地址",
                                 symbol: "link", tint: Color(red: 0.74, green: 0.64, blue: 1))
                    }
                    .menuIndicator(.hidden)
                }
                .buttonStyle(.plain)
            }
            VStack(spacing: 6) {
                Label("请将 iPhone 和电脑连接到同一 Wi-Fi", systemImage: "wifi")
                    .font(.footnote).foregroundStyle(.white.opacity(0.88))
                Text("仅在可信局域网使用，HTTP 传输未加密。")
                    .font(.caption).foregroundStyle(.white.opacity(0.65))
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.top, compact ? 0 : 6)
        }
        .padding(.horizontal, compact ? 20 : 24)
        .padding(.top, compact ? 12 : 20)
        .padding(.bottom, compact ? 10 : 16)
        .frame(maxWidth: 450, minHeight: size.height)
        .frame(maxWidth: .infinity)
    }

    private var brand: some View {
        HStack(spacing: 10) {
            Image("Mark").resizable().frame(width: 46, height: 46)
                .clipShape(.rect(cornerRadius: 13)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("独映").font(.title2.bold())
                    if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                       let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
                        Text("v\(version) (\(build))")
                            .font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.75))
                            .accessibilityLabel("版本 \(version)，构建号 \(build)")
                    }
                }
                Text("TiktokOfMyself").font(.subheadline).foregroundStyle(.white.opacity(0.8))
            }
        }
        .shadow(color: .black.opacity(0.75), radius: 6, y: 2)
    }

    private func manualConnection(to target: Target) -> some View {
        VStack(spacing: 12) {
            TextField(target.placeholder, text: $link)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .keyboardType(.URL).padding().background(.white.opacity(0.1), in: .rect(cornerRadius: 14))
                .onSubmit { connect(link, to: target) }
            Button { connect(link, to: target) } label: {
                Label(target == .btc ? "连接 BTC/USDT" : target == .upload ? "打开上传页" : "连接电脑",
                      systemImage: "link")
                    .frame(maxWidth: .infinity).font(.headline).padding(.vertical, 17)
                    .foregroundStyle(Color.ink).background(Color.mintAccent, in: .rect(cornerRadius: 16))
            }
            Button("返回扫码") { enter(nil) }.frame(minHeight: 44)
        }
        .padding(16)
        .background(.ultraThinMaterial, in: .rect(cornerRadius: 24))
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

private struct HomeTile: View {
    let title: String
    let detail: String
    let symbol: String
    let tint: Color
    var checking = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        let caption = checking ? "正在检查上次地址…" : detail
        shape.fill(.ultraThinMaterial)
            .overlay {
                shape.fill(LinearGradient(colors: [tint.opacity(0.17), .clear, .black.opacity(0.16)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .overlay {
                shape.strokeBorder(LinearGradient(colors: [tint.opacity(0.6), .white.opacity(0.12), tint.opacity(0.22)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
            }
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                VStack(spacing: 6) {
                    Group {
                        if checking {
                            ProgressView().tint(tint)
                        } else {
                            Image(systemName: symbol)
                                .font(.system(size: 42, weight: .medium))
                                .foregroundStyle(LinearGradient(colors: [.white, tint, tint.opacity(0.85)],
                                                                startPoint: .topLeading, endPoint: .bottomTrailing))
                                .shadow(color: tint.opacity(0.28), radius: 12, y: 4)
                        }
                    }
                    .frame(height: 50)
                    .padding(.bottom, 6)
                    Text(title).font(.title3.bold()).foregroundStyle(.white)
                    Text(caption).font(.footnote).foregroundStyle(.white.opacity(0.76))
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(8)
            }
            .contentShape(shape)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(title)，\(caption)")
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
