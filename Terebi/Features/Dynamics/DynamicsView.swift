import Observation
import SwiftUI
import UIKit

enum DynamicFilter: String, CaseIterable, Equatable, Sendable {
    case all = "全部"
    case video = "视频"

    var apiType: String {
        self == .all ? "all" : "video"
    }
}

@MainActor
@Observable
final class DynamicsViewModel {
    static let filterCommerceKey = "dynamics.filterCommerce"

    var filter: DynamicFilter = .all
    var selectedPortalMid: Int64?
    var filterCommerce: Bool = UserDefaults.standard.bool(forKey: DynamicsViewModel.filterCommerceKey) {
        didSet {
            UserDefaults.standard.set(filterCommerce, forKey: Self.filterCommerceKey)
            recomputeVisibleItems()
        }
    }

    private(set) var visiblePortalUPs: [DynamicPortalUP] = []
    private(set) var visibleItems: [DynamicPost] = []
    private(set) var state: LoadState = .idle
    private(set) var hasMore = true
    private(set) var isLoadingMore = false
    private(set) var loadMoreError: String?
    private(set) var toastMessage: String?

    private var rawPortalUPs: [DynamicPortalUP] = []
    private var rawItems: [DynamicPost] = []
    private var blockedMIDs: Set<Int64> = []
    private var offset = ""
    private var requestID = UUID()
    private var portalRequestID = UUID()

    func refreshFilterPreference() {
        let saved = UserDefaults.standard.bool(forKey: Self.filterCommerceKey)
        if filterCommerce != saved {
            filterCommerce = saved
        }
    }

    func syncBlockedMIDs(_ blocked: Set<Int64>) {
        guard blocked != blockedMIDs else { return }
        blockedMIDs = blocked
        recomputeVisiblePortalUPs()
        recomputeVisibleItems()
    }

    func reset() {
        requestID = UUID()
        portalRequestID = UUID()
        isLoadingMore = false
        rawPortalUPs = []
        visiblePortalUPs = []
        selectedPortalMid = nil
        rawItems = []
        visibleItems = []
        offset = ""
        hasMore = true
        state = .idle
        loadMoreError = nil
    }

    func loadPortalIfNeeded(force: Bool = false) async {
        guard force || rawPortalUPs.isEmpty else { return }
        let id = UUID()
        portalRequestID = id
        let result = await BiliAPI.dynamicPortal()
        guard portalRequestID == id, !Task.isCancelled else { return }
        rawPortalUPs = result
        recomputeVisiblePortalUPs()
    }

    func reload() async {
        let id = UUID()
        requestID = id
        isLoadingMore = false
        state = .loading
        loadMoreError = nil
        do {
            let page = try await BiliAPI.dynamicsFeed(type: filter.apiType, hostMid: selectedPortalMid)
            guard requestID == id else { return }
            try Task.checkCancellation()
            var seen = Set<String>()
            rawItems = page.items.filter { seen.insert($0.id).inserted }
            offset = page.offset
            hasMore = page.hasMore
            recomputeVisibleItems()
            state = .loaded
        } catch {
            guard requestID == id else { return }
            state = Task.isCancelled ? .idle : .failed(error.localizedDescription)
        }
    }

    func loadMore() async {
        guard state == .loaded, hasMore, !isLoadingMore, !offset.isEmpty else { return }
        let id = requestID
        isLoadingMore = true
        loadMoreError = nil
        defer {
            if requestID == id { isLoadingMore = false }
        }
        do {
            let page = try await BiliAPI.dynamicsFeed(type: filter.apiType, offset: offset, hostMid: selectedPortalMid)
            guard requestID == id else { return }
            try Task.checkCancellation()
            var existing = Set(rawItems.map(\.id))
            let fresh = page.items.filter { existing.insert($0.id).inserted }
            rawItems.append(contentsOf: fresh)
            offset = page.offset
            hasMore = page.hasMore && !fresh.isEmpty
            recomputeVisibleItems()
        } catch {
            guard requestID == id, !Task.isCancelled else { return }
            loadMoreError = error.localizedDescription
        }
    }

    func toggleLike(_ post: DynamicPost) async {
        let targetLiked = !post.isLiked
        do {
            try await BiliAPI.likeDynamic(id: post.id, liked: targetLiked)
            if let index = rawItems.firstIndex(where: { $0.id == post.id }) {
                rawItems[index].isLiked = targetLiked
                rawItems[index].likeCount = max(0, rawItems[index].likeCount + (targetLiked ? 1 : -1))
                recomputeVisibleItems()
            }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } catch {
            toastMessage = error.localizedDescription
        }
    }

    func deleteDynamic(_ post: DynamicPost) async {
        do {
            try await BiliAPI.deleteDynamic(id: post.id)
            removePost(id: post.id)
            toastMessage = "已删除动态"
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            toastMessage = error.localizedDescription
        }
    }

    func updatePost(_ updated: DynamicPost) {
        guard let index = rawItems.firstIndex(where: { $0.id == updated.id }) else { return }
        if rawItems[index] != updated {
            rawItems[index] = updated
            recomputeVisibleItems()
        }
    }

    func removePost(id: String) {
        rawItems.removeAll { $0.id == id }
        recomputeVisibleItems()
    }

    func clearToast() {
        toastMessage = nil
    }

    private func recomputeVisiblePortalUPs() {
        visiblePortalUPs = rawPortalUPs.filter { !blockedMIDs.contains($0.mid) }
        if let selected = selectedPortalMid, blockedMIDs.contains(selected) {
            selectedPortalMid = nil
        }
    }

    private func recomputeVisibleItems() {
        visibleItems = rawItems.filter { post in
            if let mid = post.authorMid, blockedMIDs.contains(mid) {
                return false
            }
            if let origMid = post.orig?.authorMid, blockedMIDs.contains(origMid) {
                return false
            }
            if filterCommerce && post.isCommerce {
                return false
            }
            return true
        }
    }
}

private struct DynamicsBlockSyncModifier: ViewModifier {
    let viewModel: DynamicsViewModel

    func body(content: Content) -> some View {
        let blocked = BlocklistStore.shared.blockedMIDs.union(BlocklistStore.shared.mutedMIDs)
        content
            .onAppear {
                viewModel.syncBlockedMIDs(blocked)
                viewModel.refreshFilterPreference()
            }
            .onChange(of: blocked) { _, newValue in
                viewModel.syncBlockedMIDs(newValue)
            }
    }
}

struct DynamicsView: View {
    @Environment(AuthStore.self) private var auth
    @Environment(PlayerPresentationRouter.self) private var playerRouter: PlayerPresentationRouter?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var viewModel = DynamicsViewModel()
    @State private var showLogin = false
    @State private var showCompose = false
    @State private var repostTarget: DynamicPost?
    @State private var deleteTarget: DynamicPost?
    @State private var selectedVideo: VideoCard?
    @State private var selectedAuthorMid: Int64?
    @State private var selectedLiveRoomId: Int64?
    @State private var selectedDetailPost: DynamicPost?
    @State private var toastMessage: String?

    private var isRegular: Bool {
        horizontalSizeClass == .regular
    }

    var body: some View {
        NavigationStack {
            DynamicsFeedBody(
                isLoggedIn: auth.isLoggedIn,
                currentMid: auth.profile?.mid,
                isRegular: isRegular,
                viewModel: viewModel,
                onRequestLogin: { showLogin = true },
                onSelectAuthor: { selectedAuthorMid = $0 },
                onSelectVideo: openVideo,
                onSelectLive: { selectedLiveRoomId = $0 },
                onOpenDetail: { selectedDetailPost = $0 },
                onRepost: { repostTarget = $0 },
                onRequestDelete: { deleteTarget = $0 }
            )
            .navigationTitle("动态")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if auth.isLoggedIn {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button {
                            showCompose = true
                        } label: {
                            Image(systemName: "square.and.pencil")
                        }
                        .accessibilityLabel("发布动态")

                        Menu {
                            Picker("动态类型", selection: $viewModel.filter) {
                                ForEach(DynamicFilter.allCases, id: \.self) { item in
                                    Text(item.rawValue).tag(item)
                                }
                            }

                            Divider()

                            Toggle(isOn: $viewModel.filterCommerce) {
                                Label("屏蔽带货动态", systemImage: "bag.badge.minus")
                            }
                        } label: {
                            Label(viewModel.filter.rawValue, systemImage: "line.3.horizontal.decrease.circle")
                        }
                        .accessibilityLabel("筛选动态，当前为\(viewModel.filter.rawValue)")
                    }
                }
            }
            .navigationDestination(item: $selectedVideo) { video in
                PlayerView(card: video).id(video.bvid)
            }
            .navigationDestination(item: $selectedAuthorMid) { mid in
                UserProfileView(mid: mid)
            }
            .navigationDestination(item: $selectedLiveRoomId) { roomId in
                LivePlayerView(roomId: roomId)
            }
            .navigationDestination(item: $selectedDetailPost) { post in
                DynamicDetailView(
                    post: post,
                    onDeleted: { deletedID in
                        viewModel.removePost(id: deletedID)
                        toastMessage = "已删除动态"
                    },
                    onPostUpdated: { updated in
                        viewModel.updatePost(updated)
                    }
                )
            }
        }
        .modifier(DynamicsBlockSyncModifier(viewModel: viewModel))
        .sheet(isPresented: $showLogin) {
            LoginView()
        }
        .sheet(isPresented: $showCompose) {
            DynamicPublishSheet {
                toastMessage = "动态已发布"
                Task { await viewModel.reload() }
            }
        }
        .sheet(item: $repostTarget) { target in
            DynamicComposerSheet(repostTarget: target) {
                toastMessage = "动态已转发"
                Task { await viewModel.reload() }
            }
        }
        .confirmationDialog(
            "确定要删除这条动态吗？",
            isPresented: Binding(
                get: { deleteTarget != nil },
                set: { if !$0 { deleteTarget = nil } }
            ),
            titleVisibility: .visible,
            presenting: deleteTarget
        ) { target in
            Button("删除动态", role: .destructive) {
                deleteTarget = nil
                Task { await viewModel.deleteDynamic(target) }
            }
            Button("取消", role: .cancel) {
                deleteTarget = nil
            }
        }
        .onChange(of: viewModel.toastMessage) { _, message in
            if let message {
                toastMessage = message
                viewModel.clearToast()
            }
        }
        .toast($toastMessage)
        .sensoryFeedback(.selection, trigger: viewModel.filter)
        .sensoryFeedback(.selection, trigger: viewModel.selectedPortalMid)
        .task(id: "\(auth.isLoggedIn)-\(viewModel.filter.rawValue)-\(viewModel.selectedPortalMid ?? 0)") {
            guard auth.isLoggedIn else {
                viewModel.reset()
                return
            }
            await viewModel.loadPortalIfNeeded()
            await viewModel.reload()
        }
    }

    private func openVideo(_ video: VideoCard) {
        if isRegular, let playerRouter {
            playerRouter.present(video: video, sourceID: "dynamic-\(video.bvid)")
        } else {
            selectedVideo = video
        }
    }
}

private struct DynamicsFeedBody: View {
    let isLoggedIn: Bool
    let currentMid: Int64?
    let isRegular: Bool
    let viewModel: DynamicsViewModel
    let onRequestLogin: () -> Void
    let onSelectAuthor: (Int64) -> Void
    let onSelectVideo: (VideoCard) -> Void
    let onSelectLive: (Int64) -> Void
    let onOpenDetail: (DynamicPost) -> Void
    let onRepost: (DynamicPost) -> Void
    let onRequestDelete: (DynamicPost) -> Void

    var body: some View {
        if !isLoggedIn {
            ContentUnavailableView {
                Label("关注动态", systemImage: "rectangle.stack")
            } description: {
                Text("登录后查看关注 UP 主的最新投稿与动态")
            } actions: {
                Button("登录哔哩哔哩", action: onRequestLogin)
                    .buttonStyle(.borderedProminent)
            }
        } else {
            VStack(spacing: 0) {
                if !viewModel.visiblePortalUPs.isEmpty && (viewModel.visibleItems.isEmpty || isRegular) {
                    DynamicPortalStrip(
                        portalUPs: viewModel.visiblePortalUPs,
                        selectedPortalMid: viewModel.selectedPortalMid,
                        horizontalPadding: AppMetrics.horizontalPadding(isRegular: isRegular),
                        onSelectAll: { viewModel.selectedPortalMid = nil },
                        onSelectUP: handlePortalTap
                    )
                    .padding(.vertical, 10)
                    Divider()
                }

                if case .failed(let message) = viewModel.state, viewModel.visibleItems.isEmpty {
                    ErrorStateView(message: message) {
                        await viewModel.reload()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if viewModel.visibleItems.isEmpty {
                    if viewModel.state.isLoading || viewModel.state == .idle {
                        ProgressView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ContentUnavailableView(
                            viewModel.filterCommerce ? "暂无符合条件的动态" : "暂无动态",
                            systemImage: "rectangle.stack"
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else if isRegular {
                    DynamicsRegularList(
                        viewModel: viewModel,
                        currentMid: currentMid,
                        onSelectAuthor: onSelectAuthor,
                        onSelectVideo: onSelectVideo,
                        onOpenDetail: onOpenDetail,
                        onRepost: onRepost,
                        onRequestDelete: onRequestDelete
                    )
                } else {
                    DynamicsCompactList(
                        viewModel: viewModel,
                        currentMid: currentMid,
                        onSelectAuthor: onSelectAuthor,
                        onSelectVideo: onSelectVideo,
                        onSelectUP: handlePortalTap,
                        onOpenDetail: onOpenDetail,
                        onRepost: onRepost,
                        onRequestDelete: onRequestDelete
                    )
                }
            }
        }
    }

    private func handlePortalTap(_ up: DynamicPortalUP) {
        if up.isLive, let roomId = up.roomId {
            onSelectLive(roomId)
        } else {
            viewModel.selectedPortalMid = (viewModel.selectedPortalMid == up.mid) ? nil : up.mid
        }
    }
}

private struct DynamicsRegularList: View {
    let viewModel: DynamicsViewModel
    let currentMid: Int64?
    let onSelectAuthor: (Int64) -> Void
    let onSelectVideo: (VideoCard) -> Void
    let onOpenDetail: (DynamicPost) -> Void
    let onRepost: (DynamicPost) -> Void
    let onRequestDelete: (DynamicPost) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(viewModel.visibleItems) { post in
                    DynamicPostRow(
                        post: post,
                        canDelete: currentMid != nil && post.authorMid == currentMid,
                        onSelectAuthor: onSelectAuthor,
                        onSelectVideo: onSelectVideo,
                        onOpenDetail: onOpenDetail,
                        onToggleLike: { target in Task { await viewModel.toggleLike(target) } },
                        onRepost: onRepost,
                        onRequestDelete: onRequestDelete
                    )
                    .contentCard(padding: 14)
                    .onAppear {
                        if post.id == viewModel.visibleItems.last?.id {
                            Task { await viewModel.loadMore() }
                        }
                    }
                }

                DynamicsLoadMoreFooter(
                    isLoadingMore: viewModel.isLoadingMore,
                    loadMoreError: viewModel.loadMoreError,
                    onRetry: { Task { await viewModel.loadMore() } }
                )
            }
            .padding(.horizontal, AppMetrics.regularPageMargin)
            .readableColumn()
            .padding(.vertical, 12)
        }
        .scrollEdgeEffectStyle(.soft, for: .all)
        .refreshable {
            await viewModel.loadPortalIfNeeded(force: true)
            await viewModel.reload()
        }
    }
}

private struct DynamicsCompactList: View {
    let viewModel: DynamicsViewModel
    let currentMid: Int64?
    let onSelectAuthor: (Int64) -> Void
    let onSelectVideo: (VideoCard) -> Void
    let onSelectUP: (DynamicPortalUP) -> Void
    let onOpenDetail: (DynamicPost) -> Void
    let onRepost: (DynamicPost) -> Void
    let onRequestDelete: (DynamicPost) -> Void

    var body: some View {
        List {
            if !viewModel.visiblePortalUPs.isEmpty {
                DynamicPortalStrip(
                    portalUPs: viewModel.visiblePortalUPs,
                    selectedPortalMid: viewModel.selectedPortalMid,
                    horizontalPadding: AppMetrics.pageMargin,
                    onSelectAll: { viewModel.selectedPortalMid = nil },
                    onSelectUP: onSelectUP
                )
                .listRowInsets(EdgeInsets(top: 10, leading: 0, bottom: 10, trailing: 0))
                .listRowSeparator(.visible)
            }

            ForEach(viewModel.visibleItems) { post in
                DynamicPostRow(
                    post: post,
                    canDelete: currentMid != nil && post.authorMid == currentMid,
                    onSelectAuthor: onSelectAuthor,
                    onSelectVideo: onSelectVideo,
                    onOpenDetail: onOpenDetail,
                    onToggleLike: { target in Task { await viewModel.toggleLike(target) } },
                    onRepost: onRepost,
                    onRequestDelete: onRequestDelete
                )
                .onAppear {
                    if post.id == viewModel.visibleItems.last?.id {
                        Task { await viewModel.loadMore() }
                    }
                }
            }

            if viewModel.isLoadingMore || viewModel.loadMoreError != nil {
                DynamicsLoadMoreFooter(
                    isLoadingMore: viewModel.isLoadingMore,
                    loadMoreError: viewModel.loadMoreError,
                    onRetry: { Task { await viewModel.loadMore() } }
                )
                .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .refreshable {
            await viewModel.loadPortalIfNeeded(force: true)
            await viewModel.reload()
        }
    }
}

private struct DynamicsLoadMoreFooter: View {
    let isLoadingMore: Bool
    let loadMoreError: String?
    let onRetry: () -> Void

    var body: some View {
        if isLoadingMore {
            HStack {
                Spacer()
                ProgressView()
                Spacer()
            }
            .padding(.vertical, 12)
        } else if let loadMoreError {
            VStack(spacing: 8) {
                Text(loadMoreError)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("重试加载", action: onRetry)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
    }
}

struct DynamicPostRow: View {
    let post: DynamicPost
    var canDelete: Bool = false
    var onSelectAuthor: ((Int64) -> Void)? = nil
    var onSelectVideo: ((VideoCard) -> Void)? = nil
    var onOpenDetail: ((DynamicPost) -> Void)? = nil
    var onToggleLike: ((DynamicPost) -> Void)? = nil
    var onRepost: ((DynamicPost) -> Void)? = nil
    var onRequestDelete: ((DynamicPost) -> Void)? = nil
    var allowsAuthorNavigation: Bool = true
    var showsVideoAuthor: Bool = true

    @State private var previewImageURL: IdentifiableURL?
    @Namespace private var imageNamespace

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DynamicPostAuthorHeader(
                authorMid: post.authorMid,
                authorName: post.authorName,
                authorAvatar: post.authorAvatar,
                pubTimeText: post.pubTimeText,
                allowsAuthorNavigation: allowsAuthorNavigation,
                onSelectAuthor: onSelectAuthor
            )

            if !post.text.isEmpty {
                DynamicPostBodyText(
                    text: post.text,
                    post: post,
                    onOpenDetail: onOpenDetail
                )
            }

            if post.hasReadableArticle {
                DynamicArticleCard(
                    title: post.articleTitle ?? "查看专栏全文",
                    summary: nil,
                    coverURL: post.pictures.first,
                    opusID: post.opusID,
                    articleID: post.articleID
                )
            }

            if let video = post.video {
                DynamicPostVideoAttachment(
                    video: video,
                    showAuthor: showsVideoAuthor,
                    onSelectVideo: onSelectVideo
                )
            }

            if let orig = post.orig {
                DynamicPostOrigCard(
                    orig: orig,
                    onSelectVideo: onSelectVideo
                )
            }

            if !post.pictures.isEmpty && !post.hasReadableArticle {
                DynamicPostPictureStrip(
                    pictures: DynamicPictureItem.make(from: post.pictures),
                    namespace: imageNamespace,
                    onSelectImage: { previewImageURL = IdentifiableURL(url: $0) }
                )
            }

            DynamicPostActionBar(
                post: post,
                canDelete: canDelete,
                onToggleLike: onToggleLike,
                onOpenDetail: onOpenDetail,
                onRepost: onRepost,
                onRequestDelete: onRequestDelete
            )
        }
        .padding(.vertical, 4)
        .fullScreenCover(item: $previewImageURL) { item in
            CommentImagePreview(url: item.url)
                .navigationTransition(.zoom(sourceID: item.url, in: imageNamespace))
        }
    }

    static func fullResolutionURL(_ url: URL) -> URL {
        let raw = url.absoluteString
        guard let atIndex = raw.lastIndex(of: "@") else { return url }
        let stripped = String(raw[..<atIndex])
        return URL(string: stripped) ?? url
    }
}

private struct DynamicPostAuthorHeader: View {
    let authorMid: Int64?
    let authorName: String
    let authorAvatar: URL?
    let pubTimeText: String
    let allowsAuthorNavigation: Bool
    let onSelectAuthor: ((Int64) -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            if allowsAuthorNavigation, let mid = authorMid {
                if let onSelectAuthor {
                    Button {
                        onSelectAuthor(mid)
                    } label: {
                        DynamicPostAuthorIdentity(
                            authorName: authorName,
                            authorAvatar: authorAvatar,
                            pubTimeText: pubTimeText
                        )
                    }
                    .buttonStyle(.plain)
                } else {
                    NavigationLink {
                        UserProfileView(mid: mid)
                    } label: {
                        DynamicPostAuthorIdentity(
                            authorName: authorName,
                            authorAvatar: authorAvatar,
                            pubTimeText: pubTimeText
                        )
                    }
                    .buttonStyle(.plain)
                }
            } else {
                DynamicPostAuthorIdentity(
                    authorName: authorName,
                    authorAvatar: authorAvatar,
                    pubTimeText: pubTimeText
                )
            }
            Spacer(minLength: 0)
        }
    }
}

private struct DynamicPostAuthorIdentity: View {
    let authorName: String
    let authorAvatar: URL?
    let pubTimeText: String

    var body: some View {
        HStack(spacing: 10) {
            RemoteImage(url: authorAvatar, targetPixelWidth: 96)
                .frame(width: 34, height: 34)
                .clipShape(Circle())
                .hairlineCircleBorder()

            VStack(alignment: .leading, spacing: 2) {
                Text(authorName)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if !pubTimeText.isEmpty {
                    Text(pubTimeText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }
}

private struct DynamicPostBodyText: View {
    let text: String
    let post: DynamicPost
    let onOpenDetail: ((DynamicPost) -> Void)?

    var body: some View {
        if let onOpenDetail {
            Button {
                onOpenDetail(post)
            } label: {
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink {
                DynamicDetailView(post: post)
            } label: {
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(.plain)
        }
    }
}

private struct DynamicPostVideoAttachment: View {
    let video: VideoCard
    let showAuthor: Bool
    let onSelectVideo: ((VideoCard) -> Void)?

    var body: some View {
        if let onSelectVideo {
            Button {
                onSelectVideo(video)
            } label: {
                RowVideoCard(video: video, showsAuthor: showAuthor)
            }
            .buttonStyle(.plain)
        } else {
            VideoLink(video: video) {
                RowVideoCard(video: video, showsAuthor: showAuthor)
            }
            .buttonStyle(.plain)
        }
    }
}

private struct DynamicPostOrigCard: View {
    let orig: DynamicOrigPost
    let onSelectVideo: ((VideoCard) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("@\(orig.authorName)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            if !orig.text.isEmpty {
                Text(orig.text)
                    .font(.footnote)
                    .foregroundStyle(.primary.opacity(0.88))
                    .lineLimit(4)
            }

            if orig.hasReadableArticle {
                DynamicArticleCard(
                    title: orig.articleTitle ?? "查看专栏全文",
                    summary: nil,
                    coverURL: orig.pictures.first,
                    opusID: orig.opusID,
                    articleID: orig.articleID
                )
            }

            if let origVideo = orig.video {
                DynamicPostVideoAttachment(
                    video: origVideo,
                    showAuthor: false,
                    onSelectVideo: onSelectVideo
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCard(
            cornerRadius: AppMetrics.compactRadius,
            padding: 10,
            backgroundColor: Color(uiColor: .tertiarySystemBackground)
        )
    }
}

private struct DynamicPostPictureStrip: View {
    let pictures: [DynamicPictureItem]
    let namespace: Namespace.ID
    let onSelectImage: (URL) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(pictures) { item in
                    Button {
                        onSelectImage(item.fullURL)
                    } label: {
                        RemoteImage(url: item.thumbURL, targetPixelWidth: 320)
                            .frame(width: 104, height: 104)
                            .clipShape(RoundedRectangle(cornerRadius: AppMetrics.compactRadius, style: .continuous))
                            .hairlineBorder(cornerRadius: AppMetrics.compactRadius)
                    }
                    .buttonStyle(.plain)
                    .matchedTransitionSource(id: item.fullURL, in: namespace)
                    .accessibilityLabel("查看动态图片")
                }
            }
        }
        .scrollIndicators(.hidden)
    }
}

private struct DynamicPostActionBar: View {
    let post: DynamicPost
    let canDelete: Bool
    let onToggleLike: ((DynamicPost) -> Void)?
    let onOpenDetail: ((DynamicPost) -> Void)?
    let onRepost: ((DynamicPost) -> Void)?
    let onRequestDelete: ((DynamicPost) -> Void)?

    var body: some View {
        HStack(spacing: 20) {
            if let onToggleLike {
                Button {
                    onToggleLike(post)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: post.isLiked ? "hand.thumbsup.fill" : "hand.thumbsup")
                            .symbolEffect(.bounce, value: post.isLiked)
                        Text(post.likeCount > 0 ? Formatters.count(post.likeCount) : "赞")
                            .contentTransition(.numericText())
                    }
                    .foregroundStyle(post.isLiked ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .sensoryFeedback(.impact(weight: .light), trigger: post.isLiked)
            } else if post.likeCount > 0 {
                CompactStatLabel(icon: "hand.thumbsup", text: Formatters.count(post.likeCount))
                    .foregroundStyle(.secondary)
            }

            if let onOpenDetail {
                Button {
                    onOpenDetail(post)
                } label: {
                    CompactStatLabel(
                        icon: "bubble.right",
                        text: post.commentCount > 0 ? Formatters.count(post.commentCount) : "评论"
                    )
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                NavigationLink {
                    DynamicDetailView(post: post)
                } label: {
                    CompactStatLabel(
                        icon: "bubble.right",
                        text: post.commentCount > 0 ? Formatters.count(post.commentCount) : "评论"
                    )
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if let onRepost {
                Button {
                    onRepost(post)
                } label: {
                    CompactStatLabel(
                        icon: "arrowshape.turn.up.right",
                        text: post.forwardCount > 0 ? Formatters.count(post.forwardCount) : "转发"
                    )
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else if post.forwardCount > 0 {
                CompactStatLabel(icon: "arrowshape.turn.up.right", text: Formatters.count(post.forwardCount))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            if canDelete, let onRequestDelete {
                Button(role: .destructive) {
                    onRequestDelete(post)
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                        .padding(.horizontal, 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("删除动态")
            }
        }
        .font(.caption.monospacedDigit())
    }
}

private struct DynamicPortalStrip: View {
    let portalUPs: [DynamicPortalUP]
    let selectedPortalMid: Int64?
    let horizontalPadding: CGFloat
    let onSelectAll: () -> Void
    let onSelectUP: (DynamicPortalUP) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 14) {
                Button(action: onSelectAll) {
                    VStack(spacing: 5) {
                        Image(systemName: "rectangle.stack.fill")
                            .font(.body)
                            .foregroundStyle(selectedPortalMid == nil ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                            .frame(width: 46, height: 46)
                            .background(
                                selectedPortalMid == nil
                                    ? AnyShapeStyle(.tint)
                                    : AnyShapeStyle(Color(uiColor: .secondarySystemFill)),
                                in: Circle()
                            )
                            .padding(2)
                        Text("全部")
                            .font(.caption2.weight(selectedPortalMid == nil ? .semibold : .regular))
                            .foregroundStyle(selectedPortalMid == nil ? .primary : .secondary)
                            .lineLimit(1)
                            .frame(width: 56)
                    }
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)

                ForEach(portalUPs) { up in
                    DynamicPortalUPButton(
                        up: up,
                        isSelected: selectedPortalMid == up.mid,
                        onTap: { onSelectUP(up) }
                    )
                }
            }
            .padding(.top, 2)
        }
        .scrollIndicators(.hidden)
        .contentMargins(.horizontal, horizontalPadding, for: .scrollContent)
    }
}

private struct DynamicPortalUPButton: View {
    let up: DynamicPortalUP
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 5) {
                ZStack(alignment: .topTrailing) {
                    RemoteImage(url: up.faceURL, targetPixelWidth: 96)
                        .frame(width: 46, height: 46)
                        .clipShape(Circle())
                        .padding(2)
                        .overlay {
                            Circle()
                                .strokeBorder(
                                    (up.isLive || isSelected) ? Color.accentColor : Color.primary.opacity(0.08),
                                    lineWidth: (up.isLive || isSelected) ? 2 : 0.5
                                )
                        }

                    if up.isLive {
                        Text("LIVE")
                            .font(.caption2.weight(.bold))
                            .scaleEffect(0.75)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.accentColor, in: Capsule())
                    } else if up.hasUpdate {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 8, height: 8)
                            .overlay {
                                Circle()
                                    .strokeBorder(Color(uiColor: .systemBackground), lineWidth: 1.5)
                            }
                            .offset(x: -1, y: 2)
                    }
                }

                Text(up.uname)
                    .font(.caption2.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
                    .frame(width: 56)
            }
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
    }
}
