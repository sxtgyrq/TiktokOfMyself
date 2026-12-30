import SwiftUI

private let amber = Color(red: 1, green: 0.8, blue: 0.51)

struct DiagramTraceBar: View {
    let rules: [DiagramAlertRule]
    let current: DiagramAlertRule
    let result: DiagramAlertResult
    let focused, offline, wide: Bool
    @Binding var visible: Bool
    let choose: (DiagramAlertRule) -> Void
    let play, focus: () -> Void

    private var summary: String {
        let hits = result.traces.filter { $0.status == "cross" }.count
        let gaps = result.traces.filter { $0.status == "missing" }.count
        if offline { return "预警离线" }
        if gaps > 0 { return "\(gaps) 个周期缺数据" }
        return hits == 0 ? "无交点" : "\(hits) 个周期有交点"
    }

    var body: some View {
        HStack(spacing: wide ? 8 : 5) {
            if rules.count > 1 {
                Menu {
                    ForEach(rules) { rule in
                        Button { choose(rule) } label: {
                            if current.id == rule.id { Label(rule.name, systemImage: "checkmark") }
                            else { Text(rule.name) }
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(current.name).truncationMode(.tail)
                        Image(systemName: "chevron.down").font(.system(size: 9))
                    }.frame(maxWidth: wide ? 125 : 78).frame(height: 30)
                }.accessibilityLabel("选择追溯规则")
            } else if wide { Text(current.name).foregroundStyle(DiagramStyle.muted).lineLimit(1) }
            Text("追溯 \(current.minutes) 分钟").fixedSize()
            if wide || rules.count == 1 {
                Text(summary).foregroundStyle(amber).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button("重播", action: play).disabled(offline).traceButton(wide)
            Button(focused ? "还原视图" : "聚焦规则", action: focus)
                .disabled(offline && !focused).traceButton(wide)
            Button { visible.toggle() } label: {
                Image(systemName: visible ? "eye" : "eye.slash").frame(width: 27, height: 30)
            }.accessibilityLabel(visible ? "隐藏主图追溯" : "显示主图追溯")
        }
        .font(.system(size: 11, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
        .foregroundStyle(DiagramStyle.blue).padding(.horizontal, 7).padding(.vertical, wide ? 1 : 3)
        .background(Color(red: 0.064, green: 0.105, blue: 0.164))
    }
}

private extension View {
    func traceButton(_ wide: Bool) -> some View {
        padding(.horizontal, wide ? 8 : 6).frame(height: wide ? 26 : 30)
            .background(DiagramStyle.selected.opacity(0.48), in: .rect(cornerRadius: 6))
            .diagramBorder().fixedSize()
    }
}

struct DiagramAlertPanel: View {
    let snapshot: DiagramAlertSnapshot?
    let offline: Bool
    let now: Date?
    let focus: (DiagramAlertRule) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("预警状态").font(.headline)
                    if let snapshot {
                        Text("\(snapshot.rules.filter(\.enabled).count) / \(snapshot.rules.count) 组已启用" +
                             (snapshot.muted ? " · 电脑已关闭推送" : ""))
                            .font(.caption).foregroundStyle(DiagramStyle.muted)
                    }
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").frame(width: 34, height: 34).diagramBorder()
                }.foregroundStyle(DiagramStyle.blue).accessibilityLabel("关闭")
            }.padding(.horizontal, 15).padding(.vertical, 12).background(DiagramStyle.panel)
            Divider().overlay(DiagramStyle.border)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if offline {
                        Text("无法获取当前预警状态，请检查电脑端的图表服务。").foregroundStyle(amber)
                    } else if let error = snapshot?.error {
                        Text(error).foregroundStyle(amber)
                    } else if let snapshot {
                        if snapshot.rules.isEmpty {
                            Text("还没有预警规则，请在监测电脑的网页中设置。")
                        } else {
                            Text("各周期须持续同向且无交点。电脑负责监测和推送，手机只读，重播不会发送通知。")
                            ForEach(snapshot.rules) { rule in
                                if let result = snapshot.results.first(where: { $0.id == rule.id }) {
                                    RuleStatusCard(rule: rule, result: result, now: now) { focus(rule) }
                                }
                            }
                            Text("北京时间 · 满足时显示最新完结时间，有交点时显示最近交点时间，缺数据时显示缺失时间。")
                        }
                    } else { ProgressView("正在读取预警规则…") }
                }
                .font(.system(size: 12)).foregroundStyle(DiagramStyle.muted)
                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
        }.background(DiagramStyle.background.ignoresSafeArea())
            .foregroundStyle(DiagramStyle.text).buttonStyle(.plain)
    }
}

private enum CheckKind: CaseIterable {
    case long, short, crossed, direction, latest, history

    init(_ trace: DiagramAlertTrace, rule: DiagramAlertRule) {
        switch trace.status {
        case "long": self = rule.allowLong ? .long : .direction
        case "short": self = rule.allowShort ? .short : .direction
        case "cross": self = .crossed
        default: self = trace.missing == trace.end ? .latest : .history
        }
    }

    var title: String {
        switch self {
        case .long: return "满足 · 做多"
        case .short: return "满足 · 做空"
        case .crossed: return "未满足 · 有交点"
        case .direction: return "未满足 · 方向不符"
        case .latest: return "缺少最新数据"
        case .history: return "历史数据缺失"
        }
    }
    var color: Color {
        switch self {
        case .long, .short: return DiagramStyle.long
        case .crossed, .direction: return DiagramStyle.short
        case .latest, .history: return amber
        }
    }
}

private struct RuleStatusCard: View {
    let rule: DiagramAlertRule
    let result: DiagramAlertResult
    let now: Date?
    let focus: () -> Void

    private var overall: (String, Color) {
        switch result.status {
        case "disabled": return ("已停用", DiagramStyle.muted)
        case "missing": return ("数据不完整", amber)
        case "long": return ("持续做多", DiagramStyle.long)
        case "short": return ("持续做空", DiagramStyle.short)
        default: return ("未满足条件", DiagramStyle.blue)
        }
    }

    private var direction: String {
        rule.allowLong ? (rule.allowShort ? "多空双向" : "仅做多") : "仅做空"
    }

    private var mixed: Bool {
        result.traces.contains { $0.status == "long" } && result.traces.contains { $0.status == "short" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(rule.name).font(.system(size: 15, weight: .bold)).foregroundStyle(DiagramStyle.text)
                Text(overall.0).foregroundStyle(overall.1).fontWeight(.semibold)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(overall.1.opacity(0.13), in: .rect(cornerRadius: 5)).fixedSize()
                Spacer(minLength: 0)
            }
            Text("\(rule.minutes) 分钟 · \(direction) · \(rule.periods.count) 个周期")
            if mixed { Text("各周期方向不一致，整组未满足").foregroundStyle(amber) }
            HStack {
                Text(result.delivery)
                Spacer(minLength: 0)
                if rule.enabled {
                    Button("主图追溯", action: focus).foregroundStyle(DiagramStyle.blue)
                        .traceButton(false)
                }
            }
            if rule.enabled {
                Divider().overlay(DiagramStyle.border)
                ForEach(CheckKind.allCases, id: \.self) { kind in
                    let members = result.traces.filter { CheckKind($0, rule: rule) == kind }
                    if !members.isEmpty { periodGroup(kind, members) }
                }
            } else {
                Text(rule.periods.map { $0 == 60 ? "1 小时" : "\($0) 分钟" }.joined(separator: "、"))
            }
        }
        .padding(12).background(DiagramStyle.panel, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(DiagramStyle.border))
    }

    private func periodGroup(_ kind: CheckKind, _ members: [DiagramAlertTrace]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(kind.title).foregroundStyle(kind.color).fontWeight(.semibold)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 114, maximum: 175), spacing: 5)],
                      alignment: .leading, spacing: 5) {
                ForEach(members, id: \.minutes) { trace in
                    let period = trace.minutes == 60 ? "1 小时" : "\(trace.minutes) 分钟"
                    HStack(spacing: 4) {
                        Text(period).foregroundStyle(DiagramStyle.text)
                        Spacer(minLength: 0)
                        Text(time(trace)).fontDesign(.monospaced).foregroundStyle(kind.color)
                    }.font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.76)
                        .padding(.horizontal, 6).padding(.vertical, 5)
                        .background(kind.color.opacity(0.065), in: .rect(cornerRadius: 5))
                        .diagramBorder(kind.color.opacity(0.28))
                }
            }
        }
    }

    private func time(_ trace: DiagramAlertTrace) -> String {
        let t = trace.crossing ?? trace.missing ?? trace.end
        let day = DiagramStyle.date.string(from: t).prefix(5)
        let reference = DiagramStyle.date.string(from: now ?? trace.end).prefix(5)
        let clock = DiagramStyle.clock.string(from: t)
        let stamp = trace.crossing == nil ? String(clock.prefix(5)) : clock
        return (day == reference ? "" : String(day) + " ") + stamp
    }
}
