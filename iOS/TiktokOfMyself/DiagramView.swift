import SwiftUI
import CoreImage.CIFilterBuiltins

enum DiagramStyle {
    static let background = Color(red: 12/255, green: 16/255, blue: 24/255)
    static let panel = Color(red: 18/255, green: 25/255, blue: 36/255)
    static let border = Color(red: 40/255, green: 50/255, blue: 70/255)
    static let text = Color(red: 237/255, green: 243/255, blue: 252/255)
    static let muted = Color(red: 159/255, green: 174/255, blue: 196/255)
    static let blue = Color(red: 171/255, green: 211/255, blue: 255/255)
    static let selected = Color(red: 39/255, green: 67/255, blue: 99/255)
    static let long = Color(red: 70/255, green: 223/255, blue: 175/255)
    static let short = Color(red: 255/255, green: 123/255, blue: 145/255)

    static func beijing(_ pattern: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
        f.dateFormat = pattern
        return f
    }
    static let clock = beijing("HH:mm:ss")
    static let date = beijing("MM-dd HH:mm")
}

struct DiagramView: View {
    let api: DiagramAPI
    let close: () -> Void
    @Environment(\.scenePhase) private var phase
    @State private var timeline = DiagramTimeline()
    @State private var filters = DiagramFilters()
    @State private var folded = false
    @State private var sharing = false
    @State private var received: Date?
    @State private var problem: String?
    @State private var rangeProblem: String?
    @State private var requestedHours: Int?
    @State private var retry = 0
    @State private var qr: UIImage?
    @State private var alerts: DiagramAlertSnapshot?
    // Scoped to this chart. Never put edit credentials in the QR, URL or saved address.
    @State private var editToken: String?
    @State private var alertGeneration = 0
    @State private var alertsUnavailable = false
    @State private var showingAlerts = false
    @State private var selectedRule: String?
    @State private var showTrace = true
    @State private var replay = 0
    @State private var focusGeneration = 0
    @State private var savedView: (filters: DiagramFilters, viewport: DiagramTimeline.Viewport)?

    private var enabled: [DiagramAlertRule] { alerts?.rules.filter(\.enabled) ?? [] }
    private var active: DiagramAlertRule? { enabled.first { $0.id == selectedRule } ?? enabled.first }
    private var result: DiagramAlertResult? { alerts?.results.first { $0.id == active?.id } }
    private var traces: [Int: DiagramAlertTrace] {
        guard showTrace, !alertsUnavailable, alerts?.error == nil, let result else { return [:] }
        return Dictionary(uniqueKeysWithValues: result.traces.map { ($0.minutes, $0) })
    }

    var body: some View {
        GeometryReader { area in
            let wide = area.size.width > area.size.height && area.size.width >= 480
            let short = area.size.height < (wide ? 360 : 700)
            VStack(spacing: wide ? 4 : 7) {
                if !folded && !(wide && short) { header(wide: wide) }
                VStack(spacing: 0) {
                    DiagramControls(timeline: $timeline, filters: $filters, folded: $folded,
                                    requested: $requestedHours, wide: wide, short: short,
                                    clock: clock, close: close, share: { sharing = true },
                                    alertActive: !enabled.isEmpty && !alertsUnavailable && alerts?.muted == false,
                                    showAlerts: { showingAlerts = true })
                    Divider().overlay(DiagramStyle.border)
                    if !folded, let active, let result, timeline.latest != nil, alerts?.error == nil {
                        DiagramTraceBar(rules: enabled, current: active, result: result,
                                        focused: savedView != nil, offline: alertsUnavailable,
                                        wide: wide, visible: $showTrace, choose: select,
                                        play: replayTrace, focus: toggleFocus)
                        Divider().overlay(DiagramStyle.border)
                    }
                    if timeline.latest != nil {
                        plots
                    } else {
                        waiting
                    }
                }
                .background(DiagramStyle.panel)
                .clipShape(.rect(topLeadingRadius: 11, topTrailingRadius: 11))
                .overlay(UnevenRoundedRectangle(topLeadingRadius: 11, topTrailingRadius: 11)
                    .strokeBorder(DiagramStyle.border, lineWidth: 1))
            }
            .padding(.horizontal, wide ? 5 : 9).padding(.top, 4)
        }
        .background(DiagramStyle.background.ignoresSafeArea())
        .foregroundStyle(DiagramStyle.text)
        .buttonStyle(.plain)
        .tint(DiagramStyle.blue)
        .onAppear { qr = makeQR() }
        .sheet(isPresented: $sharing) { sharePanel }
        .sheet(isPresented: $showingAlerts) {
            DiagramAlertPanel(snapshot: alerts, offline: alertsUnavailable, now: timeline.latest?.now,
                              authorize: authorizeAlerts, save: saveAlerts, testSound: testAlertSound) { rule in
                showingAlerts = false
                focusRule(rule)
            }
        }
        .alert("时间范围更新失败", isPresented: Binding(get: { rangeProblem != nil },
                  set: { if !$0 { rangeProblem = nil } })) {
            Button("好") { rangeProblem = nil }
        } message: { Text(rangeProblem ?? "") }
        .task(id: phase == .active ? retry : -1) {
            if phase == .active { await poll() }
        }
        .task(id: phase == .active && timeline.latest != nil) {
            if phase == .active && timeline.latest != nil { await pollAlerts() }
        }
        .task(id: requestedHours) {
            guard let hours = requestedHours else { return }
            do {
                try await api.setHours(hours)
                try Task.checkCancellation()
                timeline.cursor = nil
                retry += 1
            } catch {
                if Task.isCancelled { return }
                rangeProblem = error.localizedDescription
            }
            requestedHours = nil
        }
    }

    // One in-flight request at a time. The previous plot stays readable on connection loss.
    @MainActor private func poll() async {
        while !Task.isCancelled {
            do {
                let data = try await api.snapshot()
                try Task.checkCancellation()
                timeline.update(data)
                api.rememberIfValid(data)
                received = Date()
                problem = nil
            } catch {
                if Task.isCancelled { return }
                problem = error.localizedDescription
            }
            do { try await Task.sleep(for: .milliseconds(problem == nil ? 900 : 2500)) }
            catch { return }
        }
    }

    @MainActor private func applyAlerts(_ next: DiagramAlertSnapshot) {
        let old = active
        let revised = alerts?.revision != next.revision
        if next.canEdit != true { editToken = nil }
        if next != alerts { alerts = next }
        alertsUnavailable = false
        if revised {
            if let current = active {
                selectedRule = current.id
                if savedView != nil && old != current { focusRule(current) }
            } else {
                selectedRule = nil
                restoreView()
            }
        }
        #if targetEnvironment(simulator)
        if old == nil, let current = active {
            let args = ProcessInfo.processInfo.arguments
            if args.contains("--test-btc-focused") { focusRule(current) }
            if args.contains("--test-btc-alerts") || args.contains("--test-btc-editor") {
                showingAlerts = true
            }
        }
        #endif
    }

    @MainActor private func authorizeAlerts(_ code: String) async throws {
        let token = try await api.authorizeAlerts(code)
        let next = try await api.alerts(token: token)
        guard next.canEdit == true else { throw DiagramEditError.authorization }
        alertGeneration += 1
        editToken = token
        applyAlerts(next)
    }

    @MainActor private func saveAlerts(_ rules: [DiagramAlertRule], revision: Int64) async throws {
        guard let token = editToken else { throw DiagramEditError.authorization }
        do {
            let next = try await api.saveAlerts(rules, revision: revision, token: token)
            alertGeneration += 1
            applyAlerts(next)
        } catch {
            // A stale revision must be resolved by the user, never retried as a write.
            if let current = try? await api.alerts(token: token) {
                alertGeneration += 1
                applyAlerts(current)
            }
            throw error
        }
    }

    @MainActor private func testAlertSound() async throws {
        guard let token = editToken else { throw DiagramEditError.authorization }
        try await api.testAlertSound(token: token)
    }

    // Never let a poll started before authorization or a save overwrite its response.
    @MainActor private func pollAlerts() async {
        #if targetEnvironment(simulator)
        if api.base == DiagramAPI.simulatorFixture.base &&
            ProcessInfo.processInfo.arguments.contains("--test-btc-editor") {
            editToken = try? await api.authorizeAlerts("01234567")
        }
        #endif
        while !Task.isCancelled {
            let generation = alertGeneration
            do {
                let next = try await api.alerts(token: editToken)
                try Task.checkCancellation()
                if generation == alertGeneration { applyAlerts(next) }
            } catch {
                if Task.isCancelled { return }
                if generation == alertGeneration { alertsUnavailable = true }
            }
            do { try await Task.sleep(for: .seconds(alertsUnavailable ? 10 : 4)) }
            catch { return }
        }
    }

    private func select(_ rule: DiagramAlertRule) {
        selectedRule = rule.id
        if savedView != nil { focusRule(rule) } else { replayTrace() }
    }

    private func replayTrace() {
        guard let active else { return }
        if filters.selected.isDisjoint(with: active.periods) {
            focusRule(active)
        } else {
            showTrace = true
            replay += 1
        }
    }

    private func toggleFocus() {
        if savedView != nil { restoreView() }
        else if let active { focusRule(active) }
    }

    private func focusRule(_ rule: DiagramAlertRule) {
        if savedView == nil { savedView = (filters, timeline.viewport) }
        selectedRule = rule.id
        filters.selected = Set(rule.periods)
        filters.expanded = false
        filters.showCycles = rule.periods.contains { DiagramPeriods.cycles.contains($0) }
        filters.split = true
        filters.long = true
        filters.short = true
        timeline.focusTrace(minutes: rule.minutes, longestPeriod: rule.periods.max() ?? 60)
        showTrace = true
        focusGeneration += 1
        replay += 1
    }

    private func restoreView() {
        guard let prior = savedView else { return }
        savedView = nil
        filters = prior.filters
        timeline.restore(prior.viewport)
        focusGeneration += 1
    }

    private var clock: DiagramClock {
        DiagramClock(synced: received, server: timeline.latest?.now, offline: problem != nil, compact: folded)
    }

    private var plots: some View {
        DiagramPlots(series: timeline.series, periods: filters.visible, start: timeline.visibleStart,
                     end: timeline.visibleEnd, split: filters.split, showL5: filters.long, showS5: filters.short,
                     locked: timeline.locked, toggleLock: { timeline.toggleLock() },
                     focus: { filters.focus($0) }, pan: { timeline.pan(by: $0) }, zoom: timeline.zoom,
                     cursor: $timeline.cursor, traces: traces, replay: replay, footer: DiagramFooter(data: timeline.latest,
                         offline: problem != nil, locked: timeline.locked, cursor: $timeline.cursor))
            .id(focusGeneration)
    }

    private var waiting: some View {
        VStack(spacing: 12) {
            if let problem {
                Image(systemName: "wifi.exclamationmark").font(.title2)
                Text("未连接到 BTC/USDT 图表").font(.headline)
                Text(problem).lineLimit(3)
                Text("确认电脑已启动 diagram，并允许独映访问同一局域网。").foregroundStyle(DiagramStyle.muted)
                Button("立即重试") { retry += 1 }.foregroundStyle(DiagramStyle.blue)
            } else {
                ProgressView()
                Text("正在连接图表服务")
            }
        }
        .multilineTextAlignment(.center).font(.footnote).padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func header(wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                DiagramBack(close: close)
                Button { sharing = true } label: {
                    if let qr {
                        Image(uiImage: qr).interpolation(.none).resizable().scaledToFit()
                            .padding(3).frame(width: wide ? 34 : 40, height: wide ? 34 : 40)
                            .background(.white, in: .rect(cornerRadius: 5))
                    } else { Image(systemName: "qrcode") }
                }.accessibilityLabel("放大局域网二维码")
                VStack(alignment: .leading, spacing: 2) {
                    Text("BTC / USDT").font(.system(size: wide ? 16 : 18, weight: .bold))
                    if !wide { Text("OKX · 现货").font(.caption).foregroundStyle(DiagramStyle.muted) }
                }.fixedSize()
                if wide { address }
                Spacer(minLength: 2)
                clock
            }
            if !wide { address }
        }.padding(.horizontal, 4)
    }

    private var address: some View {
        Button { sharing = true } label: {
            HStack(spacing: 6) {
                Text("局域网地址").foregroundStyle(DiagramStyle.muted)
                Text(api.base.absoluteString).fontDesign(.monospaced).foregroundStyle(DiagramStyle.blue)
            }.font(.system(size: 12)).lineLimit(1).minimumScaleFactor(0.8)
        }
    }

    private var sharePanel: some View {
        VStack(spacing: 20) {
            Text("手机扫码查看").font(.headline)
            if let qr {
                Image(uiImage: qr).interpolation(.none).resizable().scaledToFit()
                    .padding(22).frame(maxWidth: 250, maxHeight: 250)
                    .background(.white, in: .rect(cornerRadius: 16))
            }
            Text("请将手机和电脑连接到同一局域网").font(.subheadline)
            Text(api.base.absoluteString).font(.footnote.monospaced()).textSelection(.enabled)
            Button("关闭") { sharing = false }.buttonStyle(.bordered)
        }.padding().presentationDetents([.medium, .large])
    }

    private func makeQR() -> UIImage? {
        let generator = CIFilter.qrCodeGenerator()
        generator.message = Data(api.base.absoluteString.utf8)
        generator.correctionLevel = "M"
        guard let output = generator.outputImage,
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: image)
    }
}

struct DiagramBack: View {
    let close: () -> Void
    var body: some View {
        Button(action: close) {
            Image(systemName: "chevron.left").font(.system(size: 15, weight: .semibold))
                .foregroundStyle(DiagramStyle.blue).frame(width: 24, height: 32).contentShape(Rectangle())
        }.accessibilityLabel("返回独映首页")
    }
}

struct DiagramClock: View {
    let synced: Date?
    let server: Date?
    let offline: Bool
    let compact: Bool
    @Environment(\.verticalSizeClass) private var vertical

    var body: some View {
        let status = offline ? "连接中断" : synced == nil ? "连接中" : "实时连接"
        let tint = offline ? DiagramStyle.short : synced == nil ? DiagramStyle.muted : DiagramStyle.long
        let layout = compact || vertical == .compact
            ? AnyLayout(HStackLayout(spacing: 5)) : AnyLayout(VStackLayout(alignment: .trailing, spacing: 3))
        layout {
            HStack(spacing: 5) {
                Circle().fill(tint).frame(width: 6, height: 6)
                if !compact { Text(status).foregroundStyle(tint) }
            }.accessibilityLabel(status)
            TimelineView(.periodic(from: .now, by: 1)) { tick in
                let now = server?.addingTimeInterval(tick.date.timeIntervalSince(synced ?? tick.date)) ?? tick.date
                Text(DiagramStyle.clock.string(from: now) + " UTC+8")
                    .font(.system(size: compact ? 11 : 12, design: .monospaced))
                    .foregroundStyle(compact ? DiagramStyle.text : DiagramStyle.muted)
            }
        }.font(.system(size: 12)).lineLimit(1).minimumScaleFactor(0.8)
    }
}

struct DiagramFooter: View {
    let data: DiagramSnapshot?
    let offline: Bool
    let locked: Bool
    @Binding var cursor: Date?
    var body: some View {
        if let data {
            VStack(alignment: .leading, spacing: 8) {
                Divider().overlay(DiagramStyle.border)
                HStack {
                    Text(offline ? "连接中断，保留上次读数，正在重连" : data.status)
                        .foregroundStyle(offline ? DiagramStyle.short : DiagramStyle.blue)
                    Spacer(minLength: 6)
                    ProgressView(value: Double(data.count), total: Double(data.expected))
                        .tint(DiagramStyle.long).frame(width: 54)
                    Text("\(data.count) / \(data.expected)").monospacedDigit()
                }
                if let cursor {
                    Button("取消固定 · " + DiagramStyle.date.string(from: cursor)) { self.cursor = nil }
                        .foregroundStyle(DiagramStyle.blue).disabled(locked)
                }
                ForEach(data.errors.keys.sorted(), id: \.self) { m in
                    Text("\(m) 分钟 · \(data.errors[m] ?? "")").foregroundStyle(DiagramStyle.short)
                }
                Text("北京时间 UTC+8 · K 线完结时间 · 缺失时段留空")
                Text("轻点周期名称单独查看 · 用 ＋ / − 缩放 · 放大后左右滑动")
            }.font(.system(size: 11)).foregroundStyle(DiagramStyle.muted)
                .padding(.horizontal, 10).padding(.bottom, 12)
        }
    }
}
