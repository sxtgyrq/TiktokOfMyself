import SwiftUI

// Attach only to the non-interactive part of each strip. The chart keeps
// its own vertical scroll gesture, even when scrolled all the way up.
struct DiagramToolbarSwipe: ViewModifier {
    let expanding: Bool
    let perform: () -> Void
    @GestureState private var pull: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func distance(_ delta: CGSize) -> CGFloat {
        let vertical = expanding ? delta.height : -delta.height
        return vertical > 1.5 * abs(delta.width) ? vertical : 0
    }

    func body(content: Content) -> some View {
        content
            .offset(y: reduceMotion ? 0 : (expanding ? 1 : -1) * min(pull / 5, 7))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 8, coordinateSpace: .global)
                .updating($pull) { value, state, _ in state = distance(value.translation) }
                .onEnded { value in
                    if distance(value.translation) >= 38 { perform() }
                })
    }
}

struct DiagramControls: View {
    @Binding var timeline: DiagramTimeline
    @Binding var filters: DiagramFilters
    @Binding var folded: Bool
    @Binding var topPeriod: Int?
    @Binding var requested: Int?
    let wide: Bool
    let short: Bool
    let clock: DiagramClock
    let close: () -> Void
    let share: () -> Void
    let alertActive: Bool
    let showAlerts: () -> Void
    @State private var editingHours = false
    @State private var custom = ""
    private var activeHours: Int { requested ?? timeline.hours }
    private var disabled: Bool { timeline.locked || timeline.latest == nil || requested != nil }
    private var buttonHeight: CGFloat { wide ? 29 : 35 }

    var body: some View {
        VStack(spacing: wide ? 3 : 6) {
            if folded {
                HStack(spacing: 5) {
                    DiagramBack(close: close)
                    HStack(spacing: 5) {
                        if wide { title }
                        clock
                        Spacer(minLength: 0)
                        dates
                    }
                    .frame(minHeight: 32)
                    .modifier(DiagramToolbarSwipe(expanding: true) { folded = false })
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("toolbarPullArea")
                    .accessibilityAction(named: "展开工具栏") { folded = false }
                    fold
                }
            } else {
                heading
                Divider().overlay(DiagramStyle.border)
                if wide {
                    HStack(spacing: 5) {
                        layoutSwitch
                        signals
                        order
                        extraToggle
                        zoom
                    }
                } else {
                    HStack(spacing: 5) {
                        layoutSwitch
                        Spacer(minLength: 0)
                        signals
                        extraToggle
                    }
                    HStack(spacing: 7) { order; zoom }
                }
                if !filters.expanded || (!wide && !short) { regular }
                if filters.expanded { extras }
                if timeline.zoom > 1 { position }
            }
        }
        .font(.system(size: 12, weight: .medium))
        .lineLimit(1).minimumScaleFactor(0.75)
        .padding(.horizontal, wide ? 6 : 9).padding(.vertical, wide ? 3 : 6)
        .alert("显示小时数", isPresented: $editingHours) {
            TextField("6～168", text: $custom).keyboardType(.numberPad)
            Button("取消", role: .cancel) {}
            Button("确定") {
                if let value = Int(custom), !disabled { requested = value }
            }.disabled(!(6...168).contains(Int(custom) ?? 0))
        } message: { Text("输入 6～168 的整数。同一图表服务的其他设备也会同步切换。") }
    }

    @ViewBuilder private var heading: some View {
        if wide {
            HStack(spacing: 6) {
                if short {
                    DiagramBack(close: close)
                    Button(action: share) { Image(systemName: "qrcode").font(.title3) }
                }
                VStack(alignment: .leading, spacing: 1) {
                    if short { clock } else { title }
                    dates
                }
                bell
                fold
                range
            }
        } else {
            HStack(spacing: 5) { title; Spacer(minLength: 0); dates; bell; fold }
            range
        }
    }

    private var title: some View { Text("L5 与 S5 走势").font(.system(size: wide ? 14 : 16, weight: .bold)) }

    private var bell: some View {
        Button(action: showAlerts) {
            Image(systemName: "bell").font(.system(size: 14, weight: .medium))
                .foregroundStyle(DiagramStyle.blue).frame(width: 30, height: 29).diagramBorder()
                .overlay(alignment: .topTrailing) {
                    if alertActive { Circle().fill(DiagramStyle.long).frame(width: 6, height: 6) }
                }
        }.accessibilityLabel("预警状态")
    }

    private var dates: some View {
        let formatter = DiagramStyle.date
        let label = formatter.string(from: timeline.visibleStart) + " – " + formatter.string(from: timeline.visibleEnd)
        return Text(timeline.latest == nil ? "等待图表数据" : label)
            .font(.system(size: folded || wide ? 10 : 11)).monospacedDigit().foregroundStyle(DiagramStyle.muted)
    }

    private var fold: some View {
        Button { folded.toggle() } label: {
            HStack(spacing: 3) {
                Image(systemName: folded ? "chevron.down" : "chevron.up").font(.system(size: 10))
                Text(folded ? "展开" : "收起")
            }.padding(.horizontal, 6).frame(height: 29)
                .foregroundStyle(DiagramStyle.blue).diagramBorder()
        }.fixedSize().accessibilityLabel(folded ? "展开" : "收起")
            .accessibilityHint(folded ? "也可以从顶部时间栏向下滑动" : "也可以从重播左侧的空白区向上滑动")
    }

    private var range: some View {
        HStack(spacing: 5) {
            HStack(spacing: 1) {
                ForEach([6, 12, 24, 48, 96, 168], id: \.self) { h in
                    Button { requested = h } label: {
                        Text(h == 168 ? "一周" : "\(h)H")
                            .frame(maxWidth: .infinity).frame(height: wide ? 26 : 33)
                            .foregroundStyle(activeHours == h ? DiagramStyle.text : DiagramStyle.muted)
                            .background(activeHours == h ? DiagramStyle.selected : .clear, in: .rect(cornerRadius: 5))
                            .contentShape(Rectangle())
                    }
                }
            }.padding(3).background(DiagramStyle.background, in: .rect(cornerRadius: 8)).diagramBorder()
            Button { custom = String(activeHours); editingHours = true } label: {
                HStack(spacing: 4) {
                    Text("\(activeHours)").font(.system(size: 16)).monospacedDigit()
                        .frame(width: wide ? 44 : 51, height: wide ? 30 : 34)
                        .background(DiagramStyle.background, in: .rect(cornerRadius: 6)).diagramBorder()
                    Text("小时").foregroundStyle(DiagramStyle.muted)
                }
            }.accessibilityLabel("自定义显示小时数")
        }.disabled(disabled).opacity(timeline.locked ? 0.55 : 1)
    }

    private var layoutSwitch: some View {
        pair("分图", "合图", first: filters.split) { filters.split = $0 }
    }
    private var order: some View {
        pair("正序", "倒序", first: !filters.descending) { ascending in
            guard filters.descending == ascending else { return }
            topPeriod = nil
            filters.sort(descending: !ascending)
        }
    }
    private func pair(_ a: String, _ b: String, first: Bool, change: @escaping (Bool) -> Void) -> some View {
        HStack(spacing: 1) {
            ForEach([a, b], id: \.self) { label in
                let selected = (label == a) == first
                Button { change(label == a) } label: {
                    Text(label).font(.system(size: wide ? 12 : 13, weight: .semibold))
                        .padding(.horizontal, wide ? 6 : 8).frame(height: wide ? 25 : 30)
                        .foregroundStyle(selected ? DiagramStyle.text : DiagramStyle.muted)
                        .background(selected ? DiagramStyle.selected : .clear, in: .rect(cornerRadius: 5))
                        .contentShape(Rectangle())
                }.accessibilityAddTraits(selected ? .isSelected : [])
            }
        }.padding(3).background(DiagramStyle.background, in: .rect(cornerRadius: 8)).diagramBorder()
    }

    private var signals: some View {
        HStack(spacing: 4) {
            signal(true, enabled: filters.long, color: DiagramStyle.long)
            signal(false, enabled: filters.short, color: DiagramStyle.short)
        }
    }

    private func signal(_ long: Bool, enabled: Bool, color: Color) -> some View {
        Button {
            if long { filters.long.toggle(); if !filters.long { filters.short = true } }
            else { filters.short.toggle(); if !filters.short { filters.long = true } }
        } label: {
            HStack(spacing: 4) {
                Path { line in
                    line.move(to: .zero)
                    line.addLine(to: CGPoint(x: 13, y: 0))
                }.stroke(color, style: StrokeStyle(lineWidth: 1.6, dash: long ? [] : [3, 2])).frame(width: 13, height: 1)
                Text(long ? "L5 做多" : "S5 做空").fontWeight(.semibold)
            }.foregroundStyle(color).padding(.horizontal, 6).frame(height: buttonHeight)
                .background(color.opacity(enabled ? 0.07 : 0), in: .rect(cornerRadius: 6))
                .diagramBorder(enabled ? color.opacity(0.5) : DiagramStyle.border)
        }.opacity(enabled ? 1 : 0.5).accessibilityAddTraits(enabled ? .isSelected : [])
    }

    private var extraToggle: some View {
        Button { filters.expanded.toggle() } label: {
            HStack(spacing: 3) {
                Text("扩展")
                if filters.extraCount > 0 { Text("\(filters.extraCount)").fontWeight(.bold) }
                Image(systemName: filters.expanded ? "chevron.up" : "chevron.down").font(.system(size: 9))
            }.foregroundStyle(DiagramStyle.blue).padding(.horizontal, 6).frame(height: buttonHeight)
                .background(filters.expanded ? DiagramStyle.selected : .clear, in: .rect(cornerRadius: 6)).diagramBorder()
        }.accessibilityLabel("扩展周期，已选 \(filters.extraCount) 个")
    }

    private var regular: some View {
        let height = wide ? buttonHeight : buttonHeight * 2 + 4
        return GeometryReader { area in
            HStack(spacing: 4) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 1), spacing: 4), count: wide ? 12 : 6), spacing: 4) {
                    chips(DiagramPeriods.base)
                }.frame(width: max(0, area.size.width - 36))
                Button {
                    filters.selected.formUnion(DiagramPeriods.base)
                    filters.long = true
                    filters.short = true
                    if !timeline.locked { timeline.cursor = nil }
                } label: {
                    Text("全部").foregroundStyle(DiagramStyle.blue)
                        .frame(width: 32, height: height).contentShape(Rectangle())
                }.accessibilityLabel("显示全部常规周期和两条曲线")
            }
        }.frame(height: height)
    }

    private func chips(_ group: [Int], minimumWidth: CGFloat = 0) -> some View {
        ForEach(filters.ordered(group), id: \.self) { m in
            let enabled = filters.selected.contains(m)
            let label = m == 60 ? "1 小时" : "\(m) 分钟"
            Text(label).font(.system(size: wide ? 11 : 12, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.65)
                .foregroundStyle(enabled ? DiagramStyle.text : DiagramStyle.muted)
                .frame(minWidth: minimumWidth, maxWidth: .infinity).frame(height: buttonHeight)
                .background(enabled ? DiagramStyle.selected.opacity(0.65) : .clear, in: .rect(cornerRadius: 5))
                .diagramBorder(enabled ? .clear : DiagramStyle.border).contentShape(Rectangle())
                .onTapGesture(count: 2) { filters.selected = [m] }
                .onTapGesture { filters.toggle(m) }
                .accessibilityAddTraits(enabled ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { filters.toggle(m) }
                .accessibilityAction(named: "单独查看") { filters.selected = [m] }
        }
    }

    private var extras: some View {
        let group = filters.activeExtras
        let allSelected = filters.selected.isSuperset(of: group)
        return VStack(spacing: 4) {
            HStack(spacing: 5) {
                pair("每日对齐 \(DiagramPeriods.extra.count)", "连续循环 \(DiagramPeriods.cycles.count)",
                     first: !filters.showCycles) { filters.showCycles = !$0 }
                    .accessibilityHint("每日从北京时间零点对齐，连续循环从北京时间 2000 年 1 月 1 日零点起跨日累计")
                if wide { extraGrid } else { Spacer(minLength: 0) }
                Button("只看本组") { filters.selected = Set(group) }
                    .foregroundStyle(DiagramStyle.blue).frame(minHeight: 26)
                Button(allSelected ? "清空" : "全选") {
                    if allSelected { filters.selected.subtract(group) }
                    else { filters.selected.formUnion(group) }
                }.foregroundStyle(DiagramStyle.blue).frame(minHeight: 26)
            }
            if !wide { extraGrid }
        }
    }

    @ViewBuilder private var extraGrid: some View {
        let group = filters.activeExtras
        // Keep the controls and the time axis on screen, even with all 38 cycles.
        let anchor = filters.showCycles ? $filters.cycleTop : $filters.dailyTop
        if wide {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 4) { chips(group, minimumWidth: 48) }.scrollTargetLayout()
            }.scrollPosition(id: anchor, anchor: .leading)
                .frame(height: buttonHeight).id(filters.ordered(group))
        } else {
            let rows: CGFloat = filters.showCycles && !short ? 3 : 2
            ScrollView(.vertical) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 1), spacing: 4), count: 5), spacing: 4) {
                    chips(group)
                }.scrollTargetLayout()
            }.scrollPosition(id: anchor, anchor: .topLeading)
                .frame(height: rows * (buttonHeight + 4) - 4).id(filters.ordered(group))
        }
    }

    private var zoom: some View {
        HStack(spacing: wide ? 4 : 6) {
            step(-1)
            Slider(value: Binding(get: { timeline.zoom }, set: { timeline.scale(to: $0) }), in: 1...24, step: 1)
                .accessibilityLabel("横向缩放")
            step(1)
            Button { timeline.scale(to: 1) } label: {
                HStack(spacing: 3) {
                    Text(diagramZoomLabel(timeline.zoom)).monospacedDigit()
                    Image(systemName: "arrow.counterclockwise").font(.system(size: 10))
                }.frame(width: 52, height: buttonHeight)
            }.accessibilityLabel("复位横向缩放")
        }.foregroundStyle(DiagramStyle.blue).disabled(disabled).opacity(timeline.locked ? 0.5 : 1)
    }

    private func step(_ delta: Double) -> some View {
        let limited = delta > 0 ? timeline.zoom == 24 : timeline.zoom == 1
        return Button {
            let whole = delta > 0 ? floor(timeline.zoom) : ceil(timeline.zoom)
            timeline.scale(to: whole + delta)
        } label: {
            Image(systemName: delta > 0 ? "plus" : "minus")
                .frame(width: wide ? 29 : 32, height: buttonHeight).diagramBorder()
        }.disabled(limited).opacity(limited ? 0.35 : 1)
            .accessibilityLabel(delta > 0 ? "横向放大" : "横向缩小")
    }

    private var position: some View {
        let minutes = Int((timeline.span / 60).rounded())
        let label = minutes % 60 == 0 ? "\(minutes / 60) 小时" : "\(minutes) 分钟"
        return HStack(spacing: 6) {
            Text("可见 \(label)").foregroundStyle(DiagramStyle.muted)
            Slider(value: Binding(get: { timeline.position }, set: { timeline.seek(to: $0) }))
                .accessibilityLabel("左右移动时间窗口")
            Button("回到最新 →") { timeline.seek(to: 1) }
                .disabled(timeline.following && timeline.cursor == nil).foregroundStyle(DiagramStyle.blue)
        }.disabled(disabled).opacity(timeline.locked ? 0.5 : 1)
    }
}

func diagramZoomLabel(_ zoom: Double) -> String {
    let rounded = (zoom * 10).rounded() / 10
    return (rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%.1f", rounded)) + "×"
}

extension View {
    func diagramBorder(_ color: Color = DiagramStyle.border) -> some View {
        overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(color, lineWidth: 1) }
            .contentShape(Rectangle())
    }
}
