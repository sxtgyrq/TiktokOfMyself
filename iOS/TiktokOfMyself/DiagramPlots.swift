import SwiftUI
import UIKit

// The plots and the pinned time axis share a single horizontal transform.
struct DiagramPlots: View {
    let series: [Int: [DiagramPoint]]
    let periods: [Int]
    let start: Date
    let end: Date
    let split: Bool
    let showL5: Bool
    let showS5: Bool
    let locked: Bool
    let toggleLock: () -> Void
    let focus: (Int) -> Void
    let pan: (Double) -> Void
    let zoom: Double
    @Binding var cursor: Date?
    @Binding var topPeriod: Int?
    @Binding var legendPeriod: Int?
    let traces: [Int: DiagramAlertTrace]
    let replay: Int
    let footer: DiagramFooter
    var integralBounds: ClosedRange<Date>? = nil
    var breakout: DiagramAlertRule? = nil
    var pinch: ((Double, Date, Double) -> Void)? = nil
    var hidePeriod: ((Int) -> Void)? = nil

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var pinching = false
    @State private var pinchStart: (zoom: Double, time: Date, fraction: Double)?
    @State private var ignoreTouchUntil = Date.distantPast
    @State private var preview: Date?
    @State private var appearedRows: Set<Int> = []
    @State private var previousRows: [Int] = []
    @State private var fading: Set<Int> = []
    @State private var retainedHeight: CGFloat = 0
    @State private var scroll = PlotScrollMetrics()
    @State private var selection = DiagramIntegralSelection()
    @State private var picking = false
    @State private var firstPick: Date?
    @State private var editingRange = false

    private var inspect: Date? { cursor ?? (locked ? nil : preview) }
    private var measuring: Bool { integralBounds != nil && periods.count == 1 }
    private var interval: ClosedRange<Date> { selection.range(in: start...end) }
    private var canPinch: Bool { pinch != nil && !locked && !picking && !periods.isEmpty }
    private var acceptsTouch: Bool { !pinching && pinchStart == nil && Date.now >= ignoreTouchUntil }

    var body: some View {
        GeometryReader { geo in
            let wide = verticalSizeClass == .compact && geo.size.width >= 480
            let scale = PlotScale(start: start, end: end, width: geo.size.width, wide: wide, split: split)
            let hasAxis = !periods.isEmpty || locked
            let axisHeight: CGFloat = wide ? 34 : 40
            let singleRow = wide && geo.size.width >= 620
            let barHeight: CGFloat = measuring ? (singleRow ? 42 : 78) : 0
            let viewport = max(0, geo.size.height - (hasAxis ? axisHeight : 0))
            let room = max(0, viewport - barHeight)
            let layout = PlotLayout(split: split, single: periods.count == 1, wide: wide,
                                    ascending: periods.count > 1 && periods[0] < periods[1])
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        VStack(spacing: 0) {
                            if measuring, let minutes = periods.first, let integralBounds {
                                integralBar(minutes, singleRow: singleRow)
                                    .frame(height: barHeight)
                                    .background(plotColor(0x101b2a))
                                    .overlay(alignment: .bottom) { plotDivider }
                                    .sheet(isPresented: $editingRange) {
                                        IntegralEditor(range: interval, bounds: integralBounds) { selection.set($0) }
                                    }
                            }
                            if periods.isEmpty {
                                Text("请选择要显示的周期").foregroundStyle(DiagramStyle.muted)
                                    .frame(maxWidth: .infinity, minHeight: max(120, room * 0.7))
                            } else if split {
                                splitCharts(scale, room: room)
                            } else {
                                mergedChart(scale, room: room)
                            }
                            footer
                        }
                        .frame(minHeight: split && !measuring ? retainedHeight : 0, alignment: .top)
                        .onGeometryChange(for: CGFloat.self) { metrics in
                            max(0, -metrics.frame(in: .named("plotViewport")).minY)
                        } action: { offset in
                            scroll.offset = offset
                            // A short tail must not force an upward jump on deletion.
                            // Give the space back as soon as the user scrolls up.
                            if retainedHeight > offset + viewport { retainedHeight = offset + viewport }
                        }
                    }
                    .coordinateSpace(name: "plotViewport")
                    // Restoring a row anchor would scroll the single-period controls out of view.
                    .scrollPosition(id: measuring ? .constant(nil) : (split ? $topPeriod : (wide ? .constant(nil) : $legendPeriod)), anchor: .top)
                    // A filter edit is a row diff, not a new scroll view.
                    .id(layout)
                    .task(id: periods) { await updateRows(viewport: viewport) }
                    .onChange(of: layout) { _, _ in retainedHeight = 0 }
                    .scrollDisabled(pinching)
                    .simultaneousGesture(magnify(scale))
                    .overlay(alignment: .topTrailing) {
                        if pinching && canPinch {
                            Text(diagramZoomLabel(zoom)).monospacedDigit().font(.caption.bold())
                                .padding(.horizontal, 9).padding(.vertical, 5)
                                .background(DiagramStyle.selected.opacity(0.94), in: Capsule())
                                .padding(8).allowsHitTesting(false)
                        }
                    }
                    .onChange(of: replay) { _, _ in
                        // Only an explicit replay may scroll to an off-screen rule.
                        guard split, appearedRows.isDisjoint(with: traces.keys),
                              let first = periods.first(where: { traces[$0] != nil }) else { return }
                        proxy.scrollTo(first, anchor: .center)
                    }
                }
                if hasAxis { axis(scale).frame(height: axisHeight) }
            }
        }
        .background(DiagramStyle.panel)
        .onChange(of: [start, end]) { _, _ in
            if !locked, let cursor, cursor < start || cursor > end { self.cursor = nil }
        }
        .onChange(of: locked) { _, _ in preview = nil }
        .onChange(of: pinching) { _, active in
            preview = nil
            if !active {
                pinchStart = nil
                ignoreTouchUntil = .now.addingTimeInterval(0.12)
            }
        }
        .onChange(of: periods) { _, _ in cancelPick() }
        .onChange(of: integralBounds.map { $0.upperBound.timeIntervalSince($0.lowerBound) }) { _, _ in
            selection.follow()
            cancelPick()
        }
        #if targetEnvironment(simulator)
        .task(id: periods) {
            guard measuring, periods == [1], ProcessInfo.processInfo.arguments.contains("--test-btc-area") else { return }
            do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            let span = end.timeIntervalSince(start)
            selection.move(start: true, to: start.addingTimeInterval(span * 0.25), in: start...end)
            selection.move(start: false, to: start.addingTimeInterval(span * 0.75), in: start...end)
            let value = DiagramIntegral.measure(series[1] ?? [], minutes: 1, from: interval.lowerBound, to: interval.upperBound)
            guard selection.isFixed, interval.lowerBound > start, interval.upperBound < end,
                  value.covered > 0, value.l5.isFinite, value.s5.isFinite else { return }
            try? Data().write(to: URL.documentsDirectory.appending(path: "area-ready"))
        }
        #endif
    }

    // One recognizer spans all the rows, so the fingers can be on different
    // charts. Only time changes; neither plot height nor the Y scale changes.
    private func magnify(_ scale: PlotScale) -> some Gesture {
        MagnifyGesture(minimumScaleDelta: 0.012)
            .updating($pinching) { _, active, _ in active = canPinch }
            .onChanged { value in
                guard canPinch, let pinch else { return }
                if pinchStart == nil {
                    let x = value.startAnchor.x * scale.width - scale.offset - scale.left
                    let fraction = Double(min(1, max(0, x / scale.length)))
                    pinchStart = (zoom, scale.start.addingTimeInterval(scale.duration * fraction), fraction)
                }
                guard let initial = pinchStart else { return }
                pinch(initial.zoom * Double(value.magnification), initial.time, initial.fraction)
            }
            .onEnded { _ in pinchStart = nil }
    }

    private var visibleRows: [Int] {
        guard periods.count > 1, previousRows.count > 1,
              (periods[0] < periods[1]) == (previousRows[0] < previousRows[1]) else { return periods }
        return previousRows
    }

    // Hold the old rows for the fade only. A new edit cancels the pending
    // task; the persisted selection is always the latest user choice.
    @MainActor private func updateRows(viewport: CGFloat) async {
        let old = visibleRows
        let removed = Set(old).subtracting(periods)
        let slide = split && !reduceMotion && !appearedRows.isDisjoint(with: removed)
        func successor(_ id: Int?) -> Int? {
            guard let id, removed.contains(id), let index = old.firstIndex(of: id) else { return id }
            // Prefer the following visible row, then the previous one at the end.
            return old[index...].first(where: periods.contains) ?? old[..<index].last(where: periods.contains)
        }
        if slide {
            withAnimation(.easeOut(duration: 0.12)) { fading = removed }
            do { try await Task.sleep(for: .milliseconds(125)) } catch { return }
        }
        guard !Task.isCancelled else { return }
        if split, !removed.isEmpty, periods.count > 1, !Set(old).isDisjoint(with: periods) {
            retainedHeight = scroll.offset + viewport
        }
        withAnimation(slide ? .easeInOut(duration: 0.22) : nil) {
            if let topPeriod, removed.contains(topPeriod) { self.topPeriod = successor(topPeriod) }
            if let legendPeriod, removed.contains(legendPeriod) { self.legendPeriod = successor(legendPeriod) }
            previousRows = periods
            fading = []
        }
    }

    private func cancelPick() {
        picking = false
        firstPick = nil
    }

    private func pick(_ minute: Date) {
        // PlotScale already rounds and clips to the visible edges, including partial minutes.
        guard let firstPick else { self.firstPick = minute; return }
        guard abs(firstPick.timeIntervalSince(minute)) >= 60 else { return }
        selection.set(min(firstPick, minute)...max(firstPick, minute))
        cancelPick()
    }

    private func integralBar(_ minutes: Int, singleRow: Bool) -> some View {
        let range = interval
        let value = DiagramIntegral.measure(series[minutes] ?? [], minutes: minutes,
                                            from: range.lowerBound, to: range.upperBound)
        let dates = plotStamp(range.lowerBound) + " – " + plotStamp(range.upperBound)
        let prompt = firstPick.map { plotStamp($0) + " · 选终点" } ?? "点图选择起点"
        let controls = HStack(spacing: 5) {
            Button {
                cancelPick()
                editingRange = true
            } label: {
                HStack(spacing: 4) {
                    Text(picking ? prompt : dates).monospacedDigit()
                    Image(systemName: "pencil")
                }.frame(maxWidth: .infinity)
            }
            .accessibilityLabel("设置积分区间，北京时间 " + dates)
            Button(picking ? "取消选取" : "图上选取") {
                firstPick = nil
                picking.toggle()
            }.background(picking ? DiagramStyle.selected : .clear, in: .rect(cornerRadius: 6))
            Button("跟随视图") {
                cancelPick()
                selection.follow()
            }.background(!selection.isFixed && !picking ? DiagramStyle.selected : .clear, in: .rect(cornerRadius: 6))
        }
        .buttonStyle(IntegralButtonStyle())
        .frame(width: singleRow ? 320 : nil)
        let stats = IntegralNumbers(l5: value.l5, s5: value.s5, covered: value.covered,
                                    duration: range.upperBound.timeIntervalSince(range.lowerBound) / 60)
        return Group {
            if singleRow {
                HStack(spacing: 12) { controls; stats }
            } else {
                VStack(spacing: 5) { controls; stats }
            }
        }
        .lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 7)
    }

    private func splitCharts(_ scale: PlotScale, room: CGFloat) -> some View {
        let height: CGFloat
        if scale.wide {
            let minimum: CGFloat = min(106, max(88, room - 1))
            let half: CGFloat = floor(room / 2) - 1
            height = periods.count == 1 ? min(420, max(90, room)) : min(178, max(minimum, half))
        } else {
            height = periods.count == 1 ? min(600, max(150, room - 40))
                : min(196, max(128, scale.width * 0.265))
        }
        return LazyVStack(spacing: 0) {
            ForEach(visibleRows, id: \.self) { minutes in
                Group {
                    if scale.wide {
                        HStack(spacing: 4) {
                            periodHeader(minutes, scale).frame(width: 115)
                            periodPlot(minutes, scale).frame(height: height)
                        }
                    } else {
                        VStack(spacing: 0) {
                            periodHeader(minutes, scale)
                            periodPlot(minutes, scale).frame(height: height)
                        }
                    }
                }
                .padding(.horizontal, scale.wide ? 9 : 10)
                .background((visibleRows.firstIndex(of: minutes) ?? 0).isMultiple(of: 2)
                            ? DiagramStyle.panel : plotColor(0x101722))
                .overlay(alignment: .bottom) { plotDivider }
                .opacity(fading.contains(minutes) ? 0 : 1)
                .allowsHitTesting(!fading.contains(minutes))
                .transition(.identity)
                .id(minutes)
                .onAppear { appearedRows.insert(minutes) }
                .onDisappear { appearedRows.remove(minutes) }
            }
        }
        .scrollTargetLayout()
    }

    @ViewBuilder private func mergedChart(_ scale: PlotScale, room: CGFloat) -> some View {
        // The list can be reversed without changing which curves paint on top.
        let combined = plot(periods.sorted(), scale)
        let list = LazyVStack(spacing: 0) {
            if !scale.wide {
                // Include the plot itself as a target, so the first legend item
                // doesn't scroll the entire chart off screen on the next launch.
                combined.frame(height: min(580, max(175, room * 0.78)))
                    .padding(.horizontal, 5).background(DiagramStyle.panel).id(0)
            }
            ForEach(periods, id: \.self) { minutes in
                readout(minutes, scale)
                    .padding(.horizontal, scale.wide ? 8 : 10)
                    .overlay(alignment: .top) { plotDivider }
                    .id(minutes)
            }
        }.scrollTargetLayout().background(plotColor(0x101722))
        if scale.wide {
            // A long legend must not stretch the shared plot to the height of 60 rows.
            HStack(alignment: .top, spacing: 0) {
                combined.padding(.horizontal, 8)
                ScrollView(.vertical) { list }
                    .scrollPosition(id: $legendPeriod, anchor: .top).frame(width: 136)
            }.frame(height: max(90, room))
        } else {
            list
        }
    }

    private var plotDivider: some View { Rectangle().fill(DiagramStyle.border).frame(height: 1) }

    // Only live split rows can be hidden. The shared legend and historical
    // preview keep their existing focus buttons and gestures.
    @ViewBuilder private func periodHeader(_ minutes: Int, _ scale: PlotScale) -> some View {
        if let hidePeriod {
            readout(minutes, scale)
                .modifier(PeriodHeaderSwipe {
                    guard acceptsTouch, !picking, periods.contains(minutes) else { return }
                    hidePeriod(minutes)
                })
                .accessibilityIdentifier("periodHeader-\(minutes)")
                .accessibilityAction(named: "隐藏此周期") { hidePeriod(minutes) }
        } else {
            readout(minutes, scale)
        }
    }

    private func periodPlot(_ minutes: Int, _ scale: PlotScale) -> some View {
        plot([minutes], scale)
            #if targetEnvironment(simulator)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("走势图")
            .accessibilityIdentifier("periodPlot-\(minutes)")
            #endif
    }

    private func readout(_ minutes: Int, _ scale: PlotScale) -> some View {
        let sample = series[minutes]?.plotPoint(at: inspect ?? end, minutes: minutes)
        let name = minutes == 60 ? "1 小时" : "\(minutes) 分钟"
        let narrow = scale.width < 370
        let palette = PlotStyle(minutes, multiple: !split && periods.count > 1)
        let stamp = sample.map { plotStamp($0.end, stacked: scale.wide || scale.width <= 400) } ?? "—"
        let heading = HStack(spacing: scale.wide ? 3 : 8) {
            Button { focus(minutes) } label: {
                HStack(spacing: 3) {
                    Text(name)
                    Image(systemName: "viewfinder").font(.system(size: 11)).foregroundStyle(plotColor(0x8799b4))
                }
                .font(.system(size: scale.wide || narrow ? 13 : 14, weight: .semibold))
                .foregroundStyle(DiagramStyle.text)
                .frame(minHeight: scale.wide ? 26 : 34).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(periods.count == 1 ? "显示同组全部周期" : "单独查看" + name)
            if scale.wide { Spacer(minLength: 0) }
            Text(stamp).font(.system(size: 11, design: .monospaced))
                .foregroundStyle(DiagramStyle.muted).multilineTextAlignment(.trailing)
        }
        return Group {
            if scale.wide {
                VStack(spacing: split ? 4 : 1) {
                    heading
                    if showL5 { value("L5", sample?.l5, palette.long, wide: true, size: split ? 13 : 12) }
                    if showS5 { value("S5", sample?.s5, palette.short, wide: true, size: split ? 13 : 12) }
                }.padding(.vertical, split ? 0 : 2)
            } else {
                HStack(spacing: narrow ? 5 : 9) {
                    heading
                    Spacer(minLength: 0)
                    if showL5 { value("L5", sample?.l5, palette.long, wide: false, size: narrow ? 12 : 14) }
                    if showS5 { value("S5", sample?.s5, palette.short, wide: false, size: narrow ? 12 : 14) }
                }.padding(.top, 5)
            }
        }
        .minimumScaleFactor(0.8)
    }

    private func value(_ label: String, _ number: Double?, _ color: Color, wide: Bool, size: CGFloat) -> some View {
        HStack(spacing: 4) {
            if wide {
                Path { path in
                    path.move(to: .zero)
                    path.addLine(to: CGPoint(x: 10, y: 0))
                }.stroke(color, style: StrokeStyle(lineWidth: 1.5, dash: label == "S5" ? [3, 2] : []))
                    .frame(width: 10, height: 1)
            }
            Text(label)
            if wide { Spacer(minLength: 0) }
            Text(number.map { String(format: "%.4f", $0) } ?? "—").fontWeight(.semibold)
        }
        .foregroundStyle(color).font(.system(size: size, design: .monospaced)).lineLimit(1)
    }

    private func plot(_ lines: [Int], _ scale: PlotScale) -> some View {
        let marker = inspect
        let traceL5 = showL5 && (breakout?.allowLong ?? true)
        let traceS5 = showS5 && (breakout?.allowShort ?? true)
        let thresholds = (traceL5 || traceS5) && lines.contains(where: { traces[$0] != nil }) ? breakout : nil
        let tracks = lines.compactMap { minutes -> PlotTrace? in
            guard let trace = traces[minutes], trace.start <= scale.end, trace.end >= scale.start else { return nil }
            let path = trace.path(in: series[minutes] ?? [])
            guard !path.points.isEmpty || trace.missing == trace.end else { return nil }
            return PlotTrace(trace: trace, path: path, palette: PlotStyle(minutes, multiple: lines.count > 1))
        }
        return Canvas { context, size in
            let chart = PlotDrawing(scale: scale, height: size.height, marker: marker)
            if measuring {
                chart.paintInterval(&context, range: interval, fixed: selection.isFixed, firstPick: firstPick)
            }
            chart.paint(&context, series: series, lines: lines, showL5: showL5, showS5: showS5, breakout: thresholds)
            if let thresholds {
                for track in tracks {
                    chart.markBreakout(&context, track.trace, rule: thresholds)
                }
            }
        }
        .overlay {
            if !tracks.isEmpty && (traceL5 || traceS5) {
                TraceOverlay(scale: scale, marker: marker, tracks: tracks, replay: replay,
                             showL5: traceL5, showS5: traceS5)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .overlay {
            if !locked || (measuring && picking) {
                PlotGestures(tap: { x in
                    guard acceptsTouch else { return }
                    let time = scale.minute(at: x)
                    if measuring && picking { pick(time); return }
                    cursor = time == cursor ? nil : time
                }, drag: { x, delta in
                    guard acceptsTouch, !measuring || !picking else { return }
                    if zoom > 1 {
                        cursor = nil
                        pan(-Double(delta / scale.length) * scale.duration)
                    } else if cursor == nil {
                        preview = scale.minute(at: x)
                    }
                }, finish: { preview = nil })
            }
        }
        .overlay {
            if measuring && !picking {
                IntegralHandles(scale: scale, selection: $selection)
                    .allowsHitTesting(!pinching)
            }
        }
    }

    private func axis(_ scale: PlotScale) -> some View {
        let marker = inspect
        return ZStack(alignment: .leading) {
            plotColor(0x101722)
            if !periods.isEmpty {
                Canvas { context, size in
                    scale.drawAxis(&context, height: size.height, marker: marker)
                }
            }
            Button(action: toggleLock) {
                HStack(spacing: 4) {
                    Image(systemName: locked ? "lock" : "lock.open")
                    Text(locked ? "解锁" : "锁定")
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(plotColor(locked ? 0xffd18a : 0xa8d1ff))
                .frame(width: 60, height: scale.wide ? 30 : 34)
                .background(plotColor(locked ? 0x30271c : 0x142235), in: .rect(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).stroke(plotColor(locked ? 0x896633 : 0x36516f)) }
            }
            .buttonStyle(.plain).padding(.leading, 6)
            .accessibilityLabel(locked ? "解锁时间轴" : "锁定时间轴")
        }.overlay(alignment: .top) { plotDivider }
    }
}

private struct PlotLayout: Hashable {
    let split, single, wide, ascending: Bool
}

// Tracking every pixel in @State would invalidate every plot while scrolling.
private final class PlotScrollMetrics {
    var offset: CGFloat = 0
}

private func plotColor(_ rgb: Int) -> Color {
    Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
}

private func plotStamp(_ time: Date, stacked: Bool = false) -> String {
    let stamp = DiagramStyle.date.string(from: time)
    return stacked ? stamp.replacingOccurrences(of: " ", with: "\n") : stamp
}

private struct IntegralButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 11, weight: .medium))
            .foregroundStyle(DiagramStyle.blue)
            .padding(.horizontal, 5).frame(height: 33).contentShape(Rectangle())
            .overlay { RoundedRectangle(cornerRadius: 6).stroke(plotColor(0x36516f)) }
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

private struct IntegralNumbers: View {
    let l5, s5, covered, duration: Double

    private func minutes(_ value: Double) -> String {
        String(format: "%.2f", value).replacingOccurrences(of: "\\.?0+$", with: "", options: .regularExpression)
    }

    private func metric(_ title: String, _ value: Double, _ color: Color, signed: Bool = false) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(title).foregroundStyle(signed ? DiagramStyle.muted : color)
            Text(covered > 0 ? String(format: signed && value > 0 ? "%+.4f" : "%.4f", value) : "—")
                .monospacedDigit().fontWeight(.semibold).foregroundStyle(color)
        }.frame(maxWidth: .infinity, alignment: .trailing)
    }

    var body: some View {
        let partial = duration - covered > 0.000001
        let total = partial ? "/" + minutes(duration) : ""
        let diff = ((l5 - s5) * 10000).rounded() / 10000
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
                Text("区间积分").fontWeight(.semibold)
                Text(covered > 0 ? "有效 " + minutes(covered) + total + " 分" : "无连续数据")
                    .font(.system(size: 10)).foregroundStyle(partial ? plotColor(0xffce8b) : DiagramStyle.muted)
            }
            metric("∫ L5", l5, DiagramStyle.long)
            metric("∫ S5", s5, DiagramStyle.short)
            metric("L5 − S5", diff == 0 ? 0 : diff,
                   diff > 0 ? DiagramStyle.long : (diff < 0 ? DiagramStyle.short : DiagramStyle.text), signed: true)
        }.font(.system(size: 12))
    }
}

private struct IntegralEditor: View {
    let bounds: ClosedRange<Date>
    let apply: (ClosedRange<Date>) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var from: Date
    @State private var to: Date

    init(range: ClosedRange<Date>, bounds: ClosedRange<Date>, apply: @escaping (ClosedRange<Date>) -> Void) {
        self.bounds = bounds
        self.apply = apply
        func clamp(_ date: Date) -> Date {
            let minute = Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 60).rounded() * 60)
            return min(bounds.upperBound, max(bounds.lowerBound, minute))
        }
        _from = State(initialValue: clamp(range.lowerBound))
        _to = State(initialValue: clamp(range.upperBound))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("北京时间 · UTC+8") {
                    DatePicker("起点", selection: $from, in: bounds)
                    DatePicker("终点", selection: $to, in: bounds)
                    if from >= to { Text("终点须晚于起点").foregroundStyle(DiagramStyle.short) }
                }
                Text("仅累计相邻完结点之间的积分，跳过缺失时段。").font(.footnote)
            }
            .datePickerStyle(.compact)
            .navigationTitle("积分区间").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") { apply(from...to); dismiss() }
                        .disabled(from >= to || !bounds.contains(from) || !bounds.contains(to))
                }
            }
        }
        .environment(\.timeZone, TimeZone(secondsFromGMT: 8 * 3600)!)
        .environment(\.locale, Locale(identifier: "zh_CN"))
        .presentationDetents([.medium, .large])
    }
}

private extension PlotDrawing {
    func paintInterval(_ context: inout GraphicsContext, range: ClosedRange<Date>, fixed: Bool, firstPick: Date?) {
        let left = max(scale.left, scale.x(range.lowerBound))
        let right = min(scale.right, scale.x(range.upperBound))
        if fixed, right > left {
            let rect = CGRect(x: left, y: top, width: right - left, height: bottom - top)
            context.fill(Path(rect), with: .color(DiagramStyle.blue.opacity(0.12)))
        }
        for date in [range.lowerBound, range.upperBound] where (scale.start...scale.end).contains(date) {
            let x = scale.x(date)
            context.plotRule(x, top, x, bottom, 0x86bde9, dash: [4, 3])
        }
        if let firstPick, (scale.start...scale.end).contains(firstPick) {
            let x = scale.x(firstPick)
            context.plotRule(x, top, x, bottom, 0xffce8b)
        }
    }
}

private struct IntegralHandles: View {
    let scale: PlotScale
    @Binding var selection: DiagramIntegralSelection
    @GestureState private var origin: CGFloat?

    var body: some View {
        let visible = scale.start...scale.end
        let range = selection.range(in: visible)
        GeometryReader { geo in
            if visible.contains(range.lowerBound) {
                handle(true, date: range.lowerBound, height: geo.size.height)
            }
            if visible.contains(range.upperBound) {
                handle(false, date: range.upperBound, height: geo.size.height)
            }
        }
    }

    private func handle(_ start: Bool, date: Date, height: CGFloat) -> some View {
        let x = scale.x(date)
        // Separate the hit targets vertically even when both endpoints project to one pixel.
        let y = start ? height - 24 : 24
        return Text(start ? "起" : "止")
            .font(.system(size: 12, weight: .bold)).foregroundStyle(DiagramStyle.background)
            .frame(width: 20, height: 22)
            .background(DiagramStyle.blue, in: .rect(cornerRadius: 5))
            .frame(width: 44, height: 44).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .updating($origin) { _, value, _ in if value == nil { value = x } }
                .onChanged { gesture in
                    let point = scale.minute(at: (origin ?? x) + gesture.translation.width)
                    selection.move(start: start, to: point, in: scale.start...scale.end)
                })
            .accessibilityLabel(start ? "积分起点" : "积分终点")
            .accessibilityValue(plotStamp(date))
            .accessibilityAdjustableAction { direction in
                let point = date.addingTimeInterval(direction == .increment ? 60 : -60)
                selection.move(start: start, to: point, in: scale.start...scale.end)
            }
            .position(x: x, y: y)
    }
}

private struct PlotStyle {
    static let colors: [Int: (Int, Int)] = [
        1: (0x63c9f8, 0xe980a2),
        2: (0x29aaa7, 0xdf5978), 3: (0x48bfdc, 0xf47c64), 4: (0x6bd5a0, 0xf18ccc),
        5: (0x4ee1b1, 0xff92a7), 6: (0x77c885, 0xe787c7), 8: (0x48c5be, 0xff829d),
        9: (0x74ddcb, 0xfd9a92), 10: (0x67dcf5, 0xff9864),
        12: (0x60ffcf, 0xff737d), 15: (0x91f2d4, 0xffb794), 16: (0x60ccb9, 0xff9d87),
        18: (0x50cce7, 0xf1789e), 20: (0xa0dca3, 0xf8a6d9), 24: (0x9ddf87, 0xf584d6),
        30: (0x39e589, 0xff6abe), 32: (0x8fcaff, 0xff8d83), 36: (0x76f5d7, 0xffb777),
        40: (0xbcde79, 0xe08ce5), 45: (0x77e5ff, 0xff738d), 48: (0x70ed9e, 0xf6a7cf),
        60: (0xb7ed78, 0xff635e)
    ]
    let long: Color
    let short: Color
    let weight: Double

    init(_ minutes: Int, multiple: Bool) {
        // Match Chart.html's palette and drawing order for mixed-period overlays.
        let cycle = DiagramPeriods.cycles.firstIndex(of: minutes)
        let key = cycle.map { DiagramPeriods.extra[$0 % DiagramPeriods.extra.count] } ?? minutes
        let colors = multiple ? Self.colors[key] : nil
        long = colors.map { plotColor($0.0) } ?? DiagramStyle.long
        short = colors.map { plotColor($0.1) } ?? DiagramStyle.short
        let base = DiagramPeriods.base
        let index = base.prefix { $0 < minutes }.count
        weight = cycle != nil ? Double(minutes) / 60
            : Double(index) / Double(base.contains(minutes) ? base.count - 1 : base.count)
    }
}

private extension Array where Element == DiagramPoint {
    func firstAfter(_ time: Date) -> Int {
        var low = 0, high = count
        while low < high {
            let mid = (low + high) / 2
            if self[mid].end <= time { low = mid + 1 } else { high = mid }
        }
        return low
    }

    // No stale values across a missing candle, and no future samples at the cursor.
    func plotPoint(at time: Date, minutes: Int) -> DiagramPoint? {
        let index = firstAfter(time) - 1
        guard index >= 0, time.timeIntervalSince(self[index].end) < Double(minutes * 60) else { return nil }
        return self[index]
    }
}

private extension GraphicsContext {
    mutating func plotRule(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat,
                           _ color: Int, dash: [CGFloat] = []) {
        var path = Path()
        path.move(to: CGPoint(x: x1, y: y1))
        path.addLine(to: CGPoint(x: x2, y: y2))
        stroke(path, with: .color(plotColor(color)), style: StrokeStyle(lineWidth: 1, dash: dash))
    }

    mutating func plotText(_ string: String, x: CGFloat, y: CGFloat, color: Int, size: CGFloat = 11,
                           bold: Bool = false, anchor: UnitPoint = .center) {
        let label = Text(verbatim: string)
            .font(.system(size: size, weight: bold ? .semibold : .regular, design: .monospaced))
            .foregroundColor(plotColor(color))
        draw(label, at: CGPoint(x: x, y: y), anchor: anchor)
    }
}

private struct PlotScale {
    let start, end: Date
    let width, offset, left, length: CGFloat
    let duration: Double
    let wide, compact: Bool
    private(set) var ticks: [(date: Date, x: CGFloat, midnight: Bool)] = []
    var right: CGFloat { left + length }

    init(start: Date, end: Date, width: CGFloat, wide: Bool, split: Bool) {
        self.start = start
        self.end = end
        self.width = width
        self.wide = wide
        duration = max(1, end.timeIntervalSince(start))
        // Subtract the same margins and landscape legend columns used by the layout.
        offset = split ? (wide ? 128 : 10) : (wide ? 8 : 5)
        let trailing: CGFloat = split ? (wide ? 9 : 10) : (wide ? 144 : 5)
        let plotWidth = width - offset - trailing
        compact = plotWidth < 680
        left = plotWidth < 500 ? 29 : 38
        length = max(1, plotWidth - left - (plotWidth < 500 ? 9 : 14))
        let steps = [1, 2, 5, 10, 15, 30, 60, 120, 180, 240, 360, 480, 720, 1440, 2880, 4320]
        let minStep = (compact ? 55.0 : 100.0) * duration / Double(length) / 60
        let step = Double(steps.first { Double($0) >= minStep } ?? 4320) * 60
        let zone = 8.0 * 3600
        var tick = ceil((start.timeIntervalSince1970 + zone) / step) * step
        while tick <= end.timeIntervalSince1970 + zone {
            let date = Date(timeIntervalSince1970: tick - zone)
            let xx = x(date)
            ticks.append((date, xx, Int(tick).isMultiple(of: 86400)))
            tick += step
        }
    }

    func x(_ time: Date) -> CGFloat {
        left + length * CGFloat(time.timeIntervalSince(start) / duration)
    }

    func minute(at x: CGFloat) -> Date {
        let fraction = Double(min(1, max(0, (x - left) / length)))
        let seconds = start.timeIntervalSince1970 + fraction * duration
        return min(end, max(start, Date(timeIntervalSince1970: (seconds / 60).rounded() * 60)))
    }

    func drawAxis(_ context: inout GraphicsContext, height: CGFloat, marker: Date?) {
        let margin: CGFloat = 71  // reserve the lock control
        let half: CGFloat = compact ? 21 : 44
        let middle = height / 2 + 2
        let center = marker.map { min(width - 52, max(margin + 52, offset + x($0))) }
        for tick in ticks {
            let xx = offset + tick.x
            guard xx >= margin + half, xx <= width - half else { continue }
            if let center, abs(xx - center) < half + 52 { continue }
            context.plotRule(xx, 0, xx, 5, tick.midnight ? 0xa8d1ff : 0x53657b)
            let color = tick.midnight ? 0xdbebff : 0xb6c7dc
            let time = plotStamp(tick.date)
            if compact {
                context.plotText(String(time.prefix(5)), x: xx, y: middle - 6.5, color: color, bold: tick.midnight)
                context.plotText(String(time.suffix(5)), x: xx, y: middle + 6.5, color: color, bold: tick.midnight)
            } else {
                context.plotText(time, x: xx, y: middle, color: color, size: 12, bold: tick.midnight)
            }
        }
        if let marker, let center {
            let mark = offset + x(marker)
            context.plotRule(mark, 0, mark, wide ? 5 : 8, 0xa8d1ff)
            let rect = CGRect(x: center - 49, y: height / 2 - 12, width: 98, height: 25)
            context.fill(Path(roundedRect: rect, cornerRadius: 5), with: .color(plotColor(0x294667)))
            context.plotText(plotStamp(marker), x: center, y: height / 2, color: 0xf2f7ff, size: 12, bold: true)
        }
    }
}

private struct PlotDrawing {
    let scale: PlotScale
    let height: CGFloat
    let marker: Date?
    var top: CGFloat { height < 220 ? 11 : 18 }
    var bottom: CGFloat { height - 12 }
    var font: CGFloat { scale.left == 29 ? 10.5 : 12 }

    func y(_ value: Double) -> CGFloat { bottom - (bottom - top) * CGFloat(value) }

    func markBreakout(_ context: inout GraphicsContext, _ trace: DiagramAlertTrace, rule: DiagramAlertRule) {
        guard trace.status == "alarm" || trace.status == "silent", (scale.start...scale.end).contains(trace.end),
              let value = rule.allowLong ? trace.l5 : trace.s5 else { return }
        let ring = traceDot(scale.x(trace.end), y(value), 7)
        let ink = trace.status == "alarm" ? 0xffb454 : 0x9cd4ff
        context.stroke(ring, with: .color(plotColor(ink)), lineWidth: 2)
    }

    func paint(_ context: inout GraphicsContext, series: [Int: [DiagramPoint]], lines: [Int],
               showL5: Bool, showS5: Bool, breakout: DiagramAlertRule?) {
        guard height >= 60, scale.length > 40 else { return }
        let levels = height < 220 ? 2 : (height < 360 ? 4 : 10)
        for index in 0...levels {
            let value = Double(index) / Double(levels)
            let yy = y(value)
            let mid = index == levels / 2
            context.plotRule(scale.left, yy, scale.right, yy, mid ? 0x53657b : 0x263346, dash: mid ? [3, 4] : [])
            let label = String(format: levels == 4 && index % 2 == 1 ? "%.2f" : "%.1f", value)
            context.plotText(label, x: scale.left - 3, y: yy, color: mid ? 0xc3d4e7 : 0x8da0b8,
                             size: font, anchor: .trailing)
        }
        for tick in scale.ticks {
            context.plotRule(tick.x, top, tick.x, bottom, tick.midnight ? 0x44546c : 0x202e40)
        }
        if let breakout {
            let threshold = y(breakout.threshold), strong = y(breakout.strongThreshold)
            context.plotRule(scale.left, threshold, scale.right, threshold, 0x90c5ef, dash: [5, 4])
            context.plotRule(scale.left, strong, scale.right, strong, 0xffb454, dash: [2, 4])
        }
        var layer = context
        layer.clip(to: Path(CGRect(x: scale.left - 1, y: top - 4, width: scale.length + 6, height: bottom - top + 8)))
        var hasData = false
        for minutes in lines {
            guard let samples = series[minutes], !samples.isEmpty else { continue }
            // Include the immediate neighbors to clip each continuous run at the viewport.
            let first = max(0, samples.firstAfter(scale.start) - 1)
            let last = min(samples.count, samples.firstAfter(scale.end) + 1)
            let points = samples[first..<last]
            let selected = samples.plotPoint(at: marker ?? scale.end, minutes: minutes)
            let multiple = lines.count > 1
            let palette = PlotStyle(minutes, multiple: multiple)
            layer.opacity = multiple ? 0.5 + 0.46 * palette.weight : 1
            let width: CGFloat = multiple ? 1.1 + 1.08 * CGFloat(palette.weight)
                : (height >= 220 ? 2 : (minutes <= 5 ? 1.4 : 1.85))
            for short in [true, false] where short ? showS5 : showL5 {
                let color = short ? palette.short : palette.long
                let path = curve(points, spacing: Double(minutes * 60), short: short, hasData: &hasData)
                let style = StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round, dash: short ? [5, 4] : [])
                layer.stroke(path, with: .color(color), style: style)
                if let selected, selected.end >= scale.start {
                    let radius: CGFloat = marker == nil ? 2.6 : 3.6
                    let xx = scale.x(selected.end), yy = y(short ? selected.s5 : selected.l5)
                    let dot = Path(ellipseIn: CGRect(x: xx - radius, y: yy - radius, width: radius * 2, height: radius * 2))
                    layer.fill(dot, with: .color(short ? plotColor(0x101824) : color))
                    layer.stroke(dot, with: .color(color), lineWidth: 1.7)
                }
            }
        }
        if !hasData {
            let any = lines.contains { series[$0]?.isEmpty == false }
            context.plotText(any ? "此区间暂无完结数据" : "等待完结数据", x: scale.left + scale.length / 2,
                             y: y(0.5) - 12, color: 0xaabbd0, size: font)
        }
        if let marker {
            let xx = scale.x(marker)
            context.plotRule(xx, top, xx, bottom, 0xa2b5d0, dash: [3, 3])
            let center = min(scale.right - 48, max(scale.left + 48, xx))
            let badge = CGRect(x: center - 48, y: top - 4, width: 96, height: 19)
            context.fill(Path(badge), with: .color(plotColor(0x294667)))
            context.plotText(plotStamp(marker), x: center, y: top + 6, color: 0xf2f7ff, size: font)
        }
    }

    private func curve(_ points: ArraySlice<DiagramPoint>, spacing: Double, short: Bool, hasData: inout Bool) -> Path {
        var path = Path()
        var previous: Date?
        var isolated: CGPoint?
        func markSingle(_ position: CGPoint) {
            path.move(to: CGPoint(x: position.x - 1, y: position.y))
            path.addLine(to: CGPoint(x: position.x + 1, y: position.y))
        }
        for point in points {
            let position = CGPoint(x: scale.x(point.end), y: y(short ? point.s5 : point.l5))
            if let previous, point.end.timeIntervalSince(previous) == spacing {
                path.addLine(to: position)
                isolated = nil
                if point.end >= scale.start && previous <= scale.end { hasData = true }
            } else {
                // A missing close breaks the line. Preserve lone observations as small marks.
                if let isolated { markSingle(isolated) }
                path.move(to: position)
                isolated = position
                if point.end >= scale.start && point.end <= scale.end { hasData = true }
            }
            previous = point.end
        }
        if let isolated { markSingle(isolated) }
        return path
    }
}

// Only the overlay animates. Keep the underlying grid, inspection cursor and
// gesture recognizers on the original time axis, even while playback is running.
private struct PlotTrace {
    static let duration = 3.4
    static let pulse = 0.85
    let trace: DiagramAlertTrace
    let path: DiagramTracePath
    let palette: PlotStyle

    func sample(at time: Date) -> DiagramPoint? {
        let points = path.points
        guard let oldest = points.last, let newest = points.first else { return nil }
        if time <= oldest.end { return oldest }
        if time >= newest.end { return newest }
        // Only the oldest segment can be shorter than one interval.
        let elapsed = newest.end.timeIntervalSince(time)
        let i = min(points.count - 2, Int(elapsed / Double(trace.minutes * 60)))
        let a = points[i], b = points[i + 1]
        let f = a.end.timeIntervalSince(time) / a.end.timeIntervalSince(b.end)
        return DiagramPoint(end: time, l5: a.l5 + f * (b.l5 - a.l5), s5: a.s5 + f * (b.s5 - a.s5))
    }
}

private struct TraceOverlay: View {
    let scale: PlotScale
    let marker: Date?
    let tracks: [PlotTrace]
    let replay: Int
    let showL5, showS5: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // The identity excludes /data's polling clock, cursor and view coordinates.
    private struct Playback: Equatable {
        let traces: [DiagramAlertTrace]
        let replay: Int
        let reduced: Bool
    }
    @State private var previous: Playback?
    @State private var starts: [Int: Date] = [:]
    var body: some View {
        let key = Playback(traces: tracks.map(\.trace), replay: replay, reduced: reduceMotion)
        let initial: TimeInterval = previous == nil && !reduceMotion ? 0 : .infinity
        GeometryReader { area in
            let chart = PlotDrawing(scale: scale, height: area.size.height, marker: marker)
            // Project once per layout/data update and reveal the paths with a moving clip.
            let paths = tracks.map { chart.traceCurves($0.path.points) }
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: starts.isEmpty)) { tick in
                Canvas { context, size in
                    guard size.height >= 60, scale.length > 40 else { return }
                    for (i, track) in tracks.enumerated() {
                        let start = starts[track.trace.minutes]
                        let elapsed = start.map { max(0, tick.date.timeIntervalSince($0)) } ?? initial
                        chart.paintTrace(&context, track: track, curves: paths[i], elapsed: elapsed,
                                         showL5: showL5, showS5: showS5, label: tracks.count == 1)
                    }
                }
            }
        }
        .task(id: key) {
            let now = Date()
            let manual = previous.map { $0.replay != replay } ?? false
            var playing: [Int: Date] = [:]
            if !reduceMotion || manual {
                for track in tracks where !track.path.points.isEmpty {
                    let trace = track.trace
                    if manual || previous?.traces.contains(trace) != true {
                        playing[trace.minutes] = now
                    } else {
                        playing[trace.minutes] = starts[trace.minutes]
                    }
                }
            }
            previous = key
            starts = playing
            guard !playing.isEmpty else { return }
            do { try await Task.sleep(for: .seconds(PlotTrace.duration + PlotTrace.pulse)) }
            catch { return }
            starts = [:] // Pause the display link and keep the final frame.
        }
    }
}

private struct TraceCurves {
    var long = Path()
    var short = Path()
}

private extension PlotDrawing {
    func traceCurves(_ points: [DiagramPoint]) -> TraceCurves {
        var curves = TraceCurves()
        for (i, p) in points.enumerated() {
            let x = scale.x(p.end)
            let l = CGPoint(x: x, y: y(p.l5)), s = CGPoint(x: x, y: y(p.s5))
            if i == 0 {
                curves.long.move(to: l)
                curves.short.move(to: s)
            } else {
                curves.long.addLine(to: l)
                curves.short.addLine(to: s)
            }
        }
        return curves
    }

    func paintTrace(_ context: inout GraphicsContext, track: PlotTrace, curves: TraceCurves,
                    elapsed: Double, showL5: Bool, showS5: Bool, label: Bool) {
        let trace = track.trace
        let span = trace.end.timeIntervalSince(trace.start)
        let progress = min(1, elapsed / PlotTrace.duration)
        let time = trace.end.addingTimeInterval(-span * progress)
        let front = track.sample(at: time)
        let stop = front?.end ?? trace.end
        guard stop <= scale.end else { return }
        let left = scale.x(stop), right = scale.x(trace.end)
        let moving = stop > (track.path.points.last?.end ?? trace.end)
        var layer = context
        let bounds = CGRect(x: scale.left - 1, y: top - 6, width: scale.length + 8, height: bottom - top + 12)
        layer.clip(to: Path(bounds))
        if label {
            let tone = trace.missing == nil ? 0x9cd4ff : 0xffce8b
            let band = CGRect(x: left, y: top, width: right - left, height: bottom - top)
            layer.fill(Path(band), with: .color(plotColor(tone).opacity(0.10)))
            layer.plotRule(right, top, right, bottom, tone, dash: [2, 4])
            if moving {
                let beam = CGRect(x: left, y: top, width: min(20, band.width), height: band.height)
                let glow = Gradient(colors: [plotColor(tone).opacity(0.32), .clear])
                layer.fill(Path(beam), with: .linearGradient(glow,
                    startPoint: CGPoint(x: left, y: top), endPoint: CGPoint(x: left + 20, y: top)))
                layer.plotRule(left, top, left, bottom, 0xeffaff)
            } else if front != nil {
                layer.plotRule(left, top, left, bottom, tone, dash: [4, 3])
            }
        }
        if let front {
            var ink = layer
            ink.clip(to: Path(CGRect(x: left, y: top - 3, width: right - left, height: bottom - top + 6)))
            for short in [false, true] where short ? showS5 : showL5 {
                let color = short ? track.palette.short : track.palette.long
                let style = StrokeStyle(lineWidth: label ? 2.6 : 2, lineCap: .round, lineJoin: .round,
                                        dash: short ? [5, 4] : [])
                ink.stroke(short ? curves.short : curves.long, with: .color(color), style: style)
                let yy = y(short ? front.s5 : front.l5)
                if moving {
                    layer.fill(traceDot(left, yy, 8), with: .color(color.opacity(0.28)))
                    layer.fill(traceDot(left, yy, 4), with: .color(color))
                    layer.stroke(traceDot(left, yy, 4), with: .color(.white), lineWidth: 1.3)
                } else if label {
                    layer.fill(traceDot(left, yy, 2.7), with: .color(DiagramStyle.panel))
                    layer.stroke(traceDot(left, yy, 2.7), with: .color(color), lineWidth: 1.6)
                }
            }
        }
        var firstHit: Date?
        if showL5 && showS5 {
            var lastX = CGFloat.infinity
            var rings = Path(), cores = Path()
            for hit in track.path.hits {
                if hit.end < stop || hit.end < scale.start { break }
                if hit.end > scale.end { continue }
                let x = scale.x(hit.end), yy = y(hit.l5)
                guard lastX - x >= 3 else { continue }
                lastX = x
                if firstHit == nil { firstHit = hit.end }
                let age = (elapsed - trace.end.timeIntervalSince(hit.end) / span * PlotTrace.duration) / PlotTrace.pulse
                if age >= 0 && age < 1 {
                    let wave = traceDot(x, yy, 7 + 18 * CGFloat(age))
                    layer.fill(wave, with: .color(plotColor(0xffad3e).opacity(0.2 * (1 - age))))
                    layer.stroke(wave, with: .color(plotColor(0xffb44f).opacity(1 - age)), lineWidth: 2.3)
                }
                rings.addPath(traceDot(x, yy, label ? 5.8 : 4.5))
                cores.addPath(traceDot(x, yy, 1.9))
            }
            layer.fill(rings, with: .color(plotColor(0x36220f)))
            layer.stroke(rings, with: .color(plotColor(0xffb454)), lineWidth: 2)
            layer.fill(cores, with: .color(plotColor(0xfff2c9)))
        }
        if label { traceBadge(&context, trace: trace, stop: stop, moving: moving, hit: firstHit) }
    }

    func traceDot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
    }

    func traceBadge(_ context: inout GraphicsContext, trace: DiagramAlertTrace,
                    stop: Date, moving: Bool, hit: Date?) {
        let dated = plotStamp(trace.start).prefix(5) != plotStamp(trace.end).prefix(5)
        func stamp(_ date: Date) -> String {
            let text = plotStamp(date)
            return dated ? text : String(text.suffix(5))
        }
        let text: String
        if let missing = trace.missing, !moving {
            text = (missing == trace.end ? "缺最新 " : "缺数据 ") + stamp(missing)
        } else if trace.inWindow != nil, !moving {
            text = trace.breakoutLabel + " · " + stamp(trace.end)
        } else if let hit {
            let prefix = dated ? String(plotStamp(hit).prefix(6)) : ""
            text = "交点 " + prefix + DiagramStyle.clock.string(from: hit)
        } else if moving {
            text = "← " + DiagramStyle.clock.string(from: stop)
        } else {
            text = stamp(trace.start) + " ← " + stamp(trace.end)
        }
        let amber = hit != nil || trace.missing != nil
        let caption = Text(verbatim: text).font(.system(size: 10, weight: .semibold, design: .monospaced))
            .foregroundColor(plotColor(amber ? 0xffd18a : 0xcfeaff))
        let resolved = context.resolve(caption)
        let width = min(scale.length, resolved.measure(in: CGSize(width: scale.length, height: 18)).width + 12)
        let x = min(scale.right - width, max(scale.left, scale.x(hit ?? stop) - width / 2))
        let overlaps = marker.map { abs(scale.x($0) - x - width / 2) < width / 2 + 60 } ?? false
        let box = CGRect(x: x, y: overlaps ? bottom - 16 : top - 5, width: width, height: 18)
        context.fill(Path(roundedRect: box, cornerRadius: 4), with: .color(plotColor(amber ? 0x422f19 : 0x193451)))
        context.draw(resolved, at: CGPoint(x: box.midX, y: box.midY))
    }
}

// The recognizer belongs to the readout, never to the whole chart row.
// Hide on release only so a short pull or a change of mind is harmless.
private struct PeriodHeaderSwipe: ViewModifier {
    let hide: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pull: CGFloat = 0
    @GestureState(resetTransaction: Transaction(animation: .easeOut(duration: 0.16)))
    private var legacyPull: CGFloat = 0
    #if targetEnvironment(simulator)
    @State private var revealedHint = false
    #endif
    private let threshold: CGFloat = 44

    private func distance(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
        -x > abs(y) * 1.5 ? -x : 0
    }

    func body(content: Content) -> some View {
        let amount = max(pull, legacyPull)
        // Follow the finger up to the threshold, then add resistance rather
        // than freezing the title in place on a longer swipe.
        let travel = min(amount, threshold) + 36 * (1 - exp(-max(0, amount - threshold) / 85))
        let header = content
            .offset(x: reduceMotion ? 0 : -travel)
            .overlay(alignment: .trailing) {
                if amount > 0 && !reduceMotion {
                    Image(systemName: "eye.slash.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(amount >= threshold ? DiagramStyle.background : DiagramStyle.blue)
                        .frame(width: 36, height: 28)
                        .background(amount >= threshold ? DiagramStyle.blue : DiagramStyle.selected,
                                    in: RoundedRectangle(cornerRadius: 8))
                        .scaleEffect(min(1, 0.6 + 0.4 * amount / threshold))
                        .opacity(min(1, Double(amount / threshold)))
                        .accessibilityHidden(true).allowsHitTesting(false)
                        #if targetEnvironment(simulator)
                        .onAppear { revealedHint = true }
                        #endif
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .accessibilityElement(children: .contain)
            #if targetEnvironment(simulator)
            .accessibilityValue(revealedHint ? "swipe-hint-shown" : "")
            #endif
        if #available(iOS 18.0, *) {
            header.gesture(HeaderPan { pan in
                let delta = pan.translation(in: nil)
                let length = distance(delta.x, delta.y)
                switch pan.state {
                case .began, .changed:
                    pull = length
                default:
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { pull = 0 }
                    if pan.state == .ended && length >= threshold { hide() }
                }
            })
        } else {
            header.simultaneousGesture(DragGesture(minimumDistance: 18, coordinateSpace: .global)
                .updating($legacyPull) { value, state, _ in
                    state = distance(value.translation.width, value.translation.height)
                }
                .onEnded { value in
                    if distance(value.translation.width, value.translation.height) >= threshold { hide() }
                })
        }
    }
}

// Let vertical scrolls, taps on the focus button and two-finger zoom start
// normally. iOS 18+ can reject the pan before it takes over the ScrollView.
@available(iOS 18.0, *)
private struct HeaderPan: UIGestureRecognizerRepresentable {
    let update: (UIPanGestureRecognizer) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        update(recognizer)
    }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: nil)
            return -velocity.x > abs(velocity.y) * 1.5
        }
    }
}

// Reject vertical pans before recognition so the enclosing ScrollView owns them.
private struct PlotGestures: UIViewRepresentable {
    let tap: (CGFloat) -> Void
    let drag: (CGFloat, CGFloat) -> Void
    let finish: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let surface = UIView()
        let coordinator = context.coordinator
        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.moved(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = coordinator
        surface.addGestureRecognizer(pan)
        surface.addGestureRecognizer(UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped(_:))))
        return surface
    }

    func updateUIView(_ view: UIView, context: Context) { context.coordinator.owner = self }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var owner: PlotGestures
        init(_ owner: PlotGestures) { self.owner = owner }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y)
        }

        @objc func tapped(_ gesture: UITapGestureRecognizer) { owner.tap(gesture.location(in: gesture.view).x) }

        @objc func moved(_ pan: UIPanGestureRecognizer) {
            switch pan.state {
            case .began, .changed:
                owner.drag(pan.location(in: pan.view).x, pan.translation(in: pan.view).x)
                pan.setTranslation(.zero, in: pan.view)
            case .ended, .cancelled, .failed: owner.finish()
            default: break
            }
        }
    }
}
