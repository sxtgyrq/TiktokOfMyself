import SwiftUI
import AVFoundation

// One presentation per visit. The diagram can restore its state and fetch data
// behind the cover, but the gesture that dismisses it belongs only to the cover.
struct MarketEntry: View {
    let api: DiagramAPI
    let close: () -> Void
    #if targetEnvironment(simulator)
    // Keep the existing plot-only tests independent of the audio fixture.
    @State private var outcome: IntroOutcome? = ProcessInfo.processInfo.arguments.contains("--test-btc-diagram")
        ? .skipped : nil
    @State private var shownCues = ""
    #else
    @State private var outcome: IntroOutcome?
    #endif

    var body: some View {
        ZStack {
            DiagramView(api: api, close: close)
                #if targetEnvironment(simulator)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(outcome == nil ? "loadingChart" : "marketChart")
                .accessibilityValue(outcome == .completed ? "completed" + shownCues : outcome?.rawValue ?? "")
                #endif
                .allowsHitTesting(outcome != nil)
                .accessibilityHidden(outcome == nil)
            if outcome == nil {
                #if targetEnvironment(simulator)
                // Observe the rendered timeline here. Polling a short-lived label
                // through XCTest can miss it when a screenshot takes seconds.
                MarketIntro(next: { outcome = $0 }, reportCue: { cue in
                    if cue > 0 && !shownCues.hasSuffix("-\(cue)") { shownCues += "-\(cue)" }
                })
                #else
                MarketIntro { outcome = $0 }
                #endif
            }
        }
    }
}

private enum IntroOutcome: String { case completed, skipped, failed }

@MainActor
private final class IntroAudio: NSObject, ObservableObject, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    private var ownsSession = false
    private var finished = false
    private var onEnd: ((IntroOutcome) -> Void)?

    var time: TimeInterval { player?.currentTime ?? 0 }
    var duration: TimeInterval { player?.duration ?? 0 }

    func start(_ completion: @escaping (IntroOutcome) -> Void) async {
        guard !finished, !Task.isCancelled else { return }
        onEnd = completion
        do {
            if player == nil {
                guard let url = Bundle.main.url(forResource: "MarketIntro", withExtension: "m4a") else {
                    finish(.failed)
                    return
                }
                player = try AVAudioPlayer(contentsOf: url)
                player?.delegate = self
            }
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            ownsSession = true
            guard let player, player.duration > 0, player.play() else {
                finish(.failed)
                return
            }
            // Normally the audio delegate advances the screen. Never strand the
            // user on the cover if an interruption leaves the decoder stalled.
            let remaining = max(0, player.duration - player.currentTime)
            try await Task.sleep(for: .seconds(remaining + 1.5))
            if !Task.isCancelled { finish(.failed) }
        } catch is CancellationError {
            // A scene change pauses playback. The next task resumes the same file.
        } catch {
            finish(.failed)
        }
    }

    func pause() {
        player?.pause()
        releaseSession()
    }

    private func releaseSession() {
        guard ownsSession else { return }
        ownsSession = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func finish(_ result: IntroOutcome?, fallback: ((IntroOutcome) -> Void)? = nil) {
        guard !finished else { return }
        finished = true
        player?.delegate = nil
        player?.stop()
        player = nil
        releaseSession()
        let completion = onEnd ?? fallback
        onEnd = nil
        if let result { completion?(result) }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in self?.finish(flag ? .completed : .failed) }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor [weak self] in self?.finish(.failed) }
    }
}

private struct MarketIntro: View {
    let next: (IntroOutcome) -> Void
    #if targetEnvironment(simulator)
    let reportCue: (Int) -> Void
    #endif
    @StateObject private var audio = IntroAudio()
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func skip() { audio.finish(.skipped, fallback: next) }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: phase != .active)) { _ in
            let clock = IntroClock(time: audio.time, duration: audio.duration, reduced: reduceMotion)
            IntroFrame(clock: clock)
                #if targetEnvironment(simulator)
                .onChange(of: clock.cue, initial: true) { _, cue in reportCue(cue) }
                #endif
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("跳过开场，进入实时行情")
                .accessibilityIdentifier("marketIntro")
                .accessibilityValue(String(clock.cue))
                .accessibilityAction { skip() }
        }
        .overlay {
            // One touch-down path for a tap and a drag in any direction, even
            // in the margins. Removing this view also removes the recognizer.
            Color.clear.ignoresSafeArea()
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { _ in skip() })
                .accessibilityHidden(true)
        }
        .task(id: phase) {
            if phase == .active { await audio.start(next) }
            else { audio.pause() }
        }
        .onDisappear { audio.finish(nil) }
    }
}

// Cue boundaries are measured from the original recording, including its
// initial silence. All effects use the decoder clock, not a second timer.
private struct IntroClock {
    let time: Double
    let duration: Double
    let reduced: Bool

    static let starts = [1.60, 5.10, 6.98]
    var cue: Int { Self.starts.filter { time >= $0 }.count }
    var progress: Double { duration > 0 ? min(1, time / duration) : 0 }
    func ramp(_ start: Double, _ length: Double) -> Double {
        let x = min(1, max(0, (time - start) / length))
        return x * x * (3 - 2 * x)
    }
}

private struct IntroFrame: View {
    let clock: IntroClock

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            let wide = w > h
            let diameter = wide ? min(w * 0.43, h * 0.84) : min(w * 0.93, h * 0.53)
            let textWidth = wide ? w * 0.48 : w * 0.90
            let scale = min(1.15, textWidth / 350, h / (wide ? 310 : 590))
            ZStack {
                Sky(clock: clock)
                    .frame(width: diameter, height: diameter)
                    .position(x: w * (wide ? 0.23 : 0.5), y: h * (wide ? 0.46 : 0.34))

                VStack(spacing: 11 * scale) {
                    caption(0, "鸡蛋不能放同一个篮子", 29 * scale, .white)
                    caption(1, "相信数据", 46 * scale, .mintAccent)
                    caption(2, "去他妈的消息面", 33 * scale, Color(red: 1, green: 0.83, blue: 0.56))
                }
                .frame(width: textWidth)
                .position(x: w * (wide ? 0.73 : 0.5), y: h * (wide ? 0.45 : 0.69))

                VStack(spacing: wide ? 6 : 14) {
                    HStack(spacing: 9) {
                        Image("Mark").resizable().frame(width: 24, height: 24).clipShape(.rect(cornerRadius: 7))
                        Text("BTC / USDT")
                            .font(.system(size: 13, weight: .semibold, design: .rounded)).tracking(1.6)
                    }
                    .foregroundStyle(.white.opacity(0.88))
                    Spacer()
                    waveform
                        .frame(width: min(w * 0.65, 270), height: wide ? 17 : 26)
                    Text("轻触或滑动跳过")
                        .font(.system(size: 13, weight: .medium)).tracking(2)
                        .foregroundStyle(.white.opacity(0.67))
                }
                .padding(.vertical, wide ? 8 : 16)
                .frame(width: w, height: h)
            }
            .frame(width: w, height: h)
        }
        .background {
            LinearGradient(colors: [Color(red: 0.025, green: 0.07, blue: 0.13),
                                    Color(red: 0.035, green: 0.10, blue: 0.16), DiagramStyle.background],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        }
    }

    private func caption(_ index: Int, _ text: String, _ size: CGFloat, _ color: Color) -> some View {
        let fade = clock.ramp(IntroClock.starts[index] - 0.12, 0.32)
        let previous = index + 1 < IntroClock.starts.count
            ? clock.ramp(IntroClock.starts[index + 1] - 0.12, 0.5) : 0
        return Text(text)
            .font(.system(size: size, weight: .bold, design: .rounded))
            .tracking(size * 0.045)
            .lineLimit(1).minimumScaleFactor(0.74)
            .foregroundStyle(color)
            .shadow(color: color.opacity(0.21), radius: 14)
            .opacity(fade * (1 - previous * 0.32))
            .offset(y: clock.reduced ? 0 : (1 - fade) * 15)
    }

    // Peak levels of the bundled voice clip, in 120 ms windows.
    private static let levels: [Double] = [
        0,0,5,0,18,8,5,0,0,0,0,0,0,65,99,99,99,95,93,88,83,80,93,93,93,50,
        78,80,80,90,75,70,80,78,23,0,0,0,0,0,0,0,58,99,98,99,99,98,98,90,88,30,
        0,0,0,0,0,0,75,99,90,99,95,93,93,83,80,83,78,23,0,0,0,0,0,0,0,0
    ]

    private var waveform: some View {
        Canvas { ctx, size in
            let step = size.width / CGFloat(Self.levels.count)
            for (i, level) in Self.levels.enumerated() {
                let x = (CGFloat(i) + 0.5) * step
                let height = max(2, level * size.height / 105)
                let rect = CGRect(x: x - step * 0.28, y: (size.height - height) / 2,
                                  width: step * 0.56, height: height)
                let played = x <= clock.progress * size.width
                ctx.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(played ? .mintAccent : .white.opacity(0.25)))
            }
        }
    }
}

// A small, square coordinate system keeps the geometry identical on rotation.
// The muted red path breaks into sparks; the mint path is left in focus.
private struct Sky: View {
    let clock: IntroClock
    private let mint = Color.mintAccent
    private let gold = Color(red: 1, green: 0.77, blue: 0.41)
    private let ice = Color(red: 0.39, green: 0.76, blue: 1.0)
    private var motion: Double { clock.reduced ? 0 : clock.time }

    var body: some View {
        Canvas { context, size in
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.scaleBy(x: size.width / 360, y: size.height / 360)
            glow(&context, .zero, radius: 180, tint: mint.opacity(0.17))
            glow(&context, CGPoint(x: -44, y: -36), radius: 136, tint: ice.opacity(0.13))
            for i in 0..<88 {
                let n = Double(i)
                let angle = n * 2.4 + motion * (0.018 + n.truncatingRemainder(dividingBy: 3) * 0.005)
                let radius = 32 + (n * 91.7).truncatingRemainder(dividingBy: 146)
                let p = CGPoint(x: cos(angle) * radius, y: sin(angle) * radius)
                let alpha = 0.24 + 0.20 * sin(n + motion * 2)
                context.fill(circle(p, 0.55 + n.truncatingRemainder(dividingBy: 4) / 4), with: .color(.white.opacity(alpha)))
            }
            let change = clock.ramp(4.10, 0.94)
            if change < 1 {
                var orbits = context
                orbits.opacity = 1 - change
                constellation(&orbits, change: change)
            }
            if change > 0 {
                var graph = context
                graph.opacity = change
                paths(&graph)
            }
        }
    }

    private func circle(_ p: CGPoint, _ radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: p.x - radius, y: p.y - radius, width: 2 * radius, height: 2 * radius))
    }

    private func glow(_ ctx: inout GraphicsContext, _ point: CGPoint, radius: CGFloat, tint: Color) {
        ctx.fill(circle(point, radius), with: .radialGradient(
            Gradient(colors: [tint, tint.opacity(0.32), tint.opacity(0)]),
            center: point, startRadius: 0, endRadius: radius))
    }

    private func constellation(_ ctx: inout GraphicsContext, change: Double) {
        let spread = clock.reduced ? 1 : (0.24 + 0.76 * clock.ramp(0.25, 1.85)) * (1 - change * 0.88)
        for (i, tint) in [gold, ice, mint].enumerated() {
            let angle = Double(i) * .pi / 3 + 0.14 * motion
            let start = motion * 1.05 + Double(i) * 2.094
            func point(_ a: Double) -> CGPoint {
                let x = cos(a) * 151 * spread
                let y = sin(a) * 64 * spread
                return CGPoint(x: x * cos(angle) - y * sin(angle), y: x * sin(angle) + y * cos(angle))
            }
            var ring = Path()
            var trail = Path()
            ring.move(to: point(start))
            trail.move(to: point(start))
            for j in 1...108 {
                let p = point(start - Double(j) * 2 * .pi / 108)
                ring.addLine(to: p)
                if j < 27 { trail.addLine(to: p) }
            }
            let p = point(start)
            ctx.stroke(ring, with: .color(tint.opacity(0.38)), lineWidth: 1)
            ctx.stroke(trail, with: .linearGradient(Gradient(colors: [tint, tint.opacity(0)]),
                        startPoint: p, endPoint: point(start - .pi / 2)), lineWidth: 2.4)
            glow(&ctx, p, radius: 42, tint: tint.opacity(0.56))
            let highlight = CGPoint(x: p.x - 4, y: p.y - 5)
            ctx.fill(circle(p, 11), with: .radialGradient(
                Gradient(colors: [.white, tint, tint.opacity(0.35)]), center: highlight, startRadius: 0, endRadius: 17))
        }
        glow(&ctx, .zero, radius: 58, tint: mint.opacity(0.42))
        ctx.stroke(circle(.zero, 30), with: .color(mint.opacity(0.48)), lineWidth: 1)
        ctx.fill(circle(.zero, 5.5), with: .color(.white))
        let pulse = clock.reduced ? 0 : (motion / 2).truncatingRemainder(dividingBy: 1)
        ctx.stroke(circle(.zero, 30 + 118 * pulse), with: .color(mint.opacity((1 - pulse) * 0.22)), lineWidth: 1)
    }

    private func paths(_ ctx: inout GraphicsContext) {
        var grid = Path()
        for n in -3...3 {
            let x = CGFloat(n * 44)
            grid.move(to: CGPoint(x: x, y: -95))
            grid.addLine(to: CGPoint(x: x, y: 95))
            if abs(n) <= 2 {
                grid.move(to: CGPoint(x: -160, y: x))
                grid.addLine(to: CGPoint(x: 160, y: x))
            }
        }
        ctx.stroke(grid, with: .color(ice.opacity(0.17)), lineWidth: 0.7)
        let rise = clock.reduced ? 1 : clock.ramp(4.27, 1.60)
        let scatter = clock.ramp(6.92, 1.30)
        let noise: [Double] = [-48,-16,-40,8,-14,24,4,52,12,30,15,51,29,67,40,58]
        let signal: [Double] = [52,36,56,15,20,-6,14,-46,-15,-26,-3,-23,-50,-37,-66,-84]
        if scatter < 1 {
            let red = DiagramStyle.short
            curve(&ctx, values: noise, progress: rise, tint: red.opacity(1 - scatter), dashed: true)
            if scatter > 0 && !clock.reduced {
                for i in 0..<75 {
                    let x = Double(i) / 5
                    let j = Int(x)
                    let y = noise[j] + (noise[j + 1] - noise[j]) * (x - Double(j))
                    let a = Double(i) * 2.4
                    let p = CGPoint(x: x * 20 - 150 + cos(a) * scatter * 44,
                                    y: y + scatter * (sin(a) * 54 + 65))
                    ctx.fill(circle(p, 2.1 - scatter), with: .color(red.opacity(1 - scatter)))
                }
            }
        }
        curve(&ctx, values: signal, progress: rise, tint: mint, dashed: false)
    }

    private func curve(_ ctx: inout GraphicsContext, values: [Double], progress: Double,
                       tint: Color, dashed: Bool) {
        let end = progress * Double(values.count - 1)
        var line = Path()
        var tip = CGPoint(x: -150, y: values[0])
        line.move(to: tip)
        for i in 1..<values.count where Double(i - 1) < end {
            let f = min(1, end - Double(i - 1))
            let y = values[i - 1] + (values[i] - values[i - 1]) * f
            tip = CGPoint(x: (Double(i - 1) + f) * 20 - 150, y: y)
            line.addLine(to: tip)
        }
        if !dashed {
            var area = line
            area.addLine(to: CGPoint(x: tip.x, y: 95))
            area.addLine(to: CGPoint(x: -150, y: 95))
            area.closeSubpath()
            ctx.fill(area, with: .linearGradient(Gradient(colors: [tint.opacity(0.29), tint.opacity(0)]),
                                               startPoint: CGPoint(x: 0, y: -90), endPoint: CGPoint(x: 0, y: 95)))
            ctx.stroke(line, with: .color(tint.opacity(0.10)), style: StrokeStyle(lineWidth: 9, lineJoin: .round))
        }
        ctx.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: dashed ? 2 : 2.7,
                   lineCap: .round, lineJoin: .round, dash: dashed ? [6, 6] : []))
        glow(&ctx, tip, radius: 28 + 6 * sin(motion * 5), tint: tint.opacity(0.55))
        ctx.fill(circle(tip, 5), with: .color(tint))
    }
}
