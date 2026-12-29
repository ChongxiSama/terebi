import SwiftUI

struct BlocklistView: View {
    var hidesTabBar: Bool = true
    @Environment(AuthStore.self) private var auth
    @State private var store = BlocklistStore.shared
    @State private var danmakuFilters: [DanmakuFilterRule] = []
    @State private var isLoadingDanmakuFilters = false
    @State private var danmakuFilterError: String?
    @State private var filterRequestID = UUID()
    @State private var showAddFilterSheet = false
    @State private var selectedAuthorMid: Int64?
    @State private var toastMessage: String?
    @State private var errorText: String?
    @State private var actionHapticTick = 0

    var body: some View {
        BlocklistContent(
            isLoggedIn: auth.isLoggedIn,
            isSyncing: store.isSyncing,
            lastSyncError: store.lastSyncError,
            blockedUsers: store.blockedUsers,
            mutedAuthors: store.mutedAuthors,
            danmakuFilters: danmakuFilters,
            isLoadingDanmakuFilters: isLoadingDanmakuFilters,
            danmakuFilterError: danmakuFilterError,
            onSelectAuthor: { selectedAuthorMid = $0 },
            onUnblock: { user in
                Task { await unblock(user) }
            },
            onUnmute: { author in
                store.unmuteAuthor(mid: author.mid)
                actionHapticTick += 1
                toastMessage = "已恢复推荐 \(author.name)"
            },
            onAddDanmakuFilter: {
                showAddFilterSheet = true
            },
            onDeleteDanmakuFilter: { rule in
                Task { await deleteDanmakuFilter(rule) }
            },
            onRefresh: {
                async let blocklistTask: Void = store.syncIfLoggedIn()
                async let filtersTask: Void = loadDanmakuFiltersIfLoggedIn()
                _ = await (blocklistTask, filtersTask)
            }
        )
        .navigationTitle("屏蔽与黑名单")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(hidesTabBar ? .hidden : .automatic, for: .tabBar)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .task {
            async let blocklistTask: Void = store.syncIfLoggedIn()
            async let filtersTask: Void = loadDanmakuFiltersIfLoggedIn()
            _ = await (blocklistTask, filtersTask)
        }
        .onChange(of: auth.isLoggedIn) { _, loggedIn in
            if loggedIn {
                Task {
                    async let blocklistTask: Void = store.syncIfLoggedIn()
                    async let filtersTask: Void = loadDanmakuFiltersIfLoggedIn()
                    _ = await (blocklistTask, filtersTask)
                }
            } else {
                store.clearSessionOnLogout()
                filterRequestID = UUID()
                danmakuFilters = []
                danmakuFilterError = nil
                isLoadingDanmakuFilters = false
            }
        }
        .sheet(isPresented: $showAddFilterSheet) {
            AddDanmakuFilterSheet { type, filter in
                let session = auth.sessionID
                let rule = try await BiliAPI.addDanmakuFilter(type: type, filter: filter)
                guard auth.sessionID == session else { return }
                danmakuFilters.removeAll { $0.id == rule.id }
                danmakuFilters.insert(rule, at: 0)
                actionHapticTick += 1
                toastMessage = "已添加弹幕屏蔽词"
            }
        }
        .navigationDestination(item: $selectedAuthorMid) { mid in
            UserProfileView(mid: mid)
        }
        .toast($toastMessage)
        .errorAlert($errorText)
        .sensoryFeedback(.success, trigger: actionHapticTick)
    }

    private func unblock(_ user: FollowingUser) async {
        do {
            try await store.unblock(mid: user.mid)
            actionHapticTick += 1
            toastMessage = "已将 \(user.uname) 移出黑名单"
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func loadDanmakuFiltersIfLoggedIn() async {
        guard auth.isLoggedIn else {
            danmakuFilters = []
            danmakuFilterError = nil
            return
        }
        let id = UUID()
        let session = auth.sessionID
        filterRequestID = id
        isLoadingDanmakuFilters = true
        danmakuFilterError = nil
        defer {
            if filterRequestID == id { isLoadingDanmakuFilters = false }
        }
        do {
            let rules = try await BiliAPI.danmakuFilters()
            guard filterRequestID == id, auth.sessionID == session else { return }
            danmakuFilters = rules
        } catch {
            guard filterRequestID == id, auth.sessionID == session, !Task.isCancelled else { return }
            danmakuFilterError = error.localizedDescription
        }
    }

    private func deleteDanmakuFilter(_ rule: DanmakuFilterRule) async {
        let session = auth.sessionID
        do {
            try await BiliAPI.deleteDanmakuFilter(id: rule.id)
            guard auth.sessionID == session else { return }
            danmakuFilters.removeAll { $0.id == rule.id }
            actionHapticTick += 1
            toastMessage = "已删除屏蔽规则"
        } catch {
            guard auth.sessionID == session else { return }
            errorText = error.localizedDescription
        }
    }
}

private struct BlocklistContent: View {
    let isLoggedIn: Bool
    let isSyncing: Bool
    let lastSyncError: String?
    let blockedUsers: [FollowingUser]
    let mutedAuthors: [MutedAuthor]
    let danmakuFilters: [DanmakuFilterRule]
    let isLoadingDanmakuFilters: Bool
    let danmakuFilterError: String?
    let onSelectAuthor: (Int64) -> Void
    let onUnblock: (FollowingUser) -> Void
    let onUnmute: (MutedAuthor) -> Void
    let onAddDanmakuFilter: () -> Void
    let onDeleteDanmakuFilter: (DanmakuFilterRule) -> Void
    let onRefresh: () async -> Void

    var body: some View {
        if !isLoggedIn && mutedAuthors.isEmpty {
            ContentUnavailableView {
                Label("暂无屏蔽内容", systemImage: "hand.raised")
            } description: {
                Text("不再推荐的 UP 主会显示在这里，登录后可同步账号黑名单与云端弹幕屏蔽词")
            }
        } else {
            List {
                if isLoggedIn {
                    Section {
                        if isSyncing && blockedUsers.isEmpty {
                            HStack {
                                Spacer()
                                ProgressView()
                                Spacer()
                            }
                        } else if blockedUsers.isEmpty {
                            Text("当前账号黑名单为空")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(blockedUsers) { user in
                                BlockedUserRow(
                                    name: user.uname,
                                    sign: user.sign,
                                    faceURL: user.faceURL,
                                    onSelect: { onSelectAuthor(user.mid) },
                                    onUnblock: { onUnblock(user) }
                                )
                                .swipeActions(edge: .trailing) {
                                    Button("移出黑名单", role: .destructive) {
                                        onUnblock(user)
                                    }
                                }
                            }
                        }
                    } header: {
                        Text("账号黑名单")
                    } footer: {
                        if let lastSyncError {
                            Text("同步失败：\(lastSyncError)")
                        } else {
                            Text("已拉黑的 UP 主不会出现在首页推荐流中，此列表与 B 站账号同步。")
                        }
                    }

                    Section {
                        Button(action: onAddDanmakuFilter) {
                            Label("添加屏蔽词", systemImage: "plus.circle")
                        }

                        if isLoadingDanmakuFilters && danmakuFilters.isEmpty {
                            HStack {
                                Spacer()
                                ProgressView()
                                Spacer()
                            }
                        } else if danmakuFilters.isEmpty {
                            Text("暂无云端弹幕屏蔽词")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(danmakuFilters) { rule in
                                DanmakuFilterRow(rule: rule)
                                    .swipeActions(edge: .trailing) {
                                        Button("删除", role: .destructive) {
                                            onDeleteDanmakuFilter(rule)
                                        }
                                    }
                            }
                        }
                    } header: {
                        Text("云端弹幕屏蔽词")
                    } footer: {
                        if let danmakuFilterError {
                            Text("同步失败：\(danmakuFilterError)")
                        } else {
                            Text("与 B 站账号同步，支持关键词、正则和用户哈希。")
                        }
                    }
                }

                if !mutedAuthors.isEmpty {
                    Section {
                        ForEach(mutedAuthors) { author in
                            MutedAuthorRow(
                                name: author.name,
                                mid: author.mid,
                                faceURL: author.faceURL,
                                onSelect: { onSelectAuthor(author.mid) },
                                onRestore: { onUnmute(author) }
                            )
                            .swipeActions(edge: .trailing) {
                                Button("恢复推荐") {
                                    onUnmute(author)
                                }
                                .tint(Color.biliPink)
                            }
                        }
                    } header: {
                        Text("不再推荐的 UP 主")
                    } footer: {
                        Text("仅在本机生效，隐藏其出现在首页推荐中的视频。")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .refreshable {
                await onRefresh()
            }
        }
    }
}

private struct DanmakuFilterRow: View {
    let rule: DanmakuFilterRule

    private var typeTitle: String {
        switch rule.filterType {
        case .keyword: "关键词"
        case .regex: "正则"
        case .userHash: "用户哈希"
        case nil: "未知"
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(rule.filter)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .lineLimit(2)

            Spacer(minLength: 8)

            Text(typeTitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
        }
    }
}

private struct AddDanmakuFilterSheet: View {
    let onAdd: (DanmakuFilterType, String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedType: DanmakuFilterType = .keyword
    @State private var filterText = ""
    @State private var isSubmitting = false
    @State private var errorText: String?

    private var placeholder: String {
        switch selectedType {
        case .keyword: "输入要屏蔽的关键词"
        case .regex: "输入正则表达式"
        case .userHash: "输入用户哈希"
        }
    }

    private var trimmedFilter: String {
        filterText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("屏蔽类型") {
                    Picker("类型", selection: $selectedType) {
                        Text("关键词").tag(DanmakuFilterType.keyword)
                        Text("正则").tag(DanmakuFilterType.regex)
                        Text("用户哈希").tag(DanmakuFilterType.userHash)
                    }
                    .pickerStyle(.segmented)
                }

                Section("屏蔽内容") {
                    TextField(placeholder, text: $filterText)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.done)
                        .onSubmit {
                            Task { await submit() }
                        }
                }

                if let errorText {
                    Section {
                        Text(errorText)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("添加弹幕屏蔽词")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加") {
                        Task { await submit() }
                    }
                    .disabled(isSubmitting || trimmedFilter.isEmpty)
                }
            }
        }
    }

    private func submit() async {
        guard !trimmedFilter.isEmpty, !isSubmitting else { return }
        isSubmitting = true
        errorText = nil
        defer { isSubmitting = false }
        do {
            try await onAdd(selectedType, trimmedFilter)
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}

private struct BlockedUserRow: View {
    let name: String
    let sign: String?
    let faceURL: URL?
    let onSelect: () -> Void
    let onUnblock: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onSelect) {
                HStack(spacing: 12) {
                    BlocklistAvatar(faceURL: faceURL)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(name)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if let sign, !sign.isEmpty {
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

            Button("移出黑名单", action: onUnblock)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .tint(.secondary)
        }
    }
}

private struct MutedAuthorRow: View {
    let name: String
    let mid: Int64
    let faceURL: URL?
    let onSelect: () -> Void
    let onRestore: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onSelect) {
                HStack(spacing: 12) {
                    BlocklistAvatar(faceURL: faceURL)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(name)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(verbatim: "UID \(mid)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button("恢复推荐", action: onRestore)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
        }
    }
}

private struct BlocklistAvatar: View {
    let faceURL: URL?

    var body: some View {
        Group {
            if let faceURL {
                RemoteImage(url: faceURL, targetPixelWidth: 96)
            } else {
                Color(uiColor: .tertiarySystemFill)
                    .overlay {
                        Image(systemName: "person.fill")
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .frame(width: 40, height: 40)
        .clipShape(Circle())
        .hairlineCircleBorder()
    }
}
