import SwiftUI
import AVFoundation
import VisionKit

extension Color {
    static let mintAccent = Color(red: 0.47, green: 0.965, blue: 0.81)
    static let ink = Color(red: 0.063, green: 0.086, blue: 0.098)
}

// Keep the video feed in portrait. Only the chart opts in to landscape.
final class OrientationDelegate: NSObject, UIApplicationDelegate {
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

    var body: some Scene {
        WindowGroup {
            Group {
                if let diagram {
                    DiagramView(api: diagram) { self.diagram = nil }
                } else if let feed {
                    FeedView(feed: feed) { self.feed = nil }
                } else {
                    PairingView(paired: { feed = Feed(api: $0) }, chart: { diagram = $0 })
                }
            }
            .onChange(of: diagram != nil) { _, active in orientation.showDiagram(active) }
            #if targetEnvironment(simulator)
            .onAppear {
                if ProcessInfo.processInfo.arguments.contains("--test-btc-diagram") {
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
        case video, btc
        var id: String { rawValue }
    }
    private struct ScanRequest: Equatable {
        let target: Target
        var checkPrevious = false
    }
    var paired: (LibraryAPI) -> Void
    var chart: (DiagramAPI) -> Void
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
                    Text(target == .btc ? "扫描 BTC/USDT 图表上的局域网二维码" : "扫描独映电脑端二维码")
                    Button("取消") { scanning = nil }
                }.padding().background(.ultraThinMaterial, in: .rect(cornerRadius: 20)).padding()
            }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 20) {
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
            Text("只刷自己的\n视频。").font(.system(size: 50, weight: .bold)).lineSpacing(4)
            Text("电脑打开独映，选择视频文件夹。\n让 iPhone 和电脑连接同一 Wi-Fi。")
                .lineSpacing(6).foregroundStyle(.secondary)
            Spacer()
            if let problem { Text(problem).font(.footnote).foregroundStyle(.orange) }
            if let target = entering {
                TextField(target == .btc ? "粘贴 BTC/USDT 局域网地址" : "粘贴电脑端配对链接", text: $link)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .keyboardType(.URL).padding().background(.white.opacity(0.08), in: .rect(cornerRadius: 14))
                    .onSubmit { connect(link, to: target) }
            }
            VStack(spacing: 12) {
                Button {
                    if let entering { connect(link, to: entering) } else { preparing = ScanRequest(target: .video) }
                } label: {
                    Label(entering == nil ? "扫描电脑二维码" : entering == .btc ? "连接 BTC/USDT" : "连接电脑",
                          systemImage: entering == nil ? "qrcode.viewfinder" : "link")
                        .frame(maxWidth: .infinity).font(.headline).padding(.vertical, 17)
                        .foregroundStyle(Color.ink).background(Color.mintAccent, in: .rect(cornerRadius: 16))
                }
                if entering == nil {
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
                    Button("粘贴配对链接") { enter(.video) }
                    Button("粘贴图表地址") { enter(.btc) }
                } else {
                    Button("返回扫码") { enter(nil) }
                }
            }.frame(maxWidth: .infinity)
            Text("仅在可信局域网中使用，视频和图表通过 HTTP 传输。")
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
        }.padding(28)
    }

    private func enter(_ target: Target?) {
        entering = target
        problem = nil
        link = ""
    }

    private func connect(_ value: String, to target: Target) {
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
            problem = target == .btc ? "相机不可用，请粘贴图表的局域网地址。" : "相机不可用，请粘贴配对链接。"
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
