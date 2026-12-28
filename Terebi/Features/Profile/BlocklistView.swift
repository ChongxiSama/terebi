import SwiftUI

struct BlocklistView: View {
    var hidesTabBar: Bool = true
    @Environment(AuthStore.self) private var auth
    @State private var store = BlocklistStore.shared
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
            onSelectAuthor: { selectedAuthorMid = $0 },
            onUnblock: { user in
                Task { await unblock(user) }
            },
            onUnmute: { author in
                store.unmuteAuthor(mid: author.mid)
                actionHapticTick += 1
                toastMessage = "已恢复推荐 \(author.name)"
            },
            onRefresh: {
                await store.syncIfLoggedIn()
            }
        )
        .navigationTitle("屏蔽与黑名单")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(hidesTabBar ? .hidden : .automatic, for: .tabBar)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .task {
            await store.syncIfLoggedIn()
        }
        .onChange(of: auth.isLoggedIn) { _, loggedIn in
            if loggedIn {
                Task { await store.syncIfLoggedIn() }
            } else {
                store.clearSessionOnLogout()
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
}

private struct BlocklistContent: View {
    let isLoggedIn: Bool
    let isSyncing: Bool
    let lastSyncError: String?
    let blockedUsers: [FollowingUser]
    let mutedAuthors: [MutedAuthor]
    let onSelectAuthor: (Int64) -> Void
    let onUnblock: (FollowingUser) -> Void
    let onUnmute: (MutedAuthor) -> Void
    let onRefresh: () async -> Void

    var body: some View {
        if isSyncing && blockedUsers.isEmpty && mutedAuthors.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let lastSyncError, blockedUsers.isEmpty && mutedAuthors.isEmpty {
            ErrorStateView(message: lastSyncError, retry: onRefresh)
        } else if blockedUsers.isEmpty && mutedAuthors.isEmpty {
            ContentUnavailableView {
                Label("暂无屏蔽内容", systemImage: "hand.raised")
            } description: {
                Text(
                    isLoggedIn
                        ? "拉黑的账号与不再推荐的 UP 主会显示在这里"
                        : "不再推荐的 UP 主会显示在这里，登录后可同步账号黑名单"
                )
            }
        } else {
            List {
                if isLoggedIn {
                    Section {
                        if blockedUsers.isEmpty {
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
