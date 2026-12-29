import Observation
import SwiftUI

enum AppTab: Hashable {
    case home
    case dynamics
    case profile
    case search
    case hot
    case ranking
    case live
    case bangumi
    case watchLater
    case history
    case favorites
    case myBangumi
    case following
    case notifications
    case settings
    case downloads
    case messages
    case sharedLinks

    var compactFallbackHomeSection: HomeSection? {
        switch self {
        case .hot: return .hot
        case .ranking: return .ranking
        case .live: return .live
        case .bangumi: return .bangumi
        default: return nil
        }
    }

    var isSidebarOnlyLibrary: Bool {
        switch self {
        case .watchLater, .history, .favorites, .myBangumi, .following, .notifications, .settings, .downloads, .messages, .sharedLinks:
            return true
        default:
            return false
        }
    }
}

struct PlayerPresentationItem: Identifiable {
    enum Kind {
        case video(VideoCard, BangumiPlaybackContext?)
        case existing(PlayerViewModel)
    }

    let id = UUID()
    let sourceID: String
    let kind: Kind
}

@MainActor
@Observable
final class PlayerPresentationRouter {
    var presented: PlayerPresentationItem?
    private(set) var returnToHomeTrigger = 0

    func present(video: VideoCard, bangumiContext: BangumiPlaybackContext? = nil, sourceID: String) {
        presented = PlayerPresentationItem(sourceID: sourceID, kind: .video(video, bangumiContext))
    }

    func present(existing session: PlayerViewModel, sourceID: String = "miniPlayer") {
        presented = PlayerPresentationItem(sourceID: sourceID, kind: .existing(session))
    }

    func returnToHome() {
        returnToHomeTrigger += 1
        presented = nil
    }
}

extension EnvironmentValues {
    @Entry var playerZoomNamespace: Namespace.ID? = nil
    @Entry var isInsidePlayerModal = false
}

private struct IncomingLinkRequest: Identifiable {
    let id = UUID()
    let text: String
}

struct RootView: View {
    @Environment(AuthStore.self) private var auth
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @AppStorage("hasSeenWelcomeNotice") private var hasSeenWelcomeNotice = false
    @State private var showWelcomeNotice = false
    @State private var showSharedInbox = false
    @State private var incomingLink: IncomingLinkRequest?
    @State private var pendingExternalLinks: [String] = []
    @State private var offeredShareIDs = Set<UUID>()
    @State private var selectedTab: AppTab = .home
    @State private var homeSection: HomeSection = .recommend
    @State private var playerRouter = PlayerPresentationRouter()
    @State private var showLogin = false
    @State private var coordinator = PlaybackCoordinator.shared
    @State private var updateChecker = UpdateChecker.shared
    @Namespace private var playerZoomNamespace

    var body: some View {
        RootTabsView(
            selectedTab: $selectedTab,
            homeSection: $homeSection,
            coordinator: coordinator,
            miniPlayerNamespace: playerZoomNamespace,
            onExpandSession: { playerRouter.present(existing: $0) },
            onRequestLogin: { showLogin = true }
        )
        .environment(playerRouter)
        .environment(\.playerZoomNamespace, playerZoomNamespace)
        .tint(ThemeStore.shared.color)
        .sensoryFeedback(.selection, trigger: selectedTab)
        .compactTabFallback(selectedTab: $selectedTab, homeSection: $homeSection)
        .fullScreenCover(item: $playerRouter.presented, onDismiss: presentPendingLinks) { item in
            NavigationStack {
                switch item.kind {
                case .video(let card, let bangumiContext):
                    PlayerView(card: card, bangumiContext: bangumiContext, isModal: true)
                        .id(item.sourceID)
                case .existing(let session):
                    PlayerView(existing: session)
                }
            }
            .environment(playerRouter)
            .environment(\.playerZoomNamespace, playerZoomNamespace)
            .environment(\.isInsidePlayerModal, true)
            .tint(ThemeStore.shared.color)
            .navigationTransition(.zoom(sourceID: item.sourceID, in: playerZoomNamespace))
        }
        .sheet(isPresented: $showLogin, onDismiss: presentPendingLinks) {
            LoginView()
                .tint(ThemeStore.shared.color)
        }
        .onChange(of: playerRouter.returnToHomeTrigger) { _, _ in
            withAnimation(.snappy(duration: 0.25)) {
                selectedTab = .home
            }
        }
        .sheet(isPresented: $showSharedInbox, onDismiss: presentPendingLinks) {
            NavigationStack {
                SharedLinksView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { showSharedInbox = false }
                        }
                    }
            }
        }
        .sheet(item: $incomingLink, onDismiss: presentPendingLinks) { request in
            NavigationStack {
                OpenBiliLinkView(initialValue: request.text)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { incomingLink = nil }
                        }
                    }
            }
        }
        .onOpenURL { url in
            if url.scheme?.lowercased() == "terebi" {
                guard url.host == "open",
                      let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?.value,
                      raw.utf8.count <= 16 * 1024 else { return }
                pendingExternalLinks.append(raw)
            } else if BiliLinkParser.isAllowedURL(url) {
                pendingExternalLinks.append(url.absoluteString)
            }
            presentPendingLinks()
        }
        .alert("关于 Terebi", isPresented: $showWelcomeNotice) {
            Button("我知道了") {
                hasSeenWelcomeNotice = true
            }
            Button("前往 GitHub") {
                hasSeenWelcomeNotice = true
                if let url = URL(string: "https://github.com/ChongxiSama/terebi") {
                    openURL(url)
                }
            }
        } message: {
            Text("Terebi 是完全免费、开源的非官方客户端，没有付费版、高级版或激活码。如果你为此付费或从非官方渠道下载，请留意账号安全并尽快停止使用。请勿在哔哩哔哩平台宣传本项目。")
        }
        .alert(
            "发现新版本 \(updateChecker.presentedRelease?.version ?? "")",
            isPresented: $updateChecker.isPresentingAlert,
            presenting: updateChecker.presentedRelease
        ) { release in
            Button("前往下载") {
                updateChecker.clearPresentation()
                openURL(release.url)
            }
            Button("跳过此版本") {
                updateChecker.skip(version: release.version)
            }
            Button("稍后", role: .cancel) {
                updateChecker.clearPresentation()
            }
        } message: { release in
            if release.notes.isEmpty {
                Text("当前版本 \(UpdateChecker.currentVersion)，可前往 GitHub Releases 下载更新。")
            } else {
                Text(String(release.notes.prefix(300)))
            }
        }
        .task(id: scenePhase) {
            if scenePhase == .active {
                if !hasSeenWelcomeNotice {
                    showWelcomeNotice = true
                } else {
                    presentPendingLinks()
                    await updateChecker.check(manual: false)
                }
            }
        }
        .task { await auth.restore() }
        #if targetEnvironment(macCatalyst)
        .background(DesktopWindowConfiguration().frame(width: 0, height: 0))
        .focusedSceneValue(\.desktopNavigation, DesktopNavigationActions(
            navigate: { tab in
                playerRouter.presented = nil
                selectedTab = tab
            },
            openLink: {
                pendingExternalLinks.append("")
                if playerRouter.presented != nil { playerRouter.presented = nil }
                else { presentPendingLinks() }
            }
        ))
        #endif
    }

    private func presentPendingLinks() {
        guard scenePhase == .active, playerRouter.presented == nil,
              !showWelcomeNotice, !showLogin, !showSharedInbox, incomingLink == nil else { return }
        if !pendingExternalLinks.isEmpty {
            incomingLink = IncomingLinkRequest(text: pendingExternalLinks.removeFirst())
            return
        }
        guard let shared = try? SharedLinkInbox.pending(), !shared.isEmpty else { return }
        let ids = Set(shared.map(\.id))
        guard !ids.isSubset(of: offeredShareIDs) else { return }
        offeredShareIDs.formUnion(ids)
        showSharedInbox = true
    }
}

private struct RootTabsView: View {
    @Environment(AuthStore.self) private var auth
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var notificationsStore = NotificationsStore.shared
    @Binding var selectedTab: AppTab
    @Binding var homeSection: HomeSection
    let coordinator: PlaybackCoordinator
    let miniPlayerNamespace: Namespace.ID
    let onExpandSession: (PlayerViewModel) -> Void
    let onRequestLogin: () -> Void

    private var showsSidebarSections: Bool {
        #if targetEnvironment(macCatalyst)
        true
        #else
        horizontalSizeClass == .regular
        #endif
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("首页", systemImage: "house", value: AppTab.home) {
                HomeView(selectedSection: $homeSection)
            }

            Tab("动态", systemImage: "rectangle.stack", value: AppTab.dynamics) {
                DynamicsView()
            }

            Tab("我的", systemImage: "person.crop.circle", value: AppTab.profile) {
                ProfileView()
            }

            Tab("搜索", systemImage: "magnifyingglass", value: AppTab.search, role: .search) {
                NavigationStack {
                    SearchView(isRootTab: true)
                }
            }

            if showsSidebarSections {
                TabSection("频道") {
                    Tab("热门", systemImage: "flame", value: AppTab.hot) {
                        NavigationStack {
                            PopularFeedView(mode: .hot, isActive: selectedTab == .hot)
                                .navigationTitle("热门")
                                .navigationBarTitleDisplayMode(.inline)
                        }
                    }

                    Tab("排行", systemImage: "chart.bar", value: AppTab.ranking) {
                        NavigationStack {
                            PopularFeedView(mode: .ranking, isActive: selectedTab == .ranking)
                                .navigationTitle("排行")
                                .navigationBarTitleDisplayMode(.inline)
                        }
                    }

                    Tab("直播", systemImage: "dot.radiowaves.left.and.right", value: AppTab.live) {
                        NavigationStack {
                            LiveListView()
                                .navigationTitle("直播")
                                .navigationBarTitleDisplayMode(.inline)
                        }
                    }

                    Tab("番剧", systemImage: "tv", value: AppTab.bangumi) {
                        NavigationStack {
                            BangumiIndexView()
                                .navigationTitle("番剧")
                                .navigationBarTitleDisplayMode(.inline)
                        }
                    }
                }
                .tabPlacement(.sidebarOnly)

                TabSection("片单与记录") {
                    Tab("稍后再看", systemImage: "clock.badge.checkmark", value: AppTab.watchLater) {
                        NavigationStack {
                            if auth.isLoggedIn {
                                WatchLaterView(hidesTabBar: false)
                            } else {
                                SidebarAuthPrompt(
                                    title: "稍后再看",
                                    systemImage: "clock.badge.checkmark",
                                    description: "登录后查看与管理稍后再看列表",
                                    onLogin: onRequestLogin
                                )
                            }
                        }
                    }

                    Tab("观看历史", systemImage: "clock.arrow.circlepath", value: AppTab.history) {
                        NavigationStack {
                            HistoryView(hidesTabBar: false)
                        }
                    }

                    Tab("我的收藏", systemImage: "star", value: AppTab.favorites) {
                        NavigationStack {
                            if let profile = auth.profile {
                                FavoritesView(mid: profile.mid, hidesTabBar: false)
                                    .id(profile.mid)
                            } else {
                                SidebarAuthPrompt(
                                    title: "我的收藏",
                                    systemImage: "star",
                                    description: "登录后浏览与管理你的收藏夹",
                                    onLogin: onRequestLogin
                                )
                            }
                        }
                    }

                    Tab("我的追番", systemImage: "tv.and.mediabox", value: AppTab.myBangumi) {
                        NavigationStack {
                            if let profile = auth.profile {
                                MyBangumiView(mid: profile.mid, hidesTabBar: false)
                                    .id(profile.mid)
                            } else {
                                SidebarAuthPrompt(
                                    title: "我的追番",
                                    systemImage: "tv.and.mediabox",
                                    description: "登录后查看追番与追剧进度",
                                    onLogin: onRequestLogin
                                )
                            }
                        }
                    }

                    Tab("我的关注", systemImage: "person.2", value: AppTab.following) {
                        NavigationStack {
                            if let profile = auth.profile {
                                FollowingListView(mid: profile.mid, hidesTabBar: false)
                                    .id(profile.mid)
                            } else {
                                SidebarAuthPrompt(
                                    title: "我的关注",
                                    systemImage: "person.2",
                                    description: "登录后查看你关注的 UP 主",
                                    onLogin: onRequestLogin
                                )
                            }
                        }
                    }

                    Tab("消息中心", systemImage: "bell", value: AppTab.notifications) {
                        NavigationStack {
                            NotificationsView(hidesTabBar: false)
                        }
                    }
                    .badge(notificationsStore.unread.total)

                    Tab("离线缓存", systemImage: "arrow.down.circle", value: AppTab.downloads) {
                        NavigationStack { DownloadsView() }
                    }

                    Tab("私信", systemImage: "bubble.left.and.bubble.right", value: AppTab.messages) {
                        NavigationStack { PrivateMessagesView() }
                    }

                    Tab("收到的分享", systemImage: "square.and.arrow.down", value: AppTab.sharedLinks) {
                        NavigationStack { SharedLinksView() }
                    }

                    Tab("设置", systemImage: "gearshape", value: AppTab.settings) {
                        NavigationStack {
                            SettingsView(hidesTabBar: false)
                        }
                    }
                }
                .tabPlacement(.sidebarOnly)
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewSidebarHeader {
            SidebarAccountHeader(
                profile: auth.profile,
                onSelectProfile: { selectedTab = .profile },
                onRequestLogin: onRequestLogin
            )
        }
        .tabViewBottomAccessory(isEnabled: coordinator.showsMiniBar) {
            if let session = coordinator.miniSession {
                MiniPlayerBar(
                    session: session,
                    playMode: coordinator.playMode,
                    onExpand: { onExpandSession(session) },
                    onClose: coordinator.clearMiniPlayer
                )
                .matchedTransitionSource(id: "miniPlayer", in: miniPlayerNamespace)
            }
        }
    }
}

private struct SidebarAccountHeader: View {
    let profile: UserProfile?
    let onSelectProfile: () -> Void
    let onRequestLogin: () -> Void

    var body: some View {
        Button {
            if profile != nil {
                onSelectProfile()
            } else {
                onRequestLogin()
            }
        } label: {
            HStack(spacing: 10) {
                Group {
                    if let faceURL = profile?.faceURL {
                        RemoteImage(url: faceURL, targetPixelWidth: 96)
                    } else {
                        Color(uiColor: .tertiarySystemFill)
                            .overlay {
                                Image(systemName: profile == nil ? "person.crop.circle.badge.plus" : "person.fill")
                                    .font(.callout)
                                    .foregroundStyle(profile == nil ? Color.biliPink : .secondary)
                            }
                    }
                }
                .frame(width: 36, height: 36)
                .clipShape(Circle())
                .hairlineCircleBorder()

                VStack(alignment: .leading, spacing: 2) {
                    Text(profile?.name ?? "登录哔哩哔哩")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if let profile {
                        Text("LV\(profile.level) · \(Formatters.count(profile.following)) 关注")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text("同步历史、收藏与动态")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
    }
}

private struct SidebarAuthPrompt: View {
    let title: LocalizedStringKey
    let systemImage: String
    let description: LocalizedStringKey
    let onLogin: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(description)
        } actions: {
            Button("登录账号", action: onLogin)
                .buttonStyle(.borderedProminent)
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct CompactTabFallbackModifier: ViewModifier {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Binding var selectedTab: AppTab
    @Binding var homeSection: HomeSection

    func body(content: Content) -> some View {
        content
            .onChange(of: horizontalSizeClass) { _, sizeClass in
                #if targetEnvironment(macCatalyst)
                return
                #else
                if sizeClass == .compact {
                    if let fallbackSection = selectedTab.compactFallbackHomeSection {
                        homeSection = fallbackSection
                        selectedTab = .home
                    } else if selectedTab.isSidebarOnlyLibrary {
                        selectedTab = .profile
                    }
                } else if sizeClass == .regular, selectedTab == .home, homeSection != .recommend {
                    switch homeSection {
                    case .recommend: break
                    case .hot: selectedTab = .hot
                    case .ranking: selectedTab = .ranking
                    case .live: selectedTab = .live
                    case .bangumi: selectedTab = .bangumi
                    }
                    homeSection = .recommend
                }
                #endif
            }
    }
}

private extension View {
    func compactTabFallback(
        selectedTab: Binding<AppTab>,
        homeSection: Binding<HomeSection>
    ) -> some View {
        modifier(CompactTabFallbackModifier(selectedTab: selectedTab, homeSection: homeSection))
    }
}

private struct MiniPlayerBar: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    let session: PlayerViewModel
    let playMode: PlayMode
    let onExpand: () -> Void
    let onClose: () -> Void

    private var isInline: Bool {
        placement == .inline
    }

    var body: some View {
        HStack(spacing: isInline ? 6 : 10) {
            Button(action: onExpand) {
                HStack(spacing: isInline ? 6 : 10) {
                    if !isInline, let coverURL = session.coverURL {
                        ZStack(alignment: .bottomTrailing) {
                            RemoteImage(url: coverURL, targetPixelWidth: 160)
                                .frame(width: 52, height: 32)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            Image(systemName: playMode == .listen ? "headphones" : "play.tv")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(3)
                                .background(.black.opacity(0.65), in: Circle())
                                .padding(2)
                        }
                    } else {
                        Image(systemName: playMode == .listen ? "headphones" : "play.tv")
                            .font(isInline ? .subheadline : .title3)
                            .foregroundStyle(Color.biliPink)
                            .frame(width: isInline ? 24 : 36, height: isInline ? 24 : 32)
                    }

                    Text(session.displayTitle)
                        .font(isInline ? .footnote.weight(.medium) : .subheadline.weight(.medium))
                        .lineLimit(1)
                        .foregroundStyle(.primary)

                    Spacer(minLength: 0)
                }
                .frame(minHeight: AppMetrics.minTouchTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .accessibilityLabel("展开播放器：\(session.displayTitle)")

            if session.isReady {
                Button(action: session.togglePlayPause) {
                    Image(systemName: session.wantsPlayback ? "pause.fill" : "play.fill")
                        .font(isInline ? .subheadline.weight(.semibold) : .body.weight(.semibold))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: AppMetrics.minTouchTarget, height: AppMetrics.minTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .sensoryFeedback(.impact(weight: .light), trigger: session.wantsPlayback)
                .hoverEffect(.highlight)
                .accessibilityLabel(session.wantsPlayback ? "暂停" : "播放")
            } else {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: AppMetrics.minTouchTarget, height: AppMetrics.minTouchTarget)
            }

            if !isInline {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: AppMetrics.minTouchTarget, height: AppMetrics.minTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityLabel("关闭播放器")
            }
        }
        .padding(.leading, isInline ? 10 : 12)
        .padding(.trailing, isInline ? 6 : 8)
        .padding(.vertical, 4)
    }
}
