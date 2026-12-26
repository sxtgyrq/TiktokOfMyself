import SwiftUI
import AVFoundation
import VisionKit

extension Color {
    static let mintAccent = Color(red: 0.47, green: 0.965, blue: 0.81)
    static let ink = Color(red: 0.063, green: 0.086, blue: 0.098)
}

@main
struct MyselfApp: App {
    @State private var feed: Feed?

    var body: some Scene {
        WindowGroup {
            Group {
                if let feed {
                    FeedView(feed: feed) { self.feed = nil }
                } else {
                    PairingView { feed = Feed(api: $0) }
                }
            }
            .tint(.mintAccent)
            .preferredColorScheme(.dark)
        }
    }
}

struct PairingView: View {
    var paired: (LibraryAPI) -> Void
    @State private var link = ""
    @State private var scanning = false
    @State private var entering = false
    @State private var problem: String?

    var body: some View {
        ZStack {
            Color.ink.ignoresSafeArea()
            RadialGradient(colors: [.mintAccent.opacity(0.17), .clear],
                           center: .topTrailing, startRadius: 0, endRadius: 430).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    Image("Mark").resizable().frame(width: 44, height: 44).clipShape(.rect(cornerRadius: 12))
                    Text("独映").font(.title2.bold())
                    Text("TiktokOfMyself").foregroundStyle(.secondary).font(.subheadline)
                }
                Spacer()
                Text("只刷自己的\n视频。").font(.system(size: 50, weight: .bold)).lineSpacing(4)
                Text("电脑打开独映，选择视频文件夹。\n让 iPhone 和电脑连接同一 Wi-Fi。")
                    .lineSpacing(6).foregroundStyle(.secondary)
                Spacer()
                if let problem { Text(problem).font(.footnote).foregroundStyle(.orange) }
                if entering {
                    TextField("粘贴电脑端配对链接", text: $link)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .keyboardType(.URL).padding().background(.white.opacity(0.08), in: .rect(cornerRadius: 14))
                        .onSubmit { connect(link) }
                }
                Button {
                    if entering { connect(link) } else { Task { await scan() } }
                } label: {
                    Label(entering ? "连接电脑" : "扫描电脑二维码", systemImage: entering ? "link" : "qrcode.viewfinder")
                        .frame(maxWidth: .infinity).font(.headline).padding(.vertical, 17)
                        .foregroundStyle(Color.ink).background(Color.mintAccent, in: .rect(cornerRadius: 16))
                }
                Button(entering ? "返回扫码" : "粘贴配对链接") { entering.toggle(); problem = nil }
                    .frame(maxWidth: .infinity)
                Text("仅在可信局域网中使用，视频通过 HTTP 传输。")
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }.padding(28)
        }
        .sheet(isPresented: $scanning) {
            ZStack(alignment: .bottom) {
                QRScanner { value in scanning = false; connect(value) }
                    .ignoresSafeArea()
                Button("取消") { scanning = false }.padding().background(.ultraThinMaterial, in: Capsule())
            }
        }
    }

    private func connect(_ value: String) {
        guard let api = LibraryAPI(value) else {
            problem = "链接无效，请使用电脑端当前的局域网二维码。"
            return
        }
        paired(api)
    }

    private func scan() async {
        guard DataScannerViewController.isSupported, await AVCaptureDevice.requestAccess(for: .video),
              DataScannerViewController.isAvailable else {
            problem = "相机不可用，请粘贴配对链接。"
            entering = true
            return
        }
        scanning = true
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
