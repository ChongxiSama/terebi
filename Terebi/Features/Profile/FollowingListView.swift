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
    private(set) var groups: [FollowGroup] = []
    private(set) var selectedGroupID: Int64?
    private(set) var isLoadingGroups = false
    private(set) var groupLoadError: String?

    private var nextPage = 2
    private var hasLoadedOnce = false
    private var requestID = UUID()
    private var groupRequestID = UUID()

    init(mid: Int64, kind: RelationListKind = .following) {
        self.mid = mid
        self.kind = kind
    }

    private var canManageOwnFollowing: Bool {
        kind == .following && AuthStore.shared.profile?.mid == mid
    }

    private func fetchPage(_ page: Int) async throws -> [FollowingUser] {
        switch kind {
        case .following:
            if let selectedGroupID {
                return try await BiliAPI.followGroupUsers(tagID: selectedGroupID, page: page)
            }
            return try await BiliAPI.followings(mid: mid, page: page)
        case .followers:
            return try await BiliAPI.followers(mid: mid, page: page)
        }
    }

    func loadIfNeeded() async {
        guard !hasLoadedOnce else { return }
        await loadInitial()
    }

    func loadGroups() async {
        guard canManageOwnFollowing else {
            groups = []
            selectedGroupID = nil
            groupLoadError = nil
            return
        }
        let id = UUID()
        let session = AuthStore.shared.sessionID
        groupRequestID = id
        isLoadingGroups = true
        groupLoadError = nil
        defer {
            if groupRequestID == id { isLoadingGroups = false }
        }
        do {
            let list = try await BiliAPI.followGroups()
            guard groupRequestID == id, AuthStore.shared.sessionID == session else { return }
            groups = list
            if let current = selectedGroupID, !list.contains(where: { $0.tagid == current }) {
                selectedGroupID = nil
                await loadInitial()
            }
        } catch {
            guard groupRequestID == id, AuthStore.shared.sessionID == session else { return }
            if !Task.isCancelled {
                groupLoadError = error.localizedDescription
            }
        }
    }

    func fetchGroupIDs(for user: FollowingUser) async throws -> [Int64] {
        guard canManageOwnFollowing else {
            throw APIError.server(code: -403, message: "仅支持管理自己的关注分组")
        }
        let session = AuthStore.shared.sessionID
        let ids = try await BiliAPI.followUserGroupIDs(fid: user.mid)
        guard AuthStore.shared.sessionID == session else { throw CancellationError() }
        return ids
    }

    func selectGroup(_ tagID: Int64?) async {
        guard selectedGroupID != tagID else { return }
        selectedGroupID = tagID
        await loadInitial()
    }

    func createGroup(name: String) async throws {
        guard canManageOwnFollowing else {
            throw APIError.server(code: -403, message: "仅支持管理自己的关注分组")
        }
        let session = AuthStore.shared.sessionID
        _ = try await BiliAPI.createFollowGroup(name: name)
        guard AuthStore.shared.sessionID == session else { throw CancellationError() }
        await loadGroups()
    }

    func renameGroup(_ group: FollowGroup, name: String) async throws {
        guard canManageOwnFollowing else {
            throw APIError.server(code: -403, message: "仅支持管理自己的关注分组")
        }
        let session = AuthStore.shared.sessionID
        try await BiliAPI.renameFollowGroup(tagID: group.tagid, name: name)
        guard AuthStore.shared.sessionID == session else { throw CancellationError() }
        await loadGroups()
    }

    func deleteGroup(_ group: FollowGroup) async throws {
        guard canManageOwnFollowing else {
            throw APIError.server(code: -403, message: "仅支持管理自己的关注分组")
        }
        let session = AuthStore.shared.sessionID
        try await BiliAPI.deleteFollowGroup(tagID: group.tagid)
        guard AuthStore.shared.sessionID == session else { throw CancellationError() }
        if selectedGroupID == group.tagid {
            selectedGroupID = nil
            await loadInitial()
        }
        await loadGroups()
    }

    func assignGroups(for user: FollowingUser, tagIDs: [Int64]) async throws {
        guard canManageOwnFollowing else {
            throw APIError.server(code: -403, message: "仅支持管理自己的关注分组")
        }
        let session = AuthStore.shared.sessionID
        try await BiliAPI.assignFollowGroups(fids: [user.mid], tagIDs: tagIDs)
        guard AuthStore.shared.sessionID == session else { throw CancellationError() }
        if let selectedGroupID, !tagIDs.contains(selectedGroupID) {
            users.removeAll { $0.id == user.id }
        }
        await loadGroups()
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
        guard canManageOwnFollowing else {
            throw APIError.server(code: -403, message: "仅支持管理自己的关注")
        }
        let session = AuthStore.shared.sessionID
        try await BiliAPI.setFollowing(mid: user.mid, following: false)
        guard AuthStore.shared.sessionID == session else { throw CancellationError() }
        requestID = UUID()
        isLoadingMore = false
        users.removeAll { $0.id == user.id }
        await loadGroups()
    }
}

struct FollowingListView: View {
    let hidesTabBar: Bool

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(AuthStore.self) private var auth
    @State private var showLogin = false
    @State private var viewModel: FollowingViewModel
    @State private var errorText: String?
    @State private var toastMessage: String?
    @State private var selectedAuthorMid: Int64?
    @State private var unfollowTarget: FollowingUser?
    @State private var showUnfollowConfirm = false
    @State private var showGroupManager = false
    @State private var assignRequest: AssignFollowGroupsRequest?
    @State private var assignLoadRequestID = UUID()
    @State private var isLoadingAssignGroups = false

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
                VStack(spacing: 0) {
                    if canUnfollow && !viewModel.groups.isEmpty {
                        FollowGroupFilterBar(
                            groups: viewModel.groups,
                            selectedGroupID: viewModel.selectedGroupID,
                            onSelect: { tagID in
                                Task { await viewModel.selectGroup(tagID) }
                            }
                        )
                        Divider()
                    }

                    FollowingListContent(
                        viewModel: viewModel,
                        isRegular: horizontalSizeClass == .regular,
                        canUnfollow: canUnfollow,
                        onSelectAuthor: { selectedAuthorMid = $0 },
                        onRequestUnfollow: { user in
                            unfollowTarget = user
                            showUnfollowConfirm = true
                        },
                        onRequestAssignGroups: { user in
                            requestAssignGroups(for: user)
                        }
                    )
                }
            }
        }
        .navigationTitle(title)
        .toolbarVisibility(hidesTabBar ? .hidden : .automatic, for: .tabBar)
        .toolbar {
            if canUnfollow {
                ToolbarItem(placement: .topBarTrailing) {
                    if isLoadingAssignGroups {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Button("管理分组") {
                            showGroupManager = true
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showLogin) { LoginView() }
        .sheet(isPresented: $showGroupManager) {
            FollowGroupManagerSheet(viewModel: viewModel)
        }
        .sheet(item: $assignRequest) { request in
            AssignFollowGroupsSheet(
                user: request.user,
                groups: viewModel.groups.filter { $0.tagid != 0 },
                initialTagIDs: request.initialTagIDs,
                onSave: { tagIDs in
                    try await viewModel.assignGroups(for: request.user, tagIDs: tagIDs)
                    toastMessage = "已更新 \(request.user.uname) 的分组"
                }
            )
        }
        .navigationBarTitleDisplayMode(.inline)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .task(id: "\(auth.sessionID)-\(auth.isLoggedIn)") {
            guard viewModel.kind != .followers || auth.isLoggedIn else { return }
            async let listTask: Void = viewModel.loadInitial()
            async let groupsTask: Void = viewModel.loadGroups()
            _ = await (listTask, groupsTask)
        }
        .toast($toastMessage)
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

    private func requestAssignGroups(for user: FollowingUser) {
        let id = UUID()
        assignLoadRequestID = id
        isLoadingAssignGroups = true
        Task {
            defer {
                if assignLoadRequestID == id { isLoadingAssignGroups = false }
            }
            do {
                let tagIDs = try await viewModel.fetchGroupIDs(for: user)
                guard assignLoadRequestID == id else { return }
                assignRequest = AssignFollowGroupsRequest(user: user, initialTagIDs: tagIDs)
            } catch is CancellationError {
                return
            } catch {
                guard assignLoadRequestID == id, !Task.isCancelled else { return }
                errorText = error.localizedDescription
            }
        }
    }
}

private struct AssignFollowGroupsRequest: Identifiable {
    let user: FollowingUser
    let initialTagIDs: [Int64]
    var id: Int64 { user.id }
}

private struct FollowGroupFilterBar: View {
    let groups: [FollowGroup]
    let selectedGroupID: Int64?
    let onSelect: (Int64?) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                FollowGroupChip(
                    title: "全部",
                    count: nil,
                    isSelected: selectedGroupID == nil,
                    action: { onSelect(nil) }
                )

                ForEach(groups) { group in
                    FollowGroupChip(
                        title: group.name,
                        count: group.count,
                        isSelected: selectedGroupID == group.tagid,
                        action: { onSelect(group.tagid) }
                    )
                }
            }
            .padding(.horizontal, AppMetrics.pageMargin)
            .padding(.vertical, 8)
        }
        .background(Color(uiColor: .systemBackground))
    }
}

private struct FollowGroupChip: View {
    let title: String
    let count: Int?
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                if let count {
                    Text("\(count)")
                        .font(.caption.monospacedDigit())
                        .opacity(isSelected ? 0.9 : 0.65)
                }
            }
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                isSelected ? Color.biliPink : Color(uiColor: .tertiarySystemFill),
                in: Capsule()
            )
        }
        .buttonStyle(.plain)
    }
}

private struct FollowGroupManagerSheet: View {
    let viewModel: FollowingViewModel

    @Environment(\.dismiss) private var dismiss
    @State private var newGroupName = ""
    @State private var isSubmitting = false
    @State private var errorText: String?
    @State private var renameTarget: FollowGroup?
    @State private var showRenameAlert = false
    @State private var renameDraft = ""
    @State private var deleteTarget: FollowGroup?
    @State private var showDeleteConfirm = false

    private var customGroups: [FollowGroup] {
        viewModel.groups.filter { $0.tagid > 0 }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("新建分组") {
                    HStack(spacing: 8) {
                        TextField("输入分组名称（最多16字）", text: $newGroupName)
                            .submitLabel(.done)
                            .onSubmit {
                                Task { await createGroup() }
                            }
                        Button("创建") {
                            Task { await createGroup() }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(isSubmitting || newGroupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                Section {
                    if let error = viewModel.groupLoadError, viewModel.groups.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(error)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Button("重试") {
                                Task { await viewModel.loadGroups() }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    } else if customGroups.isEmpty {
                        Text("暂无自定义分组")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(customGroups) { group in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(group.name)
                                        .font(.subheadline.weight(.medium))
                                    Text("\(group.count) 人")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("重命名") {
                                    renameDraft = group.name
                                    renameTarget = group
                                    showRenameAlert = true
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .swipeActions(edge: .trailing) {
                                Button("删除", role: .destructive) {
                                    deleteTarget = group
                                    showDeleteConfirm = true
                                }
                            }
                        }
                    }
                } header: {
                    Text("自定义分组")
                } footer: {
                    Text("系统默认分组与特别关注暂不支持重命名或删除。")
                }
            }
            .navigationTitle("管理分组")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .disabled(isSubmitting)
                }
            }
            .interactiveDismissDisabled(isSubmitting)
            .errorAlert($errorText)
            .alert("重命名分组", isPresented: $showRenameAlert, presenting: renameTarget) { target in
                TextField("分组名称", text: $renameDraft)
                Button("取消", role: .cancel) { renameTarget = nil }
                Button("保存") {
                    let name = renameDraft
                    renameTarget = nil
                    Task { await renameGroup(target, name: name) }
                }
            }
            .confirmationDialog(
                "删除分组“\(deleteTarget?.name ?? "")”？",
                isPresented: $showDeleteConfirm,
                titleVisibility: .visible,
                presenting: deleteTarget
            ) { group in
                Button("删除分组", role: .destructive) {
                    deleteTarget = nil
                    Task { await deleteGroup(group) }
                }
                Button("取消", role: .cancel) {
                    deleteTarget = nil
                }
            } message: { _ in
                Text("分组内的 UP 主不会被取消关注，仅会移回默认分组。")
            }
        }
    }

    private func createGroup() async {
        let name = newGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            try await viewModel.createGroup(name: name)
            newGroupName = ""
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func renameGroup(_ group: FollowGroup, name: String) async {
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            try await viewModel.renameGroup(group, name: name)
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func deleteGroup(_ group: FollowGroup) async {
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            try await viewModel.deleteGroup(group)
        } catch {
            errorText = error.localizedDescription
        }
    }
}

private struct AssignFollowGroupsSheet: View {
    let user: FollowingUser
    let groups: [FollowGroup]
    let onSave: ([Int64]) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedIDs: Set<Int64>
    @State private var isSaving = false
    @State private var errorText: String?

    init(
        user: FollowingUser,
        groups: [FollowGroup],
        initialTagIDs: [Int64],
        onSave: @escaping ([Int64]) async throws -> Void
    ) {
        self.user = user
        self.groups = groups
        self.onSave = onSave
        _selectedIDs = State(initialValue: Set(initialTagIDs))
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if groups.isEmpty {
                        Text("暂无可选分组，请先在“管理分组”中创建。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(groups) { group in
                            let isSelected = selectedIDs.contains(group.tagid)
                            Button {
                                if isSelected {
                                    selectedIDs.remove(group.tagid)
                                } else {
                                    selectedIDs.insert(group.tagid)
                                }
                            } label: {
                                HStack {
                                    Text(group.name)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if isSelected {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(Color.biliPink)
                                            .fontWeight(.semibold)
                                    }
                                }
                            }
                        }
                    }
                } header: {
                    Text("为 \(user.uname) 设置分组")
                } footer: {
                    Text("未选择任何分组时，将归入默认分组。")
                }
            }
            .navigationTitle("设置分组")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        Task { await save() }
                    }
                    .disabled(isSaving)
                }
            }
            .errorAlert($errorText)
        }
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        do {
            try await onSave(Array(selectedIDs))
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}

private struct FollowingListContent: View {
    let viewModel: FollowingViewModel
    let isRegular: Bool
    let canUnfollow: Bool
    let onSelectAuthor: (Int64) -> Void
    let onRequestUnfollow: (FollowingUser) -> Void
    let onRequestAssignGroups: (FollowingUser) -> Void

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
                        .contextMenu {
                            if canUnfollow {
                                Button {
                                    onRequestAssignGroups(user)
                                } label: {
                                    Label("设置分组", systemImage: "folder")
                                }
                                Button(role: .destructive) {
                                    onRequestUnfollow(user)
                                } label: {
                                    Label("取消关注", systemImage: "person.badge.minus")
                                }
                            }
                        }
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
                    .contextMenu {
                        if canUnfollow {
                            Button {
                                onRequestAssignGroups(user)
                            } label: {
                                Label("设置分组", systemImage: "folder")
                            }
                            Button(role: .destructive) {
                                onRequestUnfollow(user)
                            } label: {
                                Label("取消关注", systemImage: "person.badge.minus")
                            }
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        if canUnfollow {
                            Button("取消关注", role: .destructive) {
                                onRequestUnfollow(user)
                            }
                            Button("分组") {
                                onRequestAssignGroups(user)
                            }
                            .tint(Color.biliPink)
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
