import SwiftUI

/// Holds a single immutable draft snapshot. Closing this presentation simply
/// reveals the original editor and live chart, including their scroll positions.
struct DiagramPreviewView: View {
    let rule: DiagramAlertRule
    let request: (DiagramAlertRule) async throws -> DiagramAlertPreview
    @Environment(\.dismiss) private var dismiss
    @State private var data: DiagramAlertPreview?
    @State private var error: String?
    @State private var retry = 0
    @State private var path: [Date] = []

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
            .navigationDestination(for: Date.self) { time in
                if let data, let match = data.matches.first(where: { $0.time == time }) {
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
                    if args.contains("--test-btc-match") {
                        try await Task.sleep(for: .seconds(1))
                        path = [first.time]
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
                    Text("\(rule.allowLong ? "做多" : "做空") · 追溯 \(rule.minutes) 分钟 · \(rule.periods.count) 个周期")
                    Text(DiagramStyle.date.string(from: data.start) + " – " +
                         DiagramStyle.date.string(from: data.end) + " 北京时间")
                        .font(.caption.monospacedDigit()).foregroundStyle(DiagramStyle.muted)
                }
                statistics(data)
                Text("仅试算当前参数，不保存、不推送。连续满足只计一次。")
                    .font(.caption).foregroundStyle(DiagramStyle.muted)
                if data.coveredMinutes < data.windowMinutes {
                    Text("有 \(data.windowMinutes - data.coveredMinutes) 分钟缺少完整数据，含追溯所需的历史点。匹配次数和持续时长可能不完整。")
                        .font(.caption).foregroundStyle(.orange)
                }
                if data.matches.isEmpty {
                    Text(data.coveredMinutes == 0 ? "数据不足，暂时无法判断。" : "有完整数据的时段内未找到匹配。")
                        .padding(.vertical, 20).frame(maxWidth: .infinity)
                } else {
                    HStack {
                        Text("最近 \(data.matches.count) 次").font(.headline)
                        Spacer()
                        Text("点击查看当时走势").font(.caption).foregroundStyle(DiagramStyle.muted)
                    }
                    VStack(spacing: 0) {
                        ForEach(data.matches) { match in
                            NavigationLink(value: match.time) { row(match) }
                            if match.time != data.matches.last?.time { Divider() }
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
            Divider()
            HStack(spacing: 0) {
                metric("最长持续", minutes(data.longestMinutes))
                metric("最短持续", minutes(data.shortestMinutes))
                metric("平均持续", minutes(data.averageMinutes))
            }
        }.padding(.vertical, 14).padding(.horizontal, 6)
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
        return HStack(spacing: 10) {
            Text(DiagramStyle.date.string(from: match.time)).monospacedDigit()
                .foregroundStyle(DiagramStyle.text)
            Text(long ? "做多" : "做空").bold().foregroundStyle(long ? DiagramStyle.long : DiagramStyle.short)
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(match.durationMinutes) 分钟").foregroundStyle(DiagramStyle.text)
                if match.incomplete { Text("有缺口").font(.caption).foregroundStyle(.orange) }
                if match.ongoing { Text("持续中").font(.caption).foregroundStyle(DiagramStyle.blue) }
            }
            Image(systemName: "chevron.right").font(.caption)
        }.lineLimit(1).minimumScaleFactor(0.75)
            .frame(minHeight: 48).padding(.vertical, 3).contentShape(Rectangle())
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

    init(data: DiagramAlertPreview, match: DiagramAlertPreview.Match, rule: DiagramAlertRule) {
        self.data = data
        self.match = match
        self.rule = rule
        traces = Dictionary(uniqueKeysWithValues: match.traces.map { ($0.minutes, $0) })
        let earliest = match.traces.map(\.start).min() ?? match.time
        let step = Double((rule.periods.max() ?? 60) * 60)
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
            Divider()
            DiagramPlots(series: data.series, periods: focused.map { [$0] } ?? rule.periods.sorted(by: >),
                         start: window.start, end: window.end, split: true, showL5: true, showS5: true,
                         locked: locked, toggleLock: { locked.toggle() },
                         focus: { focused = focused == $0 ? nil : $0; topPeriod = nil },
                         pan: pan, zoom: available.duration / window.duration,
                         cursor: $cursor, topPeriod: $topPeriod, legendPeriod: .constant(nil),
                         traces: traces, replay: replay,
                         footer: DiagramFooter(data: nil, offline: false, locked: locked, cursor: $cursor))
        }
        .background(DiagramStyle.background.ignoresSafeArea())
        .foregroundStyle(DiagramStyle.text)
        .navigationTitle("历史试算 · " + DiagramStyle.date.string(from: match.time))
        .navigationBarTitleDisplayMode(.inline)
        #if targetEnvironment(simulator)
        .onAppear {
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
                Text("追溯 \(rule.minutes) 分钟")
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
