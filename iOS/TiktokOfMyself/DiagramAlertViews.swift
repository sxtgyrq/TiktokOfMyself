import SwiftUI

private let amber = Color(red: 1, green: 0.8, blue: 0.51)

struct DiagramTraceBar: View {
    let rules: [DiagramAlertRule]
    let current: DiagramAlertRule
    let result: DiagramAlertResult
    let focused, offline, wide: Bool
    @Binding var visible: Bool
    let choose: (DiagramAlertRule) -> Void
    let play, focus, collapse: () -> Void
    @State private var choosingRule = false
    @GestureState private var holding = false

    private var summary: String {
        let hits = result.traces.filter { $0.status == "cross" }.count
        let gaps = result.traces.filter { $0.status == "missing" }.count
        if offline { return "预警离线" }
        if gaps > 0 { return "\(gaps) 个周期缺数据" }
        if current.isBreakout { return "\(result.traces.filter { $0.status == "alarm" }.count) 个周期已确认" }
        return hits == 0 ? "无交点" : "\(hits) 个周期有交点"
    }

    var body: some View {
        HStack(spacing: wide ? 8 : 5) {
            HStack(spacing: wide ? 8 : 5) {
                if rules.count > 1 {
                    rulePicker
                } else if wide { Text(current.name).foregroundStyle(DiagramStyle.muted) }
                Text(current.isBreakout ? current.indicator + " ≥ " + String(current.threshold) :
                     "追溯 \(current.minutes) 分钟")
                if wide || rules.count == 1 { Text(summary).foregroundStyle(amber) }
                Spacer(minLength: 0)
            }
            .frame(minHeight: 30)
            .background(holding ? DiagramStyle.selected.opacity(0.55) : .clear, in: .rect(cornerRadius: 6))
            .contentShape(Rectangle())
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.45, maximumDistance: 12)
                .updating($holding) { active, state, _ in state = active }
                .onEnded { _ in collapse() })
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("traceFoldArea")
            .accessibilityAction(named: "收起工具栏", collapse)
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

    // A native Menu also reacts to holds. Use a tap-only button so that a
    // long press on the rule name belongs to the same gesture as the strip.
    private var rulePicker: some View {
        Button { choosingRule = true } label: {
            HStack(spacing: 3) {
                Text(current.name).truncationMode(.tail)
                Image(systemName: "chevron.down").font(.system(size: 9))
            }.frame(maxWidth: wide ? 125 : 78).frame(height: 30).contentShape(Rectangle())
        }
        .accessibilityLabel("选择追溯规则")
        .accessibilityValue(Text(current.name))
        .confirmationDialog("选择追溯规则", isPresented: $choosingRule, titleVisibility: .visible) {
            ForEach(rules) { rule in
                Button(rule.id == current.id ? "✓ " + rule.name : rule.name) { choose(rule) }
            }
            Button("取消", role: .cancel) {}
        }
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
    let save: ([DiagramAlertRule], Int64) async throws -> Void
    let testSound: () async throws -> Void
    let preview: (DiagramAlertRule) async throws -> DiagramAlertPreview
    let focus: (DiagramAlertRule) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var heightClass

    // The live status keeps polling. Only an explicit reset may rebase a draft.
    @State private var original: DiagramAlertSnapshot?
    @State private var draft: [DiagramAlertRule] = []
    @State private var editSession = UUID()
    @State private var expanded: String?
    @State private var busy = false
    @State private var notice: String?
    @State private var prompt: Confirmation?
    @State private var nextTest = Date.distantPast
    @State private var previewRule: DiagramAlertRule?

    private var editing: Bool { original != nil }
    private var changed: Bool { editing && original?.rules != draft }
    private var conflict: Bool { editing && snapshot != nil && original?.revision != snapshot?.revision }
    private var canEdit: Bool { !offline && snapshot?.canEdit == true && snapshot?.error == nil }
    private var compact: Bool { heightClass == .compact }
    private var modern: Bool { original?.supportsTimedTrend == true }
    private var breakoutCount: Int { draft.filter(\.isBreakout).count }
    private var legacyCount: Int { draft.count - breakoutCount }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(DiagramStyle.border)
            if let notice {
                HStack {
                    Text(notice).font(.caption).foregroundStyle(amber)
                    Spacer(minLength: 0)
                    Button { self.notice = nil } label: {
                        Image(systemName: "xmark").frame(width: 28, height: 28)
                    }.accessibilityLabel("关闭提示")
                }.padding(.horizontal, 12)
            }
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        access
                        if editing {
                            editor.id(editSession)
                                #if targetEnvironment(simulator)
                                .onAppear {
                                    if ProcessInfo.processInfo.arguments.contains("--test-btc-editor") {
                                        try? Data().write(to: URL.documentsDirectory.appending(path: "editor-ready"))
                                    }
                                }
                                #endif
                        } else if !offline, let snapshot, snapshot.error == nil {
                            status(snapshot)
                                #if targetEnvironment(simulator)
                                .onAppear {
                                    if canEdit && ProcessInfo.processInfo.arguments.contains("--test-btc-alerts") {
                                        try? Data().write(to: URL.documentsDirectory.appending(path: "alerts-ready"))
                                    }
                                }
                                #endif
                        }
                    }
                    .font(.system(size: 13)).foregroundStyle(DiagramStyle.muted)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }
                .scrollDismissesKeyboard(.interactively)
                .id(editing)
                .onChange(of: expanded) { _, id in
                    if let id { reader.scrollTo(id, anchor: .top) }
                }
                .onChange(of: canEdit) { _, value in
                    if !value { reader.scrollTo("access", anchor: .top) }
                }
            }
            if editing { footer }
        }
        .background(DiagramStyle.background.ignoresSafeArea())
        .foregroundStyle(DiagramStyle.text).buttonStyle(.plain)
        .disabled(busy)
        .interactiveDismissDisabled(busy || changed)
        .alert(item: $prompt) { confirmation($0) }
        .fullScreenCover(item: $previewRule) { rule in
            DiagramPreviewView(rule: rule, request: preview)
        }
        #if targetEnvironment(simulator)
        .task(id: canEdit) {
            guard canEdit, !editing, let snapshot else { return }
            let args = ProcessInfo.processInfo.arguments
            let breakout = args.contains("--test-btc-breakout") || args.contains("--test-btc-breakoutMatch")
            let showPreview = args.contains("--test-btc-preview") || args.contains("--test-btc-match") ||
                args.contains("--test-btc-breakoutMatch")
            if args.contains("--test-btc-editor") || showPreview || breakout { begin(snapshot) }
            if breakout {
                guard modern else { return }
                addRule(breakout: true)
                guard let rule = draft.last, rule.isBreakout, rule.inputError == nil else { return }
                if !showPreview {
                    try? await Task.sleep(for: .seconds(1))
                    try? Data().write(to: URL.documentsDirectory.appending(path: "breakout-ready"))
                }
            }
            if showPreview {
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled, let rule = breakout ? draft.last : draft.first { openPreview(rule) }
            }
        }
        .task(id: snapshot?.revision) {
            let args = ProcessInfo.processInfo.arguments
            guard args.contains("--test-btc-diagram"), args.contains("--test-btc-toggle"),
                  let snapshot, canEdit, snapshot.rules.count == 3 else { return }
            try? await exerciseToggles(snapshot)
        }
        #endif
    }

    #if targetEnvironment(simulator)
    // The loopback fixture advances one revision per confirmed save. Wait for
    // the real sheet to render status and editor rows between transitions.
    @MainActor private func exerciseToggles(_ source: DiagramAlertSnapshot) async throws {
        try await Task.sleep(for: .seconds(1))
        guard !busy, !editing else { return }
        switch source.revision {
        case 44, 45:
            let firstSave = source.revision == 44
            guard source.rules.allSatisfy({ $0.enabled == firstSave && $0.isTimedTrend }),
                  source.rules.first?.startTime == (firstSave ? "06:00" : "16:00"),
                  source.rules.first?.endTime == (firstSave ? "22:00" : "05:00") else { return }
            if !firstSave {
                guard source.results.allSatisfy({ $0.status == "disabled" }), notice != nil else { return }
            }
            begin(source)
            try await Task.sleep(for: .seconds(1))
            for row in source.rules {
                let toggle = ruleBinding(for: row)
                toggle.wrappedValue.enabled = !firstSave && row.id == source.rules.first?.id
                if firstSave && row.id == source.rules.first?.id {
                    toggle.wrappedValue.startTime = "16:00"
                    toggle.wrappedValue.endTime = "05:00"
                }
            }
            try await Task.sleep(for: .seconds(1))
            guard changed, draft.allSatisfy({ $0.inputError == nil }) else { return }
            commit()
        case 46:
            guard source.rules.map(\.enabled) == [true, false, false], notice != nil,
                  let first = source.rules.first, first.version == "1.1",
                  first.startTime == "16:00", first.endTime == "05:00" else { return }
            begin(source)
            try await Task.sleep(for: .seconds(1))
            let old = ruleBinding(for: first)
            draft.removeFirst()
            guard old.wrappedValue.id == first.id else { return }
            old.wrappedValue.enabled = true
            guard draft == Array(source.rules.dropFirst()) else { return }
            draft = []
            try await Task.sleep(for: .milliseconds(500))
            guard old.wrappedValue == first else { return }
            begin(source)
            old.wrappedValue.enabled = false
            guard !changed else { return }
            leave(close: false)
            try await Task.sleep(for: .seconds(1))
            guard !busy, !editing, old.wrappedValue.id == first.id else { return }
            try Data().write(to: URL.documentsDirectory.appending(path: "toggle-ready"))
        default: break
        }
    }
    #endif

    private var header: some View {
        HStack {
            if editing {
                Button { leave(close: false) } label: {
                    Image(systemName: "chevron.left").frame(width: 30, height: 34)
                }.foregroundStyle(DiagramStyle.blue).accessibilityLabel("返回预警状态")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(editing ? "编辑预警" : "预警状态").font(.headline)
                if editing {
                    Text((modern ? "1.1　\(legacyCount)/12　 2.0　\(breakoutCount)/12" : "\(draft.count) / 12 组") +
                         (changed ? " · 未保存" : ""))
                        .font(.caption).foregroundStyle(changed ? amber : DiagramStyle.muted)
                } else if let snapshot {
                    Text("\(snapshot.rules.filter(\.enabled).count) / \(snapshot.rules.count) 组已启用" +
                         (snapshot.muted ? " · 推送已关闭" : ""))
                        .font(.caption).foregroundStyle(DiagramStyle.muted)
                }
            }
            Spacer(minLength: 0)
            if busy {
                ProgressView()
            } else if !editing, canEdit, let snapshot {
                Button("编辑规则") { begin(snapshot) }.font(.subheadline.bold())
                    .foregroundStyle(DiagramStyle.blue).traceButton(false)
            }
            Button { leave(close: true) } label: {
                Image(systemName: "xmark").frame(width: 34, height: 34).diagramBorder()
            }.foregroundStyle(DiagramStyle.blue).accessibilityLabel("关闭")
        }.padding(.horizontal, 12).padding(.vertical, compact ? 4 : 10).background(DiagramStyle.panel)
    }

    private var access: some View {
        VStack(alignment: .leading, spacing: 8) {
            if offline {
                Text(editing ? "电脑离线，草稿仍在本页。恢复连接后再保存。" : "无法获取预警状态，请检查电脑端图表服务。")
                    .foregroundStyle(amber)
            } else if let error = snapshot?.error {
                Text(error).foregroundStyle(amber)
            } else if let snapshot {
                if canEdit {
                    HStack {
                        if snapshot.muted {
                            Text("电脑已关闭推送")
                        } else if !snapshot.rules.contains(where: \.enabled) {
                            Text("当前没有启用的预警。")
                        } else {
                            Text("电脑持续监测，关闭独映后仍生效。")
                        }
                        Spacer(minLength: 0)
                        TimelineView(.periodic(from: .now, by: 1)) { clock in
                            let seconds = max(0, Int(ceil(nextTest.timeIntervalSince(clock.date))))
                            Button(seconds > 0 ? "\(seconds) 秒后再试" : "测试预警声音") { prompt = .test }
                                .foregroundStyle(DiagramStyle.blue).traceButton(false)
                                .disabled(snapshot.muted || seconds > 0)
                        }.fixedSize()
                    }
                } else {
                    Text("当前仅可查看。请更新监测电脑端并开启局域网模式。")
                }
            } else { ProgressView("正在读取预警规则…") }
        }.id("access")
    }

    private func status(_ snapshot: DiagramAlertSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if snapshot.rules.isEmpty {
                Text(canEdit ? "还没有预警规则，点「编辑规则」添加。" : "还没有预警规则。")
            } else {
                Text(snapshot.supportsTimedTrend == true
                     ? "1.1 各周期同向且无交点。2.0 各周期独立突破。两者全天监测，仅在各自设定时段推送，不补发。重播不发通知。"
                     : "各周期须持续同向且无交点。重播不会发送通知。")
                ForEach(snapshot.rules) { rule in
                    if let result = snapshot.results.first(where: { $0.id == rule.id }) {
                        RuleStatusCard(rule: rule, result: result, now: now,
                                       preview: { openPreview(rule) }, focus: { focus(rule) })
                    }
                }
                Text("北京时间 · 满足时显示最新完结时间，有交点时显示最近交点时间，缺数据时显示缺失时间。")
            }
        }.font(.system(size: 12))
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(modern ? "新增时选择预警版本。两种规则独立运行，保存后电脑才会应用修改。"
                 : "各周期从各自最新完结点向前追溯，须持续同向且无交点。保存后电脑才会应用修改。")
            if draft.isEmpty { Text("没有规则。保存空列表会停止全部预警。").foregroundStyle(amber) }
            ForEach(draft) { rule in
                let id = rule.id
                let binding = ruleBinding(for: rule)
                AlertRuleEditor(rule: binding, open: expanded == id,
                                toggle: { expanded = expanded == id ? nil : id },
                                remove: { prompt = .remove(id) }, preview: { openPreview(binding.wrappedValue) })
                    .id(id)
            }
        }
    }

    // A switch can still be updated while SwiftUI removes its row. Never hold
    // an array index across that transition or write into a later edit session.
    private func ruleBinding(for row: DiagramAlertRule) -> Binding<DiagramAlertRule> {
        let session = editSession
        return Binding(get: {
            guard editing, editSession == session else { return row }
            return draft.first { $0.id == row.id } ?? row
        }, set: { value in
            guard editing, !busy, editSession == session, value.id == row.id,
                  let index = draft.firstIndex(where: { $0.id == row.id }) else { return }
            draft[index] = value
        })
    }

    private var footer: some View {
        VStack(spacing: 4) {
            Divider().overlay(DiagramStyle.border)
            if conflict {
                Text("电脑上的规则已更改。请先重置载入最新规则，再重新编辑。")
                    .font(.caption).foregroundStyle(amber).padding(.horizontal, 12)
            }
            HStack(spacing: 12) {
                if modern {
                    Menu("＋ 新增") {
                        Button("1.1  曲线持续同向") { addRule(breakout: false) }.disabled(legacyCount >= 12)
                        Button("2.0  数值突破") { addRule(breakout: true) }.disabled(breakoutCount >= 12)
                    }.disabled(legacyCount >= 12 && breakoutCount >= 12)
                    Menu("清空") {
                        Button("清空 1.1 规则", role: .destructive) { prompt = .clear(false) }.disabled(legacyCount == 0)
                        Button("清空 2.0 规则", role: .destructive) { prompt = .clear(true) }.disabled(breakoutCount == 0)
                    }.foregroundStyle(DiagramStyle.short).disabled(draft.isEmpty)
                } else {
                    Button("＋ 新增") { addRule(breakout: false) }.disabled(legacyCount >= 12)
                    Button("清空") { prompt = .clear(false) }.foregroundStyle(DiagramStyle.short).disabled(draft.isEmpty)
                }
                Spacer(minLength: 0)
                Button("重置") { prompt = .reset }.disabled(offline || snapshot == nil || snapshot?.error != nil)
                Button("保存设置", action: validate)
                    .foregroundStyle(DiagramStyle.background).padding(.horizontal, 12).frame(height: 36)
                    .background(DiagramStyle.blue, in: .rect(cornerRadius: 7))
                    .disabled(!canEdit || conflict).opacity(canEdit && !conflict ? 1 : 0.45)
            }
            .font(.system(size: 14, weight: .semibold)).foregroundStyle(DiagramStyle.blue)
            .padding(.horizontal, 12).padding(.vertical, compact ? 2 : 6)
        }.background(DiagramStyle.panel)
    }


    private func begin(_ source: DiagramAlertSnapshot) {
        editSession = UUID()
        original = source
        draft = source.rules
        expanded = draft.first?.id
        notice = nil
    }

    private func addRule(breakout: Bool) {
        guard breakout ? (modern && breakoutCount < 12) : legacyCount < 12 else { return }
        let prefix = breakout ? "数值突破" : "预警规则"
        var n = 1
        while draft.contains(where: { $0.name == "\(prefix) \(n)" }) { n += 1 }
        let id = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        draft.append(DiagramAlertRule(id: id, name: "\(prefix) \(n)", periods: [60, 48, 30, 24],
                                     minutes: breakout ? 0 : 75, allowLong: true, allowShort: false,
                                     enabled: true, isBreakout: breakout, isTimedTrend: modern && !breakout))
        expanded = id
    }

    private func openPreview(_ rule: DiagramAlertRule) {
        if let error = rule.inputError { notice = error; return }
        notice = nil
        var copy = rule
        copy.name = rule.name.trimmingCharacters(in: .whitespacesAndNewlines)
        previewRule = copy
    }

    private func validate() {
        guard canEdit, !conflict else { return }
        notice = nil
        let onlyBreakouts = modern && DiagramAlertRule.onlyBreakoutsChanged(from: original?.rules, to: draft)
        if let invalid = draft.first(where: { (!onlyBreakouts || $0.isBreakout) && $0.inputError != nil }) {
            expanded = invalid.id
            notice = invalid.inputError
        } else { prompt = .save }
    }

    private func leave(close: Bool) {
        if changed { prompt = .discard(close) }
        else { finish(close: close) }
    }

    private func finish(close: Bool) {
        expanded = nil
        original = nil
        draft = []
        notice = nil
        if close { dismiss() }
    }

    private enum Confirmation: Identifiable {
        case remove(String), reset, clear(Bool), save, discard(Bool), test
        var id: String { String(describing: self) }
    }

    private func confirmation(_ action: Confirmation) -> Alert {
        let title: String
        let message: String
        let button: Alert.Button
        switch action {
        case .remove(let id):
            title = "删除这条规则？"
            message = "只从草稿移除，保存后生效。"
            button = .destructive(Text("删除")) {
                draft.removeAll { $0.id == id }
                if expanded == id { expanded = nil }
            }
        case .clear(let breakout):
            title = "清空草稿中的 \(breakout ? "2.0" : (modern ? "1.1" : "1.0")) 规则？"
            message = "只清空此版本的规则，保存后生效。"
            button = .destructive(Text("清空草稿")) {
                draft.removeAll { $0.isBreakout == breakout }
                expanded = nil
            }
        case .reset:
            title = "重新载入电脑上的规则？"
            message = "本页尚未保存的修改将丢失。"
            button = .destructive(Text("重置")) {
                if let snapshot, !offline, snapshot.error == nil { begin(snapshot) }
            }
        case .save:
            if draft.isEmpty {
                title = "清空电脑上的所有预警？"
                message = "电脑将删除全部规则并停止预警。"
                button = .destructive(Text("确认清空"), action: commit)
            } else {
                title = "保存 \(draft.count) 组预警规则？"
                message = modern ? "仅修改 2.0 时保留 1.1 的提醒状态。修改 1.1 后，已满足条件的 1.1 规则可能再次推送。"
                    : "电脑将重置所有规则的提醒状态。当前满足条件的规则可能会再次推送。"
                button = .default(Text("确认保存"), action: commit)
            }
        case .discard(let close):
            title = "放弃未保存的修改？"
            message = "电脑上的规则保持不变。"
            button = .destructive(Text("放弃修改")) { finish(close: close) }
        case .test:
            title = "发送一次测试预警？"
            message = "Pushover 将发送高优先级 Bugle 通知，静音或勿扰时也可能响铃。"
            button = .default(Text("发送试音")) {
                guard canEdit, snapshot?.muted == false, Date() >= nextTest else { return }
                run {
                    try await testSound()
                    nextTest = Date().addingTimeInterval(30)
                    notice = "测试通知已发送。"
                }
            }
        }
        return Alert(title: Text(title), message: Text(message), primaryButton: .cancel(Text("取消")),
                     secondaryButton: button)
    }

    private func commit() {
        guard let original, canEdit, !conflict else { return }
        let rules = draft.map { rule in
            var copy = rule
            if original.rules.first(where: { $0.id == rule.id })?.name != rule.name {
                copy.name = rule.name.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return copy
        }
        run {
            try await save(rules, original.revision)
            finish(close: false)
            if rules.isEmpty { notice = "已清空预警设置。" }
            else if !rules.contains(where: \.enabled) { notice = "已保存，全部规则已停用。可点「编辑规则」重新启用。" }
            else { notice = "预警已保存，电脑正在监测。" }
        }
    }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        notice = nil
        Task { @MainActor in
            defer { busy = false }
            do { try await operation() }
            catch {
                notice = error.localizedDescription
            }
        }
    }
}

private extension DiagramAlertRule {
    var inputError: String? {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty || title.utf16.count > 30 || title.rangeOfCharacter(from: .controlCharacters) != nil {
            return "请输入 1～30 个字符的规则名称。"
        }
        if !validSchedule { return "请检查推送时段的起止时间。" }
        if isBreakout {
            if !(1...168).contains(consecutiveCount) { return "连续次数应为 1～168 的整数。" }
            if !validBreakout { return "普通阈值须大于 0，强突破值须高于普通阈值且不超过 1。" }
        } else if !(1...10080).contains(minutes) { return "追溯时长应为 1～10080 的整数分钟。" }
        if allowLong == allowShort && !isHistoricalDual { return "此规则须从做多、做空中选择一个方向。" }
        if periods.isEmpty { return "请至少选择一个监测周期。" }
        return nil
    }
}

private extension View {
    func alertInput() -> some View {
        font(.system(size: 16)).foregroundStyle(DiagramStyle.text).padding(.horizontal, 10)
            .frame(height: 38).background(DiagramStyle.background, in: .rect(cornerRadius: 6))
            .diagramBorder()
    }
}


private struct AlertRuleEditor: View {
    @Binding var rule: DiagramAlertRule
    let open: Bool
    let toggle, remove, preview: () -> Void

    private var direction: String {
        if rule.isHistoricalDual { return "多空双向" }
        if rule.allowLong == rule.allowShort { return "待选方向" }
        return rule.allowLong ? "做多" : "做空"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Button(action: toggle) {
                    HStack(spacing: 8) {
                        Image(systemName: open ? "chevron.up" : "chevron.down")
                            .foregroundStyle(DiagramStyle.blue)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(rule.name.isEmpty ? "未命名规则" : rule.name)
                                .font(.system(size: 15, weight: .bold)).foregroundStyle(DiagramStyle.text)
                                .lineLimit(1)
                            Text(rule.isBreakout
                                 ? "2.0 · \(rule.indicator) ≥ \(String(rule.threshold)) · \(rule.periods.count) 个周期"
                                 : "\(rule.version) · \(direction) · \(rule.minutes) 分钟 · \(rule.periods.count) 个周期")
                                .font(.caption).lineLimit(1).minimumScaleFactor(0.8)
                            if rule.hasSchedule && !open {
                                Text("北京时间 \(rule.windowLabel)").font(.caption).monospacedDigit()
                            }
                        }
                        Spacer(minLength: 0)
                    }.frame(minHeight: 40).contentShape(Rectangle())
                }
                Toggle("启用规则", isOn: $rule.enabled).labelsHidden().tint(DiagramStyle.long)
            }
            if let error = rule.inputError { Text(error).foregroundStyle(amber) }
            if open {
                Divider().overlay(DiagramStyle.border)
                fields
                Button(action: preview) {
                    HStack {
                        Label("查找匹配位置", systemImage: "chart.xyaxis.line").bold()
                        Spacer(minLength: 4)
                        Text("近 7 天 · 无需保存").font(.caption)
                        Image(systemName: "chevron.right")
                    }.font(.subheadline).padding(.horizontal, 10).frame(minHeight: 42)
                        .foregroundStyle(DiagramStyle.blue)
                        .background(DiagramStyle.selected.opacity(0.45), in: .rect(cornerRadius: 8))
                        .contentShape(Rectangle())
                }.disabled(rule.inputError != nil || rule.isHistoricalDual)
                    .opacity(rule.inputError == nil && !rule.isHistoricalDual ? 1 : 0.5)
                HStack {
                    Text("监测周期（分钟）").fontWeight(.semibold).foregroundStyle(DiagramStyle.text)
                    Spacer(minLength: 0)
                    Button("全选") { rule.periods = DiagramPeriods.all.sorted(by: >) }
                    Button("全不选") { rule.periods = [] }
                }.foregroundStyle(DiagramStyle.blue).frame(minHeight: 30)
                group("常规周期", DiagramPeriods.base)
                group("每日对齐 · 北京时间 00:00", DiagramPeriods.extra)
                group("连续循环 · 北京时间 2000-01-01 起", DiagramPeriods.cycles)
                Divider().overlay(DiagramStyle.border)
                Button(role: .destructive, action: remove) {
                    Label("删除此规则", systemImage: "trash")
                        .frame(maxWidth: .infinity, minHeight: 32).contentShape(Rectangle())
                }.foregroundStyle(DiagramStyle.short)
            }
        }
        .padding(12).background(DiagramStyle.panel, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(open ? DiagramStyle.selected : DiagramStyle.border))
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("名称")
                TextField("规则名称", text: $rule.name).submitLabel(.done).alertInput()
            }
            if !rule.isBreakout {
                HStack {
                    Text("追溯")
                    TextField("分钟数", text: Binding(
                        get: { rule.minutes == 0 ? "" : String(rule.minutes) },
                        set: { text in
                            guard text.utf8.allSatisfy({ (48...57).contains($0) }) else { return }
                            rule.minutes = Int(text) ?? 0
                        }
                    )).keyboardType(.numberPad).alertInput().frame(width: 88)
                    Text("分钟（1～10080）").font(.caption)
                }
            }
            HStack {
                Text(rule.isBreakout ? "曲线" : "方向")
                option(long: true)
                option(long: false)
            }
            if rule.isBreakout { BreakoutFields(rule: $rule) }
            if rule.isHistoricalDual {
                Text("历史双向规则可保留。试算需选择一个方向，保存后将改为单向。")
                    .font(.caption).foregroundStyle(amber)
            }
            if rule.hasSchedule { AlertScheduleFields(rule: $rule) }
        }
    }

    private func option(long: Bool) -> some View {
        let selected = rule.allowLong != rule.allowShort && rule.allowLong == long
        let color = long ? DiagramStyle.long : DiagramStyle.short
        return Button {
            rule.allowLong = long
            rule.allowShort = !long
        } label: {
            HStack(spacing: 5) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle").font(.body)
                Text(rule.isBreakout ? (long ? "L5 做多" : "S5 做空") : (long ? "做多 L5 > S5" : "做空 S5 > L5"))
                    .fontWeight(.semibold)
                    .lineLimit(1).minimumScaleFactor(0.72)
            }.frame(maxWidth: .infinity, minHeight: 38)
                .foregroundStyle(selected ? color : DiagramStyle.muted)
                .background(color.opacity(selected ? 0.1 : 0), in: .rect(cornerRadius: 6))
                .diagramBorder(selected ? color.opacity(0.6) : DiagramStyle.border)
                .contentShape(Rectangle())
        }.accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func group(_ title: String, _ values: [Int]) -> some View {
        let current = Set(rule.periods)
        let count = current.intersection(values).count
        let full = count == values.count
        return VStack(spacing: 5) {
            HStack(spacing: 4) {
                Text(title).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                Text("\(count)/\(values.count)").monospacedDigit()
                Button(full ? "取消本组" : "全选本组") {
                    rule.periods = (full ? current.subtracting(values) : current.union(values)).sorted(by: >)
                }.foregroundStyle(DiagramStyle.blue).frame(minHeight: 30).fixedSize()
            }.font(.caption)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 43), spacing: 5)], spacing: 5) {
                ForEach(values, id: \.self) { minutes in
                    let selected = current.contains(minutes)
                    Button {
                        var next = Set(rule.periods)
                        if !next.insert(minutes).inserted { next.remove(minutes) }
                        rule.periods = next.sorted(by: >)
                    } label: {
                        Text(minutes == 60 ? "1小时" : String(minutes))
                            .font(.system(size: 14, weight: .semibold)).monospacedDigit()
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .foregroundStyle(selected ? DiagramStyle.text : DiagramStyle.muted)
                            .background(selected ? DiagramStyle.selected : DiagramStyle.background,
                                        in: .rect(cornerRadius: 6))
                            .diagramBorder().contentShape(Rectangle())
                    }
                    .accessibilityLabel("\(minutes) 分钟")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }
}

private struct BreakoutFields: View {
    @Binding var rule: DiagramAlertRule

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                ThresholdField("普通阈值", value: $rule.threshold)
                ThresholdField("强突破值", value: $rule.strongThreshold)
                VStack(alignment: .leading, spacing: 4) {
                    Text("连续次数")
                    TextField("1～168", text: Binding(
                        get: { rule.consecutiveCount > 0 ? String(rule.consecutiveCount) : "" },
                        set: { text in
                            guard text.utf8.allSatisfy({ (48...57).contains($0) }) else { return }
                            rule.consecutiveCount = Int(text) ?? 0
                        }
                    )).keyboardType(.numberPad).alertInput()
                }
            }
            Text(rule.consecutiveCount == 1
                 ? "每个周期首次达到阈值即有声报警。回落至普通阈值以下后重新监测。"
                 : "各周期首次达到普通阈值时静音提醒。连续达标或达到强突破值时有声报警，回落前不重复。")
                .font(.caption).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct AlertScheduleFields: View {
    @Binding var rule: DiagramAlertRule
    private static let zone = TimeZone(secondsFromGMT: 8 * 3600)!
    private static let time = DiagramStyle.beijing("HH:mm")

    private func clock(_ field: Binding<String>) -> Binding<Date> {
        Binding(get: { Self.time.date(from: field.wrappedValue) ?? .now },
                set: { field.wrappedValue = Self.time.string(from: $0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("推送时段 · 北京时间").fontWeight(.semibold)
                Spacer(minLength: 4)
                Button("全天") {
                    rule.startTime = "00:00"
                    rule.endTime = "23:59"
                }.foregroundStyle(DiagramStyle.blue).traceButton(false)
            }
            HStack(spacing: 4) {
                DatePicker("开始时间", selection: clock($rule.startTime), displayedComponents: .hourAndMinute)
                    .labelsHidden()
                Text(rule.startTime > rule.endTime ? "至次日" : "至").lineLimit(1).minimumScaleFactor(0.7)
                DatePicker("结束时间", selection: clock($rule.endTime), displayedComponents: .hourAndMinute)
                    .labelsHidden()
            }
            .datePickerStyle(.compact)
            .environment(\.timeZone, Self.zone)
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .foregroundStyle(DiagramStyle.text)
            Text("\(rule.windowLabel) · 含起止分钟。全天监测，时段外不发消息，之后也不补发。")
                .font(.caption).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// Keep an unfinished decimal (for example "0.") while typing. Invalid edits
// immediately invalidate the draft instead of saving the last valid threshold.
private struct ThresholdField: View {
    let title: String
    @Binding var value: Double
    @State private var text: String

    init(_ title: String, value: Binding<Double>) {
        self.title = title
        _value = value
        _text = State(initialValue: value.wrappedValue > 0 ? String(value.wrappedValue) : "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            TextField(title, text: Binding(get: { text }, set: { raw in
                let normalized = raw.replacingOccurrences(of: ",", with: ".")
                text = normalized
                value = Double(normalized).flatMap { $0.isFinite ? $0 : nil } ?? 0
            })).keyboardType(.decimalPad).alertInput()
        }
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
    let preview, focus: () -> Void

    private var overall: (String, Color) {
        if rule.isBreakout && rule.enabled { return ("2.0 · 各周期独立", DiagramStyle.blue) }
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
            if rule.isBreakout {
                Text("\(rule.indicator) ≥ \(String(rule.threshold)) · \(rule.consecutiveCount) 次确认 · 强突破 ≥ \(String(rule.strongThreshold))")
                    .monospacedDigit()
                Text("北京时间 \(rule.windowLabel) · \(rule.periods.count) 个周期")
            } else {
                Text("\(rule.version) · \(rule.minutes) 分钟 · \(direction) · \(rule.periods.count) 个周期")
                if rule.isTimedTrend { Text("北京时间 \(rule.windowLabel)") }
            }
            if mixed { Text("各周期方向不一致，整组未满足").foregroundStyle(amber) }
            HStack {
                Text(result.delivery)
                Spacer(minLength: 0)
                if rule.inputError == nil && !rule.isHistoricalDual {
                    Button("查找匹配位置", action: preview).foregroundStyle(DiagramStyle.blue)
                        .traceButton(false)
                }
                if rule.enabled {
                    Button("主图追溯", action: focus).foregroundStyle(DiagramStyle.blue)
                        .traceButton(false)
                }
            }
            if rule.enabled {
                Divider().overlay(DiagramStyle.border)
                if rule.isBreakout {
                    ForEach(result.traces, id: \.minutes) { trace in
                        breakoutStatus(trace)
                    }
                } else {
                    ForEach(CheckKind.allCases, id: \.self) { kind in
                        let members = result.traces.filter { CheckKind($0, rule: rule) == kind }
                        if !members.isEmpty { periodGroup(kind, members) }
                    }
                }
            } else {
                Text(rule.periods.map { $0 == 60 ? "1 小时" : "\($0) 分钟" }.joined(separator: "、"))
            }
        }
        .padding(12).background(DiagramStyle.panel, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(DiagramStyle.border))
    }

    private func breakoutStatus(_ trace: DiagramAlertTrace) -> some View {
        let value = rule.allowLong ? trace.l5 : trace.s5
        let tone: Color = trace.status == "missing" ? amber : trace.status == "alarm" ?
            (rule.allowLong ? DiagramStyle.long : DiagramStyle.short) : DiagramStyle.blue
        return HStack(spacing: 6) {
            Text(trace.minutes == 60 ? "1 小时" : "\(trace.minutes) 分钟").foregroundStyle(DiagramStyle.text)
            Text(time(trace))
            Text(value.map { String(format: "%.4f", $0) } ?? "—").foregroundStyle(DiagramStyle.text)
            Spacer(minLength: 2)
            Text(trace.breakoutLabel).fontWeight(.semibold)
            if trace.inWindow == false { Text("时段外").foregroundStyle(amber) }
        }
        .font(.caption.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.72).foregroundStyle(tone)
        .padding(7).background(tone.opacity(0.08), in: .rect(cornerRadius: 6))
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
