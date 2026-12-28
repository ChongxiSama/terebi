import SwiftUI
import UIKit

enum HomeSection: String, CaseIterable {
    case recommend = "推荐"
    case hot = "热门"
    case ranking = "排行"
    case live = "直播"
    case bangumi = "番剧"

    var symbol: String {
        switch self {
        case .recommend: return "sparkles"
        case .hot: return "flame"
        case .ranking: return "chart.bar"
        case .live: return "dot.radiowaves.left.and.right"
        case .bangumi: return "tv"
        }
    }
}

struct HomeView: View {
    @Environment(AuthStore.self) private var auth
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @AppStorage(PlayerSettings.recommendFeedModeKey) private var recommendFeedModeRaw = RecommendFeedMode.web.rawValue
    @Binding var selectedSection: HomeSection
    @State private var showLogin = false
    @State private var viewModel = HomeViewModel()
    @State private var toastMessage: String?
    @State private var successHapticTick = 0
    @State private var blockTarget: VideoCard?
    @State private var showBlockConfirm = false

    private var isRegular: Bool {
        horizontalSizeClass == .regular
    }

    private var blockTargetDisplayName: String {
        guard let name = blockTarget?.ownerName, !name.isEmpty else { return "该 UP 主" }
        return name
    }

    var body: some View {
        NavigationStack {
            Group {
                switch selectedSection {
                case .recommend:
                    HomeRecommendContent(
                        viewModel: viewModel,
                        isRegular: isRegular,
                        isLoggedIn: auth.isLoggedIn,
                        onAddWatchLater: { bvid in
                            Task { await addToWatchLater(bvid: bvid) }
                        },
                        onDislike: { video in
                            viewModel.dislikeVideo(video, reasonID: 1)
                        },
                        onMuteAuthor: { video in
                            Task { await muteAuthor(video) }
                        },
                        onRequestBlockAuthor: { video in
                            blockTarget = video
                            showBlockConfirm = true
                        },
                        onCopyBVID: { bvid in
                            UIPasteboard.general.string = bvid
                            successHapticTick += 1
                            toastMessage = "已复制 \(bvid)"
                        },
                        onUndoDislike: {
                            viewModel.undoDislike()
                        }
                    )
                case .hot:
                    PopularFeedView(mode: .hot, isActive: selectedSection == .hot)
                case .ranking:
                    PopularFeedView(mode: .ranking, isActive: selectedSection == .ranking)
                case .live:
                    LiveListView()
                case .bangumi:
                    BangumiIndexView()
                }
            }
            .navigationTitle(selectedSection.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarTitleMenu {
                if !isRegular {
                    Picker("首页版块", selection: $selectedSection) {
                        ForEach(HomeSection.allCases, id: \.self) { section in
                            Label(section.rawValue, systemImage: section.symbol).tag(section)
                        }
                    }
                }
                if selectedSection == .recommend && RecommendFeedMode.appAvailable {
                    Picker("推荐流来源", selection: Binding(
                        get: { RecommendFeedMode.resolved(recommendFeedModeRaw).rawValue },
                        set: { recommendFeedModeRaw = $0 }
                    )) {
                        ForEach(RecommendFeedMode.allCases) { mode in
                            Text(mode.title).tag(mode.rawValue)
                        }
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    HomeAvatarToolbarButton(
                        profile: auth.profile,
                        onRequestLogin: { showLogin = true }
                    )
                }
            }
            .sheet(isPresented: $showLogin) {
                LoginView()
            }
            .confirmationDialog(
                "拉黑 \(blockTargetDisplayName)？",
                isPresented: $showBlockConfirm,
                titleVisibility: .visible,
                presenting: blockTarget
            ) { video in
                Button("拉黑 UP 主", role: .destructive) {
                    blockTarget = nil
                    Task { await blockAuthor(video) }
                }
                Button("取消", role: .cancel) {
                    blockTarget = nil
                }
            } message: { _ in
                Text("拉黑后将同步至账号黑名单，并从推荐中隐藏对方视频。")
            }
            .toast($toastMessage)
            .animation(.snappy(duration: 0.24), value: selectedSection)
            .sensoryFeedback(.selection, trigger: selectedSection)
            .sensoryFeedback(.success, trigger: successHapticTick)
        }
        .homeBlocklistSync(viewModel: viewModel)
        .task(id: selectedSection) {
            if selectedSection == .recommend {
                await viewModel.loadIfNeeded()
            }
        }
        .onDisappear {
            viewModel.flushPendingDislike()
        }
        .onChange(of: auth.isLoggedIn) { _, _ in
            guard viewModel.state == .loaded else { return }
            Task { await viewModel.refresh() }
        }
        .onChange(of: recommendFeedModeRaw) { _, raw in
            let mode = RecommendFeedMode.resolved(raw)
            Task { await viewModel.setFeedMode(mode) }
        }
        .sensoryFeedback(.selection, trigger: recommendFeedModeRaw)
    }

    private func addToWatchLater(bvid: String) async {
        do {
            try await BiliAPI.addWatchLater(bvid: bvid)
            successHapticTick += 1
            toastMessage = "已加入稍后再看"
        } catch {
            toastMessage = "操作失败：\(error.localizedDescription)"
        }
    }

    private func muteAuthor(_ video: VideoCard) async {
        await viewModel.muteAuthor(video)
        successHapticTick += 1
        let name = video.ownerName.isEmpty ? "该 UP 主" : video.ownerName
        toastMessage = "不再推荐 \(name)"
    }

    private func blockAuthor(_ video: VideoCard) async {
        do {
            let name = try await viewModel.blockAuthor(video)
            successHapticTick += 1
            toastMessage = "已拉黑 \(name)"
        } catch {
            toastMessage = "拉黑失败：\(error.localizedDescription)"
        }
    }
}

private struct HomeBlocklistSyncModifier: ViewModifier {
    let viewModel: HomeViewModel
    private let blocklist = BlocklistStore.shared

    func body(content: Content) -> some View {
        content
            .onChange(of: blocklist.blockedMIDs) { _, _ in
                viewModel.pruneBlockedItems()
            }
            .onChange(of: blocklist.mutedMIDs) { _, _ in
                viewModel.pruneBlockedItems()
            }
    }
}

private extension View {
    func homeBlocklistSync(viewModel: HomeViewModel) -> some View {
        modifier(HomeBlocklistSyncModifier(viewModel: viewModel))
    }
}

private struct HomeAvatarToolbarButton: View {
    let profile: UserProfile?
    let onRequestLogin: () -> Void

    var body: some View {
        if let profile {
            NavigationLink {
                UserProfileView(mid: profile.mid)
            } label: {
                Group {
                    if let faceURL = profile.faceURL {
                        RemoteImage(url: faceURL, targetPixelWidth: 96)
                    } else {
                        Image(systemName: "person.crop.circle.fill")
                            .font(.title3)
                    }
                }
                .frame(width: 30, height: 30)
                .clipShape(Circle())
                .hairlineCircleBorder()
            }
            .accessibilityLabel("个人空间")
        } else {
            Button(action: onRequestLogin) {
                Image(systemName: "person.crop.circle")
                    .font(.title3)
            }
            .accessibilityLabel("登录")
        }
    }
}

private struct HomeRecommendContent: View {
    let viewModel: HomeViewModel
    let isRegular: Bool
    let isLoggedIn: Bool
    let onAddWatchLater: (String) -> Void
    let onDislike: (VideoCard) -> Void
    let onMuteAuthor: (VideoCard) -> Void
    let onRequestBlockAuthor: (VideoCard) -> Void
    let onCopyBVID: (String) -> Void
    let onUndoDislike: () -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            if case .failed(let message) = viewModel.state, viewModel.items.isEmpty {
                ErrorStateView(message: message) {
                    await viewModel.loadInitial()
                }
            } else if viewModel.items.isEmpty {
                if viewModel.state == .loaded {
                    ContentUnavailableView {
                        Label("暂无推荐内容", systemImage: "sparkles")
                    } description: {
                        Text("下拉刷新或稍后再试")
                    } actions: {
                        Button("刷新") {
                            Task { await viewModel.loadInitial() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    HomeSkeletonGrid(isRegular: isRegular)
                }
            } else {
                ScrollView {
                    LazyVGrid(
                        columns: AppMetrics.videoGridColumns(isRegular: isRegular),
                        spacing: isRegular ? 20 : 18
                    ) {
                        ForEach(viewModel.items) { video in
                            GridVideoCardWithMenu(video: video) {
                                HomeVideoMenuItems(
                                    video: video,
                                    isLoggedIn: isLoggedIn,
                                    onAddWatchLater: { onAddWatchLater(video.bvid) },
                                    onDislike: { onDislike(video) },
                                    onMuteAuthor: { onMuteAuthor(video) },
                                    onRequestBlockAuthor: { onRequestBlockAuthor(video) },
                                    onCopyBVID: { onCopyBVID(video.bvid) }
                                )
                            }
                            .onAppear {
                                if viewModel.shouldPrefetch(item: video) {
                                    Task { await viewModel.loadMore() }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, AppMetrics.horizontalPadding(isRegular: isRegular))
                    .padding(.top, 8)
                    .animation(.snappy(duration: 0.28), value: viewModel.feedMutationTick)

                    HomeListFooter(
                        isLoadingMore: viewModel.isLoadingMore,
                        loadMoreError: viewModel.loadMoreError,
                        hasMore: viewModel.hasMore,
                        onLoadMore: { Task { await viewModel.loadMore() } }
                    )
                }
                .scrollEdgeEffectStyle(.soft, for: .all)
                .refreshable { await viewModel.refresh() }
            }

            if let undo = viewModel.undoState {
                HomeUndoBanner(message: undo.message, onUndo: onUndoDislike)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.3, bounce: 0.18), value: viewModel.undoState)
    }
}

private struct HomeVideoMenuItems: View {
    let video: VideoCard
    let isLoggedIn: Bool
    let onAddWatchLater: () -> Void
    let onDislike: () -> Void
    let onMuteAuthor: () -> Void
    let onRequestBlockAuthor: () -> Void
    let onCopyBVID: () -> Void

    var body: some View {
        if isLoggedIn {
            Button(action: onAddWatchLater) {
                Label("稍后再看", systemImage: "clock")
            }
        }

        Button(action: onDislike) {
            Label("不感兴趣", systemImage: "hand.thumbsdown")
        }

        if video.ownerMid != nil || !video.ownerName.isEmpty {
            Button(action: onMuteAuthor) {
                Label("不再推荐该 UP 主", systemImage: "person.slash")
            }
        }

        if isLoggedIn, video.ownerMid != nil || !video.ownerName.isEmpty {
            Button(role: .destructive, action: onRequestBlockAuthor) {
                Label("拉黑该 UP 主", systemImage: "hand.raised")
            }
        }

        Divider()

        if let shareURL = URL(string: "https://www.bilibili.com/video/\(video.bvid)") {
            ShareLink(item: "\(video.title) - \(shareURL.absoluteString)") {
                Label("分享视频", systemImage: "square.and.arrow.up")
            }
        }

        Button(action: onCopyBVID) {
            Label("复制 BV 号", systemImage: "doc.on.doc")
        }
    }
}

private struct HomeUndoBanner: View {
    let message: String
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "hand.thumbsdown")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)

            Text(message)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)

            Button("撤销", action: onUndo)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .capsule)
    }
}

private struct HomeSkeletonGrid: View {
    let isRegular: Bool

    private static let placeholders: [VideoCard] = (0..<12).map { index in
        VideoCard(
            bvid: "placeholder-\(index)",
            title: "正在加载精彩推荐视频内容标题占位文本",
            coverURL: nil,
            duration: 600,
            ownerName: "加载中UP主",
            ownerFaceURL: nil,
            views: 12000,
            danmakus: 300
        )
    }

    var body: some View {
        ScrollView {
            LazyVGrid(
                columns: AppMetrics.videoGridColumns(isRegular: isRegular),
                spacing: isRegular ? 20 : 18
            ) {
                ForEach(Self.placeholders.prefix(isRegular ? 12 : 8)) { video in
                    GridVideoCard(video: video)
                }
            }
            .padding(.horizontal, AppMetrics.horizontalPadding(isRegular: isRegular))
            .padding(.top, 8)
        }
        .redacted(reason: .placeholder)
        .allowsHitTesting(false)
        .accessibilityLabel("正在加载推荐视频")
    }
}

private struct HomeListFooter: View {
    let isLoadingMore: Bool
    let loadMoreError: String?
    let hasMore: Bool
    let onLoadMore: () -> Void

    var body: some View {
        if isLoadingMore {
            ProgressView()
                .padding(.vertical, 20)
        } else if let error = loadMoreError {
            VStack(spacing: 8) {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("重试加载", action: onLoadMore)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            .padding(.vertical, 16)
        } else if hasMore {
            Color.clear
                .frame(height: 1)
                .onAppear(perform: onLoadMore)
        } else {
            Text("没有更多了")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .padding(.vertical, 20)
        }
    }
}
