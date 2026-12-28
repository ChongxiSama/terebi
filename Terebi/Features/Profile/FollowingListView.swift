import Foundation
import Observation
import SwiftUI

enum RelationListKind: String, Sendable {
    case following
    case followers
}

@MainActor
@Observable
final class FollowingViewModel {
    let mid: Int64
    let kind: RelationListKind
    private(set) var users: [FollowingUser] = []
    private(set) var state: LoadState = .idle
    private(set) var isLoadingMore = false
    private(set) var hasMore = true
    private(set) var loadMoreError: String?

    private var nextPage = 2
    private var hasLoadedOnce = false
    private var requestID = UUID()

    init(mid: Int64, kind: RelationListKind = .following) {
        self.mid = mid
        self.kind = kind
    }

    private func fetchPage(_ page: Int) async throws -> [FollowingUser] {
        switch kind {
        case .following: return try await BiliAPI.followings(mid: mid, page: page)
        case .followers: return try await BiliAPI.followers(mid: mid, page: page)
        }
    }

    func loadIfNeeded() async {
        guard !hasLoadedOnce else { return }
        await loadInitial()
    }

    func loadInitial() async {
        let id = UUID()
        let session = AuthStore.shared.sessionID
        requestID = id
        isLoadingMore = false
        state = .loading
        users = []
        loadMoreError = nil
        do {
            let list = try await fetchPage(1)
            guard requestID == id, AuthStore.shared.sessionID == session else { return }
            try Task.checkCancellation()
            var seen = Set<Int64>()
            users = list.filter { seen.insert($0.id).inserted }
            nextPage = 2
            hasMore = !list.isEmpty
            hasLoadedOnce = true
            state = .loaded
        } catch {
            guard requestID == id, AuthStore.shared.sessionID == session else { return }
            state = Task.isCancelled ? .idle : .failed(error.localizedDescription)
        }
    }

    func loadMore() async {
        guard state == .loaded, hasMore, !isLoadingMore else { return }
        let id = requestID
        let session = AuthStore.shared.sessionID
        isLoadingMore = true
        loadMoreError = nil
        defer {
            if requestID == id { isLoadingMore = false }
        }

        do {
            let list = try await fetchPage(nextPage)
            guard requestID == id, AuthStore.shared.sessionID == session else { return }
            try Task.checkCancellation()
            nextPage += 1
            var existing = Set(users.map(\.id))
            let fresh = list.filter { existing.insert($0.id).inserted }
            users.append(contentsOf: fresh)
            hasMore = !fresh.isEmpty
        } catch {
            guard requestID == id, AuthStore.shared.sessionID == session, !Task.isCancelled else { return }
            loadMoreError = error.localizedDescription
        }
    }

    func unfollow(_ user: FollowingUser) async throws {
        guard kind == .following, AuthStore.shared.profile?.mid == mid else {
            throw APIError.server(code: -403, message: "仅支持管理自己的关注")
        }
        let session = AuthStore.shared.sessionID
        try await BiliAPI.setFollowing(mid: user.mid, following: false)
        guard AuthStore.shared.sessionID == session else { throw CancellationError() }
        requestID = UUID()
        isLoadingMore = false
        users.removeAll { $0.id == user.id }
    }
}

struct FollowingListView: View {
    let hidesTabBar: Bool

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(AuthStore.self) private var auth
    @State private var showLogin = false
    @State private var viewModel: FollowingViewModel
    @State private var errorText: String?
    @State private var selectedAuthorMid: Int64?
    @State private var unfollowTarget: FollowingUser?
    @State private var showUnfollowConfirm = false

    init(mid: Int64, hidesTabBar: Bool = true, kind: RelationListKind = .following) {
        self.hidesTabBar = hidesTabBar
        _viewModel = State(initialValue: FollowingViewModel(mid: mid, kind: kind))
    }

    private var canUnfollow: Bool {
        viewModel.kind == .following && auth.profile?.mid == viewModel.mid
    }

    private var title: String {
        let own = auth.profile?.mid == viewModel.mid
        return viewModel.kind == .followers ? (own ? "我的粉丝" : "粉丝列表") : (own ? "我的关注" : "关注列表")
    }

    var body: some View {
        Group {
            if viewModel.kind == .followers && !auth.isLoggedIn {
                ContentUnavailableView {
                    Label("登录后查看粉丝列表", systemImage: "person.2")
                } actions: {
                    Button("登录") { showLogin = true }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                FollowingListContent(
                    viewModel: viewModel,
                    isRegular: horizontalSizeClass == .regular,
                    canUnfollow: canUnfollow,
                    onSelectAuthor: { selectedAuthorMid = $0 },
                    onRequestUnfollow: { user in
                        unfollowTarget = user
                        showUnfollowConfirm = true
                    }
                )
            }
        }
        .navigationTitle(title)
        .toolbarVisibility(hidesTabBar ? .hidden : .automatic, for: .tabBar)
        .sheet(isPresented: $showLogin) { LoginView() }
        .navigationBarTitleDisplayMode(.inline)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .task(id: "\(auth.sessionID)-\(auth.isLoggedIn)") {
            guard viewModel.kind != .followers || auth.isLoggedIn else { return }
            await viewModel.loadInitial()
        }
        .errorAlert($errorText)
        .navigationDestination(item: $selectedAuthorMid) { mid in
            UserProfileView(mid: mid)
        }
        .confirmationDialog(
            "取消关注 \(unfollowTarget?.uname ?? "")？",
            isPresented: $showUnfollowConfirm,
            titleVisibility: .visible,
            presenting: unfollowTarget
        ) { user in
            Button("取消关注", role: .destructive) {
                unfollowTarget = nil
                Task {
                    do {
                        try await viewModel.unfollow(user)
                    } catch {
                        errorText = error.localizedDescription
                    }
                }
            }
            Button("保留关注", role: .cancel) {
                unfollowTarget = nil
            }
        }
    }
}

private struct FollowingListContent: View {
    let viewModel: FollowingViewModel
    let isRegular: Bool
    let canUnfollow: Bool
    let onSelectAuthor: (Int64) -> Void
    let onRequestUnfollow: (FollowingUser) -> Void

    var body: some View {
        if case .failed(let message) = viewModel.state, viewModel.users.isEmpty {
            ErrorStateView(message: message) {
                await viewModel.loadInitial()
            }
        } else if viewModel.users.isEmpty {
            if viewModel.state == .idle || viewModel.state.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(viewModel.kind == .followers ? "暂无可查看的粉丝" : "暂无可查看的关注", systemImage: "person.2")
            }
        } else if isRegular {
            ScrollView {
                LazyVGrid(columns: AppMetrics.userGridColumns(isRegular: true), spacing: 14) {
                    ForEach(viewModel.users) { user in
                        FollowingUserRow(
                            user: user,
                            onSelectAuthor: { onSelectAuthor(user.id) },
                            onRequestUnfollow: canUnfollow ? { onRequestUnfollow(user) } : nil
                        )
                        .padding(14)
                        .background(
                            Color(uiColor: .secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: AppMetrics.cardRadius, style: .continuous)
                        )
                        .hairlineBorder(cornerRadius: AppMetrics.cardRadius)
                        .onAppear {
                            if user.id == viewModel.users.last?.id, viewModel.loadMoreError == nil {
                                Task { await viewModel.loadMore() }
                            }
                        }
                    }
                }
                .padding(AppMetrics.regularPageMargin)

                FollowingLoadMoreFooter(
                    isLoadingMore: viewModel.isLoadingMore,
                    loadMoreError: viewModel.loadMoreError,
                    onRetry: { Task { await viewModel.loadMore() } }
                )
            }
            .background(Color(uiColor: .systemGroupedBackground))
        } else {
            List {
                ForEach(viewModel.users) { user in
                    FollowingUserRow(
                        user: user,
                        onSelectAuthor: { onSelectAuthor(user.id) },
                        onRequestUnfollow: canUnfollow ? { onRequestUnfollow(user) } : nil
                    )
                    .listRowInsets(EdgeInsets(top: 10, leading: AppMetrics.pageMargin, bottom: 10, trailing: AppMetrics.pageMargin))
                    .swipeActions(edge: .trailing) {
                        if canUnfollow {
                            Button("取消关注", role: .destructive) {
                                onRequestUnfollow(user)
                            }
                        }
                    }
                    .onAppear {
                        if user.id == viewModel.users.last?.id, viewModel.loadMoreError == nil {
                            Task { await viewModel.loadMore() }
                        }
                    }
                }

                FollowingLoadMoreFooter(
                    isLoadingMore: viewModel.isLoadingMore,
                    loadMoreError: viewModel.loadMoreError,
                    onRetry: { Task { await viewModel.loadMore() } }
                )
                .listRowSeparator(.hidden)
            }
            .listStyle(.plain)
        }
    }
}

private struct FollowingUserRow: View {
    let user: FollowingUser
    let onSelectAuthor: () -> Void
    let onRequestUnfollow: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onSelectAuthor) {
                HStack(spacing: 12) {
                    Group {
                        if let faceURL = user.faceURL {
                            RemoteImage(url: faceURL, targetPixelWidth: 96)
                        } else {
                            Color(uiColor: .tertiarySystemFill)
                                .overlay {
                                    Image(systemName: "person.fill")
                                        .foregroundStyle(.secondary)
                                }
                        }
                    }
                    .frame(width: 44, height: 44)
                    .clipShape(Circle())
                    .hairlineCircleBorder()

                    VStack(alignment: .leading, spacing: 3) {
                        Text(user.uname)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if let sign = user.sign, !sign.isEmpty {
                            Text(sign)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)

            if let onRequestUnfollow {
                Button("已关注", action: onRequestUnfollow)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .tint(.secondary)
            }
        }
    }
}

private struct FollowingLoadMoreFooter: View {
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
            .padding(.vertical, 10)
        }
    }
}
