import SwiftUI

struct FeedView: View {
    @ObservedObject var feed: Feed
    let disconnect: () -> Void
    @Environment(\.scenePhase) private var phase
    @State private var options = false
    @State private var search = ""
    @State private var muted = false
    @State private var crop = false

    var body: some View {
        GeometryReader { geo in
            let height = geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom
            ZStack(alignment: .top) {
                Color.black
                if feed.entries.isEmpty {
                    empty
                } else {
                    ScrollView(.vertical) {
                        LazyVStack(spacing: 0) {
                            ForEach(feed.entries) { entry in
                                ClipView(feed: feed, video: entry.video,
                                         active: feed.position == entry.id && phase == .active && !options,
                                         muted: $muted, crop: $crop, bottom: geo.safeAreaInsets.bottom)
                                    .frame(width: geo.size.width, height: height)
                                    .clipped().id(entry.id)
                            }
                        }.scrollTargetLayout()
                    }
                    .scrollIndicators(.hidden)
                    .scrollTargetBehavior(.paging)
                    .scrollPosition(id: $feed.position)
                    .onChange(of: feed.position) { _, id in feed.reached(id) }
                    if let error = feed.error {
                        Button(error + "  重试") { Task { await feed.more() } }
                            .font(.caption).padding(10).background(.ultraThinMaterial, in: Capsule())
                            .padding(.top, geo.safeAreaInsets.top + 62)
                    }
                }
                header.padding(.top, geo.safeAreaInsets.top + 6)
                    .background(LinearGradient(colors: [.black.opacity(0.62), .clear],
                                               startPoint: .top, endPoint: .bottom))
            }
            .frame(width: geo.size.width, height: height)
            .ignoresSafeArea()
        }
        .background(.black)
        .task { if feed.entries.isEmpty { await feed.reset(.mix) } }
        .sheet(isPresented: $options) { settings.presentationDetents([.medium, .large]) }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Button { presentOptions() } label: {
                Image("Mark").resizable().frame(width: 32, height: 32).clipShape(.rect(cornerRadius: 10))
            }.accessibilityLabel("视频库").frame(width: 46)
            Spacer()
            if !feed.query.isEmpty || feed.mode == .hidden {
                Button {
                    Task { await feed.reset(.mix) }
                } label: {
                    Label(feed.query.isEmpty ? feed.mode.title : feed.query, systemImage: "xmark.circle.fill")
                        .lineLimit(1)
                }
            } else {
                ForEach([Category.mix, .latest, .liked], id: \.self) { mode in
                    let on = mode == feed.mode
                    Button {
                        Task { await feed.reset(mode) }
                    } label: {
                        Text(mode.title).font(.headline).foregroundStyle(.white.opacity(on ? 1 : 0.65))
                            .frame(width: 62, height: 44)
                            .overlay(alignment: .bottom) {
                                if on { Capsule().fill(Color.mintAccent).frame(width: 21, height: 3) }
                            }
                    }
                }
            }
            Spacer()
            Button { presentOptions() } label: {
                Image(systemName: "magnifyingglass").font(.title3.bold()).frame(width: 46, height: 44)
            }.accessibilityLabel("搜索")
        }
        .padding(.horizontal, 12).padding(.bottom, 12).foregroundStyle(.white).shadow(radius: 3)
    }

    private func presentOptions() {
        search = feed.query
        options = true
    }

    private var empty: some View {
        VStack(spacing: 16) {
            if feed.loading {
                ProgressView()
            } else {
                Image(systemName: feed.allHiddenCount != nil ? "eye.slash" : "film.stack")
                    .font(.largeTitle).foregroundStyle(Color.mintAccent)
                if let error = feed.error {
                    Text(error).font(.headline)
                    Button("重新扫码", action: disconnect)
                } else if let count = feed.allHiddenCount {
                    Text("视频库里的 \(count) 个视频都已隐藏").font(.headline)
                    Text("原文件还在电脑上。打开已隐藏列表，点视频右侧的「恢复」即可重新显示。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button("查看已隐藏") { apply(.hidden) }
                        .buttonStyle(.borderedProminent).foregroundStyle(Color.ink)
                } else if !feed.query.isEmpty {
                    Text("没有找到匹配的视频").font(.headline)
                } else if feed.mode == .liked {
                    Text("双击视频添加收藏").font(.headline)
                } else if feed.mode == .hidden {
                    Text("没有隐藏的视频").font(.headline)
                    Button("返回推荐") { apply(.mix) }
                } else {
                    Text("没有可播放的视频").font(.headline)
                    if feed.stats?.libraryCount == 0 {
                        Text("将 MP4、MOV 或 M4V 放入电脑所选文件夹，\n刷新电脑端后在这里重试。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Button("重新加载") { Task { await feed.reset(feed.mode, search: feed.query) } }
            }
        }.multilineTextAlignment(.center).padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var settings: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("搜索文件名或文件夹", text: $search)
                            .submitLabel(.search).onSubmit { apply(.mix, search) }
                        Button("搜索") { apply(.mix, search) }
                    }
                }
                Section {
                    Button("可见视频  \(feed.stats?.visibleCount ?? 0)") { apply(.latest) }
                    Button("已隐藏  \(feed.stats?.hiddenCount ?? 0)") { apply(.hidden) }
                    Button("刷新推荐") { apply(.mix) }
                } footer: {
                    Text("根据收藏、完播、重播和划走记录调整推荐。隐藏不会删除原文件。")
                }
                Section {
                    Button("断开连接", role: .destructive) { options = false; disconnect() }
                } footer: { Text(feed.api.base.absoluteString) }
            }
            .navigationTitle("我的视频库").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { options = false } }
        }
    }

    private func apply(_ mode: Category, _ text: String = "") {
        options = false
        Task { await feed.reset(mode, search: text) }
    }
}
