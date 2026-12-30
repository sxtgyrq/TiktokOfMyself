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
    let footer: DiagramFooter

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var preview: Date?

    private var inspect: Date? { cursor ?? (locked ? nil : preview) }

    var body: some View {
        GeometryReader { geo in
            let wide = verticalSizeClass == .compact && geo.size.width >= 480
            let scale = PlotScale(start: start, end: end, width: geo.size.width, wide: wide, split: split)
            let hasAxis = !periods.isEmpty || locked
            let axisHeight: CGFloat = wide ? 34 : 40
            let room = max(0, geo.size.height - (hasAxis ? axisHeight : 0))
            VStack(spacing: 0) {
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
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
                }
                .id(split ? periods : periods.map { -$0 })
                if hasAxis { axis(scale).frame(height: axisHeight) }
            }
        }
        .background(DiagramStyle.panel)
        .onChange(of: [start, end]) { _, _ in
            if !locked, let cursor, cursor < start || cursor > end { self.cursor = nil }
        }
        .onChange(of: locked) { _, _ in preview = nil }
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
            ForEach(periods, id: \.self) { minutes in
                Group {
                    if scale.wide {
                        HStack(spacing: 4) {
                            readout(minutes, scale).frame(width: 115)
                            plot([minutes], scale).frame(height: height)
                        }
                    } else {
                        VStack(spacing: 0) {
                            readout(minutes, scale)
                            plot([minutes], scale).frame(height: height)
                        }
                    }
                }
                .padding(.horizontal, scale.wide ? 9 : 10)
                .background((periods.firstIndex(of: minutes) ?? 0).isMultiple(of: 2)
                            ? DiagramStyle.panel : plotColor(0x101722))
                .overlay(alignment: .bottom) { plotDivider }
            }
        }
    }

    @ViewBuilder private func mergedChart(_ scale: PlotScale, room: CGFloat) -> some View {
        // The list can be reversed without changing which curves paint on top.
        let combined = plot(periods.sorted(), scale)
        let list = VStack(spacing: 0) {
            ForEach(periods, id: \.self) { minutes in
                readout(minutes, scale)
                    .padding(.horizontal, scale.wide ? 8 : 10)
                    .overlay(alignment: .top) { plotDivider }
            }
        }.background(plotColor(0x101722))
        if scale.wide {
            HStack(alignment: .top, spacing: 0) {
                combined.frame(height: max(140, room, CGFloat(periods.count) * 60)).padding(.horizontal, 8)
                list.frame(width: 136)
            }
        } else {
            combined.frame(height: min(580, max(175, room * 0.78))).padding(.horizontal, 5)
            list
        }
    }

    private var plotDivider: some View { Rectangle().fill(DiagramStyle.border).frame(height: 1) }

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
        return Canvas { context, size in
            let chart = PlotDrawing(scale: scale, height: size.height, marker: marker)
            chart.paint(&context, series: series, lines: lines, showL5: showL5, showS5: showS5)
        }
        .overlay {
            if !locked {
                PlotGestures(tap: { x in
                    let time = scale.minute(at: x)
                    cursor = time == cursor ? nil : time
                }, drag: { x, delta in
                    if zoom > 1 {
                        cursor = nil
                        pan(-Double(delta / scale.length) * scale.duration)
                    } else if cursor == nil {
                        preview = scale.minute(at: x)
                    }
                }, finish: { preview = nil })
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

private func plotColor(_ rgb: Int) -> Color {
    Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
}

private func plotStamp(_ time: Date, stacked: Bool = false) -> String {
    let stamp = DiagramStyle.date.string(from: time)
    return stacked ? stamp.replacingOccurrences(of: " ", with: "\n") : stamp
}

private struct PlotStyle {
    static let colors: [Int: (Int, Int)] = [
        2: (0x29aaa7, 0xdf5978), 3: (0x48bfdc, 0xf47c64), 4: (0x6bd5a0, 0xf18ccc),
        5: (0x4ee1b1, 0xff92a7), 6: (0x77c885, 0xe787c7), 10: (0x67dcf5, 0xff9864),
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
        let colors = multiple ? Self.colors[minutes] : nil
        long = colors.map { plotColor($0.0) } ?? DiagramStyle.long
        short = colors.map { plotColor($0.1) } ?? DiagramStyle.short
        let base = DiagramPeriods.base
        let index = base.prefix { $0 < minutes }.count
        weight = Double(index) / Double(base.contains(minutes) ? base.count - 1 : base.count)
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

    func paint(_ context: inout GraphicsContext, series: [Int: [DiagramPoint]], lines: [Int],
               showL5: Bool, showS5: Bool) {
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
