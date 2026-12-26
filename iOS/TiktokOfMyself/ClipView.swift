import AVFoundation
import Combine
import SwiftUI

private final class PlayerSurface: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var display: AVPlayerLayer { layer as! AVPlayerLayer }
}

private struct Movie: UIViewRepresentable {
    let player: AVPlayer
    let fill: Bool
    func makeUIView(context: Context) -> PlayerSurface { PlayerSurface() }
    func updateUIView(_ view: PlayerSurface, context: Context) {
        view.display.player = player
        view.display.videoGravity = fill ? .resizeAspectFill : .resizeAspect
    }
}

struct ClipView: View {
    @ObservedObject var feed: Feed
    let video: Video
    let active: Bool
    @Binding var muted: Bool
    @Binding var crop: Bool
    let bottom: CGFloat

    @State private var player = AVPlayer()
    @State private var paused = false
    @State private var failed = false
    @State private var audioUnavailable = false
    @State private var scrubbing = false
    @State private var burst = false
    @State private var confirmLastHide = false
    @State private var cursor = 0.0
    @State private var duration = 0.0
    @State private var watched = 0.0
    @State private var previous = 0.0
    private let timer = Timer.publish(every: 0.24, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            Movie(player: player, fill: crop)
            LinearGradient(stops: [
                .init(color: .clear, location: 0.55), .init(color: .black.opacity(0.75), location: 1)
            ], startPoint: .top, endPoint: .bottom)
            Rectangle().fill(.clear).contentShape(Rectangle())
                .onTapGesture(count: 2) { favorite() }
                .onTapGesture {
                    paused.toggle()
                    if paused { player.pause() } else { play() }
                }
            if failed {
                VStack(spacing: 12) {
                    Text("无法播放，请检查连接或视频编码").font(.subheadline)
                    Button("重试") { load() }.buttonStyle(.bordered)
                }
            } else if burst {
                Image(systemName: "heart.fill").font(.system(size: 82)).foregroundStyle(Color.mintAccent)
                    .transition(.scale.combined(with: .opacity)).allowsHitTesting(false)
            } else if paused {
                Image(systemName: "play.fill").font(.system(size: 44)).opacity(0.8).allowsHitTesting(false)
            } else if duration == 0 {
                ProgressView().allowsHitTesting(false)
            }
            VStack(spacing: 7) {
                Spacer()
                if audioUnavailable && !muted && !failed && !paused {
                    Button("声音暂不可用，点此重试") { updateSound() }
                        .font(.footnote).padding(10).background(.ultraThinMaterial, in: Capsule())
                }
                HStack(alignment: .bottom, spacing: 12) {
                    metadata
                    Spacer(minLength: 0)
                    controls
                }.padding(.horizontal, 6)
                if duration > 0 {
                    Slider(value: $cursor, in: 0...max(duration, cursor, 0.01)) { editing in
                        scrubbing = editing
                        if editing { player.pause() }
                        else {
                            previous = cursor
                            player.seek(to: CMTime(seconds: cursor, preferredTimescale: 600),
                                        toleranceBefore: .zero, toleranceAfter: .zero)
                            play()
                        }
                    }.controlSize(.mini).accessibilityLabel("播放进度")
                }
            }
            .padding(.horizontal, 16).padding(.bottom, max(14, bottom))
            .foregroundStyle(.white).shadow(color: .black.opacity(0.42), radius: 5)
        }
        .onChange(of: active, initial: true) { _, on in
            if on {
                if player.currentItem == nil { load() }
                else { play() }
            } else { stop() }
        }
        .onChange(of: muted) { _, _ in updateSound() }
        .onDisappear { stop(); player.replaceCurrentItem(with: nil) }
        .onReceive(timer) { _ in updateTime() }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { event in
            guard active, let item = event.object as? AVPlayerItem, item === player.currentItem else { return }
            watched += min(0.5, max(0, duration - previous))
            previous = 0
            player.seek(to: .zero)
            if !paused { player.play() }
        }
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "folder")
                Text(video.folder.isEmpty ? "我的视频" : video.folder).lineLimit(1).truncationMode(.middle)
            }.font(.footnote.weight(.medium)).foregroundStyle(Color.mintAccent)
            Text(video.title).font(.title3.bold()).lineLimit(2)
            Text("\(video.reason)   ·   \(time(cursor)) / \(time(duration))")
                .font(.caption.monospacedDigit()).opacity(0.82)
        }
    }

    private var controls: some View {
        VStack(spacing: 14) {
            if !video.hidden {
                icon(video.liked ? "heart.fill" : "heart", video.liked ? "已收藏" : "收藏") {
                    Task { await feed.change(video, like: !video.liked) }
                }.foregroundStyle(video.liked ? Color.mintAccent : .white)
            }
            icon(muted ? "speaker.slash.fill" : "speaker.wave.2.fill", muted ? "打开声音" : "静音") {
                muted.toggle()
            }
            icon(crop ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                 crop ? "适应" : "铺满") { crop.toggle() }
            Button {
                if !video.hidden && feed.stats?.visibleCount == 1 { confirmLastHide = true }
                else { toggleHidden() }
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: video.hidden ? "eye" : "eye.slash").font(.title2)
                    Text(video.hidden ? "恢复" : "隐藏").font(.caption.bold())
                }.frame(minWidth: 44, minHeight: 44)
            }
            .disabled(feed.saving)
            .confirmationDialog("隐藏最后一个可见视频？", isPresented: $confirmLastHide,
                                titleVisibility: .visible) {
                Button("隐藏", role: .destructive) { toggleHidden() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("「推荐」和「最新」里将没有视频。你可以随时从「已隐藏」恢复。")
            }
        }
    }

    private func toggleHidden() {
        Task { await feed.change(video, hide: true) }
    }

    private func icon(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 25, weight: .medium)).frame(width: 44, height: 44)
        }.accessibilityLabel(title)
    }

    private func favorite() {
        guard !video.hidden else { return }
        withAnimation(.spring(duration: 0.22)) { burst = true }
        Task {
            if !video.liked { await feed.change(video) }
            try? await Task.sleep(for: .milliseconds(440))
            withAnimation { burst = false }
        }
    }

    private func load() {
        failed = false
        paused = false
        previous = 0
        cursor = 0
        duration = 0
        player.replaceCurrentItem(with: AVPlayerItem(url: feed.api.stream(video)))
        play()
    }

    private func play() {
        guard active, !paused, !scrubbing else { return }
        updateSound()
        player.play()
    }

    private func updateSound() {
        // Only the foreground clip may activate the shared iOS audio session.
        guard active, !paused, !scrubbing, !muted else {
            player.isMuted = true
            audioUnavailable = false
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            if session.category != .playback || session.mode != .moviePlayback {
                try session.setCategory(.playback, mode: .moviePlayback)
            }
            try session.setActive(true)
            player.isMuted = false
            audioUnavailable = false
        } catch {
            // Keep the picture running during audio interruptions without changing the user's mute choice.
            player.isMuted = true
            audioUnavailable = true
        }
    }

    private func updateTime() {
        guard active, !scrubbing, let item = player.currentItem else { return }
        if item.status == .failed { failed = true; return }
        let seconds = item.duration.seconds
        let current = player.currentTime().seconds
        guard seconds.isFinite, seconds > 0, current.isFinite else { return }
        duration = seconds
        cursor = max(0, current)
        let advanced = current - previous
        if advanced > 0 && advanced < 0.75 { watched += advanced }
        previous = current
    }

    private func stop() {
        player.pause()
        guard watched > 0, duration > 0, !video.hidden else { return }
        let event = Event(id: video.id, kind: "watch", watched: watched, duration: duration)
        watched = 0
        Task { try? await feed.api.record(event) }
    }

    private func time(_ value: Double) -> String {
        String(format: "%d:%02d", Int(value) / 60, Int(value) % 60)
    }
}
