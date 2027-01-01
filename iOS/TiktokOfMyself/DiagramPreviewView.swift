import SwiftUI

private extension DiagramAlertPreview.Outcome {
    var title: String {
        switch self {
        case .takeProfit: return "止盈"
        case .liquidation: return "模拟爆仓"
        case .untouched: return "尚未触及"
        case .pending: return "待收线"
        case .missing: return "行情缺失"
        case .ambiguous: return "顺序不明"
        }
    }

    var tint: Color {
        switch self {
        case .takeProfit: return DiagramStyle.long
        case .liquidation: return DiagramStyle.short
        case .untouched: return DiagramStyle.blue
        case .pending: return DiagramStyle.muted
        case .missing, .ambiguous: return .orange
        }
    }
}

private func simulationPrice(_ value: Double) -> String {
    value.formatted(.number.precision(.fractionLength(2)))
}

private struct SimulationFormula: View {
    let rules: DiagramAlertPreview.SimulationRules
    let isLong: Bool

    var body: some View {
        let side = rules.side(isLong: isLong)
        VStack(alignment: .leading, spacing: 4) {
            Text("\(isLong ? "做多" : "做空")以触发当分钟的\(side.entryPrice.title)为 P。")
            Text("止盈　\(side.takeProfitFormula)")
            Text("模拟爆仓　\(side.liquidationFormula)")
        }.monospacedDigit().fixedSize(horizontal: false, vertical: true)
    }
}

/// Holds a single immutable draft snapshot. Closing this presentation simply
/// reveals the original editor and live chart, including their scroll positions.
struct DiagramPreviewView: View {
    let rule: DiagramAlertRule
    let request: (DiagramAlertRule) async throws -> DiagramAlertPreview
    @Environment(\.dismiss) private var dismiss
    @State private var data: DiagramAlertPreview?
    @State private var error: String?
    @State private var retry = 0
    @State private var path: [DiagramAlertPreview.Match.ID] = []

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                DiagramStyle.background.ignoresSafeArea()
                if let data {
                    results(data)
                } else if let error {
                    VStack(spacing: 16) {
                        Image(systemName: "exclamationmark.circle").font(.title)
                        Text(error).multilineTextAlignment(.center)
                        Button("重新试算") { retry += 1 }.buttonStyle(.bordered)
                    }.padding()
                } else {
                    ProgressView("正在查找近 7 天的匹配位置…")
                }
            }
            .navigationTitle("匹配位置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("返回预警") { dismiss() }
                }
            }
            .navigationDestination(for: DiagramAlertPreview.Match.ID.self) { id in
                if let data, let match = data.matches.first(where: { $0.id == id }) {
                    DiagramMatchView(data: data, match: match, rule: rule)
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(DiagramStyle.blue)
        .task(id: retry) {
            error = nil
            do {
                let result = try await request(rule)
                try Task.checkCancellation()
                data = result
                #if targetEnvironment(simulator)
                let args = ProcessInfo.processInfo.arguments
                if let first = result.matches.first {
                    if args.contains("--test-btc-preview") {
                        try? Data().write(to: URL.documentsDirectory.appending(path: "preview-ready"))
                    }
                    if args.contains("--test-btc-match") || args.contains("--test-btc-breakoutMatch") {
                        try await Task.sleep(for: .seconds(1))
                        path = [first.id]
                    }
                }
                #endif
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func results(_ data: DiagramAlertPreview) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(rule.name).bold()
                    if rule.isBreakout {
                        Text("2.0 · \(rule.indicator) ≥ \(String(rule.threshold)) · 连续 \(rule.consecutiveCount) 次 · 强突破 ≥ \(String(rule.strongThreshold))")
                        Text("\(rule.periods.count) 个周期独立判断 · \(rule.windowLabel)")
                    } else {
                        Text("\(rule.version) · \(rule.allowLong ? "做多" : "做空") · 追溯 \(rule.minutes) 分钟 · \(rule.periods.count) 个周期")
                        if rule.isTimedTrend { Text("北京时间 \(rule.windowLabel) · 仅统计时段内触发，不补发") }
                    }
                    Text(DiagramStyle.date.string(from: data.start) + " – " +
                         DiagramStyle.date.string(from: data.end) + " 北京时间")
                        .font(.caption.monospacedDigit()).foregroundStyle(DiagramStyle.muted)
                }
                statistics(data)
                Text(rule.isBreakout
                     ? "仅试算，不保存、不推送。静音和有声各计一次，只统计指定时段内的提醒，不补发。"
                     : "仅试算当前参数，不保存、不推送。连续满足只计一次。")
                    .font(.caption).foregroundStyle(DiagramStyle.muted)
                if data.coveredMinutes < data.windowMinutes {
                    Text("有 \(data.windowMinutes - data.coveredMinutes) 分钟缺少完整数据，含追溯所需的历史点。匹配次数和持续时长可能不完整。")
                        .font(.caption).foregroundStyle(.orange)
                }
                if let rules = data.simulationRules {
                    simulationOverview(data, rules: rules)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("最近 \(data.matches.count) 次 · 上限 \(data.matchLimit) 次").font(.headline)
                    if !data.matches.isEmpty {
                        Text("点击查看当时走势").font(.caption).foregroundStyle(DiagramStyle.muted)
                    }
                }
                if data.matches.isEmpty {
                    Text(data.coveredMinutes == 0 && !rule.isBreakout ? "数据不足，暂时无法判断。" : "有完整数据的时段内未找到匹配。")
                        .padding(.vertical, 20).frame(maxWidth: .infinity)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(data.matches) { match in
                            NavigationLink(value: match.id) { row(match) }
                            if match.id != data.matches.last?.id { Divider() }
                        }
                    }.padding(.horizontal, 12)
                        .background(DiagramStyle.panel, in: .rect(cornerRadius: 12))
                }
            }.font(.subheadline).padding(14)
        }
    }

    private func statistics(_ data: DiagramAlertPreview) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 0) {
                metric("7 天匹配", "\(data.total) 次")
                metric("日均", String(format: "%.2f 次", data.dailyAverage))
                metric("数据完整率", String(format: "%.2f%%", data.coverage * 100))
            }
            if rule.isBreakout, let silent = data.silentTotal, let alarm = data.alarmTotal {
                Divider()
                HStack(spacing: 0) {
                    metric("静音提醒", "\(silent) 次")
                    metric("有声报警", "\(alarm) 次")
                }
            }
            Divider()
            HStack(spacing: 0) {
                metric("最长持续", minutes(data.longestMinutes))
                metric("最短持续", minutes(data.shortestMinutes))
                metric("平均持续", minutes(data.averageMinutes))
            }
        }.padding(.vertical, 14).padding(.horizontal, 6)
            .background(DiagramStyle.panel, in: .rect(cornerRadius: 12))
    }

    private func simulationOverview(_ data: DiagramAlertPreview, rules: DiagramAlertPreview.SimulationRules) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("历史模拟 · 近 7 天").font(.headline)
            if let summary = data.simulationSummary {
                Text(rule.isBreakout ? "仅模拟 \(data.alarmTotal ?? 0) 次有声报警，静音提醒不开仓。" :
                        "统计全部 \(data.total) 次匹配").font(.caption).foregroundStyle(DiagramStyle.muted)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 78, maximum: 126))], spacing: 10) {
                    ForEach(DiagramAlertPreview.Outcome.allCases, id: \.self) { status in
                        VStack(spacing: 2) {
                            Text(status.title).font(.caption)
                            Text("\(summary[status]) 次").font(.headline.monospacedDigit())
                        }
                        .foregroundStyle(status.tint)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(status.tint.opacity(0.08), in: .rect(cornerRadius: 8))
                    }
                }
            }
            DisclosureGroup("模拟开仓与判定规则 · v\(rules.version)") {
                VStack(alignment: .leading, spacing: 6) {
                    SimulationFormula(rules: rules, isLong: rule.allowLong)
                    Text("触发当分钟收完后，从该根开始逐分钟检查最高价和最低价。每次匹配独立观察至首次触线或回放结束，预警失效不会提前结束模拟。")
                    Text("同一分钟触及两线记为顺序不明。开仓分钟未完结时待收线，缺行情时中断判断。时间均为北京时间，价格单位为 USDT。")
                    Text("仅供历史回放，不代表实际成交，不影响实时预警。")
                }
                .font(.caption).foregroundStyle(DiagramStyle.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
            }
        }
        .padding(12)
        .background(DiagramStyle.panel, in: .rect(cornerRadius: 12))
    }

    private func minutes(_ value: Double?) -> String {
        guard let value else { return "—" }
        return value.formatted(.number.precision(.fractionLength(0...1))) + " 分"
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(spacing: 4) {
            Text(title).font(.caption).foregroundStyle(DiagramStyle.muted)
            Text(value).font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
        }.frame(maxWidth: .infinity)
    }

    private func row(_ match: DiagramAlertPreview.Match) -> some View {
        let long = match.direction == "long"
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(DiagramStyle.date.string(from: match.time)).monospacedDigit()
                    .foregroundStyle(DiagramStyle.text)
                if let period = match.period {
                    Text(period == 60 ? "1 小时" : "\(period) 分钟").foregroundStyle(DiagramStyle.text)
                    Text(match.kind == "alarm" ? "有声" : "静音").bold()
                        .foregroundStyle(match.kind == "alarm" ? .orange : DiagramStyle.blue)
                } else {
                    Text(long ? "做多" : "做空").bold().foregroundStyle(long ? DiagramStyle.long : DiagramStyle.short)
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(match.durationMinutes) 分钟").foregroundStyle(DiagramStyle.text)
                    if match.incomplete { Text("有缺口").font(.caption).foregroundStyle(.orange) }
                    if match.ongoing { Text("持续中").font(.caption).foregroundStyle(DiagramStyle.blue) }
                }
                Image(systemName: "chevron.right").font(.caption)
            }
            if let value = match.value {
                Text("\(rule.indicator) " + String(format: "%.4f", value))
                    .font(.caption.monospacedDigit()).foregroundStyle(long ? DiagramStyle.long : DiagramStyle.short)
            }
            if let s = match.simulation {
                HStack(spacing: 6) {
                    Text(s.status.title).bold().foregroundStyle(s.status.tint)
                    Spacer(minLength: 0)
                    if let entry = s.entryPrice {
                        Text("模拟开仓 \(simulationPrice(entry))").foregroundStyle(DiagramStyle.muted)
                    }
                }.font(.caption.monospacedDigit())
            }
        }.lineLimit(1).minimumScaleFactor(0.75)
            .frame(minHeight: 48).padding(.vertical, 5).contentShape(Rectangle())
    }
}

private struct DiagramSimulationSheet: View {
    let match: DiagramAlertPreview.Match
    let simulation: DiagramAlertPreview.Simulation
    let rules: DiagramAlertPreview.SimulationRules?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("历史模拟 · 北京时间") {
                    LabeledContent(match.direction == "long" ? "做多" : "做空",
                                   value: DiagramStyle.date.string(from: match.time))
                    LabeledContent("模拟结果") {
                        Text(simulation.status.title).bold().foregroundStyle(simulation.status.tint)
                    }
                }
                if let rules {
                    Section("模拟规则 · v\(rules.version)") {
                        SimulationFormula(rules: rules, isLong: match.direction == "long").font(.footnote)
                    }
                }
                if let entry = simulation.entryPrice {
                    Section("价格 · USDT") {
                        LabeledContent("模拟开仓", value: simulationPrice(entry))
                        if let price = simulation.takeProfitPrice {
                            LabeledContent("止盈线", value: simulationPrice(price))
                        }
                        if let price = simulation.liquidationPrice {
                            LabeledContent("模拟爆仓线", value: simulationPrice(price))
                        }
                    }
                }
                if let time = simulation.exitTime {
                    Section("首次触及的 1 分钟 K 线") {
                        LabeledContent("开盘时间", value: DiagramStyle.date.string(from: time))
                        if let high = simulation.exitHigh { LabeledContent("最高价", value: simulationPrice(high)) }
                        if let low = simulation.exitLow { LabeledContent("最低价", value: simulationPrice(low)) }
                    }
                }
                if let time = simulation.missingTime {
                    LabeledContent("首根缺失 K 线", value: DiagramStyle.date.string(from: time))
                }
                Section {
                    switch simulation.status {
                    case .pending: Text("触发当分钟尚未完结，暂时没有模拟开仓价。")
                    case .missing: Text("行情不连续，模拟在第一根缺失的 K 线处中断。")
                    case .ambiguous: Text("同一根 K 线触及两线，分钟数据无法判断先后。")
                    case .untouched: Text("截至回放结束，两条价格线均未触及。")
                    case .takeProfit, .liquidation: Text("按分钟高低价判定首次触线。所列时间为这一分钟的开始时间。")
                    }
                    Text("仅供历史回放，不代表实际成交，不影响实时预警。")
                }.font(.footnote).foregroundStyle(DiagramStyle.muted)
            }
            .monospacedDigit()
            .navigationTitle("模拟明细").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .preferredColorScheme(.dark)
    }
}

/// Historical navigation is local to this screen. Never adjust the monitor's
/// shared range, unlock the main chart or replace its saved viewport.
private struct DiagramMatchView: View {
    let data: DiagramAlertPreview
    let match: DiagramAlertPreview.Match
    let rule: DiagramAlertRule
    private let available: DateInterval
    private let original: DateInterval
    private let traces: [Int: DiagramAlertTrace]
    @State private var window: DateInterval
    @State private var cursor: Date?
    @State private var locked = false
    @State private var focused: Int?
    @State private var topPeriod: Int?
    @State private var replay = 0
    @State private var showSimulation = false

    init(data: DiagramAlertPreview, match: DiagramAlertPreview.Match, rule: DiagramAlertRule) {
        self.data = data
        self.match = match
        self.rule = rule
        traces = Dictionary(uniqueKeysWithValues: match.traces.map { ($0.minutes, $0) })
        let earliest = match.traces.map(\.start).min() ?? match.time
        let step = Double((match.period ?? rule.periods.max() ?? 60) * 60)
        let lower = min(data.start, earliest.addingTimeInterval(-step))
        let available = DateInterval(start: lower, end: data.end)
        let width = min(available.duration, max(1800, (match.time.timeIntervalSince(earliest) + step) * 1.8))
        let end = min(data.end, max(lower.addingTimeInterval(width), match.time.addingTimeInterval(width * 0.32)))
        let initial = DateInterval(start: end.addingTimeInterval(-width), end: end)
        self.available = available
        original = initial
        _window = State(initialValue: initial)
        _cursor = State(initialValue: match.time)
    }

    var body: some View {
        VStack(spacing: 0) {
            tools
            if let simulation = match.simulation {
                Button {
                    showSimulation = true
                } label: {
                    HStack {
                        Text("历史模拟 · \(simulation.status.title)").foregroundStyle(simulation.status.tint)
                        Spacer()
                        Text("查看明细")
                        Image(systemName: "chevron.right")
                    }
                    .font(.caption.bold()).padding(.horizontal, 12).padding(.vertical, 8)
                    .background(DiagramStyle.panel).contentShape(Rectangle())
                }
                .sheet(isPresented: $showSimulation) {
                    DiagramSimulationSheet(match: match, simulation: simulation, rules: data.simulationRules)
                }
            }
            Divider()
            DiagramPlots(series: data.series, periods: focused.map { [$0] } ?? match.traces.map(\.minutes).sorted(by: >),
                         start: window.start, end: window.end, split: true,
                         showL5: !rule.isBreakout || rule.allowLong, showS5: !rule.isBreakout || rule.allowShort,
                         locked: locked, toggleLock: { locked.toggle() },
                         focus: { focused = focused == $0 ? nil : $0; topPeriod = nil },
                         pan: pan, zoom: available.duration / window.duration,
                         cursor: $cursor, topPeriod: $topPeriod, legendPeriod: .constant(nil),
                         traces: traces, replay: replay,
                         footer: DiagramFooter(data: nil, offline: false, locked: locked, cursor: $cursor),
                         breakout: rule.isBreakout ? rule : nil)
        }
        .background(DiagramStyle.background.ignoresSafeArea())
        .foregroundStyle(DiagramStyle.text)
        .navigationTitle("历史试算 · " + DiagramStyle.date.string(from: match.time))
        .navigationBarTitleDisplayMode(.inline)
        #if targetEnvironment(simulator)
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("--test-btc-breakoutMatch"), rule.isBreakout,
               cursor == match.time, match.kind == "alarm", match.period == 60, traces.count == 1,
               traces[60]?.status == "alarm", window.contains(match.time) {
                try? Data().write(to: URL.documentsDirectory.appending(path: "breakoutMatch-ready"))
            }
            if ProcessInfo.processInfo.arguments.contains("--test-btc-match"), cursor == match.time,
               window.contains(match.time), !traces.isEmpty {
                try? Data().write(to: URL.documentsDirectory.appending(path: "match-ready"))
            }
        }
        #endif
    }

    private var tools: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Text(match.direction == "long" ? "做多" : "做空")
                    .foregroundStyle(match.direction == "long" ? DiagramStyle.long : DiagramStyle.short)
                if let value = match.value {
                    Text((match.kind == "alarm" ? "有声 · " : "静音 · ") + rule.indicator + String(format: " %.4f", value))
                } else {
                    Text("追溯 \(rule.minutes) 分钟")
                }
                Spacer(minLength: 0)
                Button { scale(2) } label: { Image(systemName: "minus").frame(width: 18) }
                    .accessibilityLabel("缩小").disabled(locked || window.duration >= available.duration)
                Button { scale(0.5) } label: { Image(systemName: "plus").frame(width: 18) }
                    .accessibilityLabel("放大").disabled(locked || window.duration <= 600)
                Button("定位重播") {
                    focused = nil
                    topPeriod = nil
                    window = original
                    cursor = match.time
                    replay += 1
                }.disabled(locked)
            }
            .font(.subheadline.bold()).buttonStyle(.bordered)
            if rule.isBreakout {
                HStack {
                    Text("普通 ≥ " + String(rule.threshold)).foregroundStyle(DiagramStyle.blue)
                    Text("连续 \(rule.consecutiveCount) 次").foregroundStyle(DiagramStyle.muted)
                    Text("强突破 ≥ " + String(rule.strongThreshold)).foregroundStyle(.orange)
                }.font(.caption.monospacedDigit())
            }
            HStack {
                Text(DiagramStyle.date.string(from: window.start) + " – " + DiagramStyle.date.string(from: window.end))
                    .monospacedDigit()
                Spacer(minLength: 4)
                Text(locked ? "时间轴已锁定" : "左右滑动看前后")
            }.font(.caption).foregroundStyle(DiagramStyle.muted)
        }
        .lineLimit(1).minimumScaleFactor(0.7)
        .padding(.horizontal, 10).padding(.vertical, 6)
    }

    private func pan(_ seconds: Double) {
        guard !locked else { return }
        move(start: window.start.addingTimeInterval(seconds), duration: window.duration)
    }

    private func scale(_ factor: Double) {
        guard !locked else { return }
        let duration = min(available.duration, max(600, window.duration * factor))
        let anchor = cursor ?? window.start.addingTimeInterval(window.duration / 2)
        let fraction = anchor.timeIntervalSince(window.start) / window.duration
        move(start: anchor.addingTimeInterval(-fraction * duration), duration: duration)
    }

    private func move(start: Date, duration: Double) {
        let bounded = max(available.start, min(start, available.end.addingTimeInterval(-duration)))
        window = DateInterval(start: bounded, duration: duration)
    }
}
