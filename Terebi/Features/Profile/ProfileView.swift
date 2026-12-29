import SwiftUI

struct ProfileView: View {
    @Environment(AuthStore.self) private var auth
    @Environment(HistoryStore.self) private var history
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @AppStorage(PlayerSettings.incognitoModeKey) private var isIncognitoMode = false
    @State private var notificationsStore = NotificationsStore.shared
    @State private var showLogin = false
    @State private var showLogoutConfirm = false
    @State private var cloudRecent: [AccountHistoryItem] = []
    @State private var cloudRecentSessionID: UUID?
    @State private var isHeaderCollapsed = false

    private var isRegular: Bool {
        horizontalSizeClass == .regular
    }

    private var horizontalPadding: CGFloat {
        AppMetrics.horizontalPadding(isRegular: isRegular)
    }

    private var recentItems: [ProfileRecentVideo] {
        ProfileRecentVideo.merge(
            local: history.entries,
            cloud: auth.isLoggedIn && cloudRecentSessionID == auth.sessionID ? cloudRecent : []
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    if let profile = auth.profile {
                        ProfileAppleAccountHero(profile: profile)
                            .padding(.horizontal, horizontalPadding)
                            .scrollTransition(.interactive, axis: .vertical) { content, phase in
                                let collapse = CGFloat(max(0, -phase.value))
                                return content
                                    .scaleEffect(1 - 0.18 * collapse, anchor: .bottom)
                                    .opacity(Double(1 - min(1, collapse * 1.4)))
                                    .blur(radius: collapse * 5)
                                    .offset(y: collapse * 28)
                            }
                    } else if auth.isRestoring {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 48)
                    } else {
                        ProfileLoggedOutHero(
                            hasStoredSession: auth.hasStoredSession,
                            restoreError: auth.restoreError,
                            onRetry: { Task { await auth.refreshProfile() } },
                            onRequestLogin: { showLogin = true }
                        )
                        .padding(.horizontal, horizontalPadding)
                        .scrollTransition(.interactive, axis: .vertical) { content, phase in
                            let collapse = CGFloat(max(0, -phase.value))
                            return content
                                .scaleEffect(1 - 0.16 * collapse, anchor: .bottom)
                                .opacity(Double(1 - min(1, collapse * 1.4)))
                                .offset(y: collapse * 24)
                        }
                    }

                    if !recentItems.isEmpty || auth.isLoggedIn {
                        ProfileRecentSection(
                            items: recentItems,
                            horizontalPadding: horizontalPadding
                        )
                    }

                    if let profile = auth.profile {
                        ProfileLibrarySection(
                            profile: profile,
                            isRegular: isRegular
                        )
                        .padding(.horizontal, horizontalPadding)
                    }

                    ProfileManageSection(
                        profile: auth.profile,
                        isIncognitoMode: $isIncognitoMode,
                        onRequestLogout: { showLogoutConfirm = true }
                    )
                    .padding(.horizontal, horizontalPadding)
                }
                .padding(.top, isRegular ? 20 : 10)
                .padding(.bottom, 36)
                .readableColumn(maxWidth: AppMetrics.wideHeaderMaxWidth)
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                (geometry.contentOffset.y + geometry.contentInsets.top) > 105
            } action: { _, collapsed in
                if isHeaderCollapsed != collapsed {
                    withAnimation(.snappy(duration: 0.25)) {
                        isHeaderCollapsed = collapsed
                    }
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .scrollEdgeEffectStyle(.soft, for: .all)
            .refreshable {
                await auth.refreshProfile()
                await loadCloudRecentIfNeeded()
                await notificationsStore.refreshUnread()
            }
            .navigationTitle("我的")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    ProfileNavPrincipal(
                        profile: auth.profile,
                        isCollapsed: isHeaderCollapsed
                    )
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    NavigationLink {
                        NotificationsView()
                    } label: {
                        ProfileNotificationsBellIcon(unreadCount: notificationsStore.unread.total)
                    }
                    .accessibilityLabel(
                        notificationsStore.unread.total > 0
                            ? "消息中心，\(notificationsStore.unread.total) 条未读"
                            : "消息中心"
                    )

                    NavigationLink {
                        SettingsView()
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("设置")
                }
            }
        }
        .sheet(isPresented: $showLogin) {
            LoginView()
        }
        .confirmationDialog("确定退出登录？", isPresented: $showLogoutConfirm, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) {
                cloudRecent = []
                auth.logout()
            }
            Button("取消", role: .cancel) {}
        }
        .task(id: "\(auth.sessionID)-\(auth.isLoggedIn)") {
            if auth.hasStoredSession, auth.profile == nil {
                await auth.refreshProfile()
            }
            await loadCloudRecentIfNeeded()
            if auth.isLoggedIn {
                await notificationsStore.refreshUnread()
            }
        }
    }

    private func loadCloudRecentIfNeeded() async {
        let session = auth.sessionID
        if cloudRecentSessionID != session {
            cloudRecent = []
            cloudRecentSessionID = session
        }
        guard auth.isLoggedIn else {
            cloudRecent = []
            return
        }
        if let page = try? await BiliAPI.accountHistory(max: 0, viewAt: 0, ps: 12) {
            guard auth.sessionID == session, !Task.isCancelled else { return }
            cloudRecent = page.items
        }
    }
}

struct ProfileRecentVideo: Identifiable {
    let bvid: String
    let card: VideoCard
    let duration: Int
    let progress: Double
    let isFinished: Bool
    let updatedAt: Date

    var id: String { bvid }

    static func merge(local: [HistoryEntry], cloud: [AccountHistoryItem]) -> [ProfileRecentVideo] {
        var latest: [String: ProfileRecentVideo] = [:]
        for entry in local {
            let item = ProfileRecentVideo(
                bvid: entry.bvid, card: entry.card, duration: entry.duration,
                progress: entry.progress, isFinished: entry.isFinished, updatedAt: entry.updatedAt
            )
            if latest[item.bvid].map({ $0.updatedAt < item.updatedAt }) ?? true {
                latest[item.bvid] = item
            }
        }
        for entry in cloud {
            let duration = entry.card.duration
            let item = ProfileRecentVideo(
                bvid: entry.card.bvid, card: entry.card, duration: duration,
                progress: max(0, entry.progress),
                isFinished: entry.progress < 0 || (duration > 0 && entry.progress >= Double(duration) - 5),
                updatedAt: entry.viewAt
            )
            if latest[item.bvid].map({ $0.updatedAt < item.updatedAt }) ?? true {
                latest[item.bvid] = item
            }
        }
        return Array(latest.values.sorted {
            $0.updatedAt == $1.updatedAt ? $0.bvid < $1.bvid : $0.updatedAt > $1.updatedAt
        }.prefix(10))
    }
}

private struct ProfileNavPrincipal: View {
    let profile: UserProfile?
    let isCollapsed: Bool

    var body: some View {
        if let profile {
            HStack(spacing: 7) {
                ProfileAvatarImage(url: profile.faceURL, size: 24, pixelWidth: 72)
                Text(profile.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .opacity(isCollapsed ? 1 : 0)
            .scaleEffect(isCollapsed ? 1 : 0.9, anchor: .bottom)
            .offset(y: isCollapsed ? 0 : 6)
            .animation(.snappy(duration: 0.24), value: isCollapsed)
            .accessibilityHidden(!isCollapsed)
        } else {
            Text("我的")
                .font(.headline)
        }
    }
}

private struct ProfileAvatarImage: View {
    let url: URL?
    let size: CGFloat
    let pixelWidth: Int

    var body: some View {
        Group {
            if let url {
                RemoteImage(url: url, targetPixelWidth: pixelWidth)
            } else {
                Color(uiColor: .tertiarySystemFill)
                    .overlay {
                        Image(systemName: "person.fill")
                            .font(size > 40 ? .largeTitle : .caption)
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .hairlineCircleBorder(opacity: 0.08)
    }
}

private struct ProfileAppleAccountHero: View {
    let profile: UserProfile

    private var subtitleLine: String {
        var parts: [String] = []
        if profile.level > 0 {
            parts.append("LV\(profile.level)")
        }
        if let vip = profile.vipLabel, !vip.isEmpty {
            parts.append(vip)
        }
        parts.append("UID \(profile.mid)")
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(spacing: 14) {
            NavigationLink {
                UserProfileView(mid: profile.mid)
            } label: {
                VStack(spacing: 12) {
                    ProfileAvatarImage(url: profile.faceURL, size: 96, pixelWidth: 240)

                    VStack(spacing: 4) {
                        Text(profile.name)
                            .font(.title.weight(.bold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Text(subtitleLine)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(spacing: 0) {
                NavigationLink {
                    FollowingListView(mid: profile.mid)
                } label: {
                    ProfileStatColumn(value: Formatters.count(profile.following), label: "关注")
                }
                .buttonStyle(.plain)

                Divider()
                    .frame(height: 22)

                ProfileStatColumn(value: Formatters.count(profile.followers), label: "粉丝")

                Divider()
                    .frame(height: 22)

                ProfileStatColumn(value: Self.formatCoins(profile.coins), label: "硬币")
            }
            .frame(maxWidth: 320)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 6)
        .padding(.bottom, 4)
    }

    private static func formatCoins(_ coins: Double) -> String {
        if abs(coins.rounded() - coins) < 0.01 {
            return "\(Int(coins.rounded()))"
        }
        return String(format: "%.1f", coins)
    }
}

private struct ProfileStatColumn: View {
    let value: String
    let label: LocalizedStringKey

    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
}

private struct ProfileLoggedOutHero: View {
    let hasStoredSession: Bool
    let restoreError: String?
    let onRetry: () -> Void
    let onRequestLogin: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: hasStoredSession ? "wifi.exclamationmark" : "person.crop.circle.fill")
                .font(.system(size: 72))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Color.biliPink)

            VStack(spacing: 5) {
                Text(hasStoredSession ? "无法获取账号信息" : "哔哩哔哩账户")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.primary)

                Text(hasStoredSession ? (restoreError ?? "请检查网络后重试") : "登录以同步观看历史、收藏夹、追番与关注")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            if hasStoredSession {
                HStack(spacing: 12) {
                    Button("重试", action: onRetry)
                        .buttonStyle(.glassProminent)
                        .tint(Color.biliPink)
                    Button("重新登录", action: onRequestLogin)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                }
                .padding(.top, 2)
            } else {
                Button("登录账号", action: onRequestLogin)
                    .buttonStyle(.glassProminent)
                    .tint(Color.biliPink)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }
}

private struct ProfileRecentSection: View {
    let items: [ProfileRecentVideo]
    let horizontalPadding: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("最近观看")
                    .font(.headline)
                Spacer()
                NavigationLink {
                    HistoryView()
                } label: {
                    HStack(spacing: 3) {
                        Text("全部")
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, horizontalPadding)

            if items.isEmpty {
                NavigationLink {
                    HistoryView()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "clock.arrow.circlepath")
                            .foregroundStyle(.secondary)
                        Text("暂无最近观看记录，点击查看完整历史")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(14)
                    .background(
                        Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: AppMetrics.cardRadius, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .padding(.horizontal, horizontalPadding)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 12) {
                        ForEach(items) { item in
                            VideoLink(video: item.card, sourceCornerRadius: AppMetrics.cardRadius) {
                                ProfileRecentCard(item: item)
                            }
                            .buttonStyle(CardPressButtonStyle())
                            .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                                content
                                    .scaleEffect(phase.isIdentity ? 1 : 0.96)
                                    .opacity(phase.isIdentity ? 1 : 0.86)
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .contentMargins(.horizontal, horizontalPadding, for: .scrollContent)
            }
        }
    }
}

private struct ProfileRecentCard: View {
    let item: ProfileRecentVideo

    var body: some View {
        let cardShape = RoundedRectangle(cornerRadius: AppMetrics.cardRadius, style: .continuous)
        let coverShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            VideoCover(url: item.card.coverURL, duration: item.duration, cornerRadius: 8)
                .overlay(alignment: .bottom) {
                    if item.duration > 0, (item.isFinished || item.progress > 0) {
                        let value = item.isFinished ? Double(item.duration) : min(item.progress, Double(item.duration))
                        ProgressView(value: value, total: Double(item.duration))
                            .tint(Color.biliPink)
                            .scaleEffect(y: 0.7, anchor: .bottom)
                    }
                }
                .clipShape(coverShape)
                .frame(width: 172)

            Text(item.card.title)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)

            Text(item.isFinished ? "已看完" : "看到 \(Formatters.duration(Int(item.progress)))")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: 172, alignment: .leading)
        .padding(8)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: cardShape)
        .containerShape(cardShape)
        .contentShape(cardShape)
        .hoverEffect(.highlight)
    }
}

private struct ProfileLibrarySection: View {
    let profile: UserProfile
    let isRegular: Bool

    private var columns: [GridItem] {
        let count = isRegular ? 4 : 2
        return Array(repeating: GridItem(.flexible(), spacing: 14), count: count)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("片单与订阅")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)

            LazyVGrid(columns: columns, spacing: 14) {
                NavigationLink {
                    WatchLaterView()
                } label: {
                    ProfileLibraryTile(
                        title: "稍后再看",
                        subtitle: "待看清单",
                        icon: "clock.badge.checkmark",
                        tint: .orange
                    )
                }
                .buttonStyle(CardPressButtonStyle())

                NavigationLink {
                    FavoritesView(mid: profile.mid)
                } label: {
                    ProfileLibraryTile(
                        title: "我的收藏",
                        subtitle: "收藏夹与订阅",
                        icon: "star.fill",
                        tint: .yellow
                    )
                }
                .buttonStyle(CardPressButtonStyle())

                NavigationLink {
                    MyBangumiView(mid: profile.mid)
                } label: {
                    ProfileLibraryTile(
                        title: "我的追番",
                        subtitle: "番剧与剧集",
                        icon: "tv.and.mediabox",
                        tint: .purple
                    )
                }
                .buttonStyle(CardPressButtonStyle())

                NavigationLink {
                    FollowingListView(mid: profile.mid)
                } label: {
                    ProfileLibraryTile(
                        title: "我的关注",
                        subtitle: "\(Formatters.count(profile.following)) 位 UP 主",
                        icon: "person.2.fill",
                        tint: .accentColor
                    )
                }
                .buttonStyle(CardPressButtonStyle())
            }
        }
    }
}

private struct ProfileLibraryTile: View {
    let title: LocalizedStringKey
    let subtitle: String
    let icon: String
    let tint: Color

    var body: some View {
        let cardShape = RoundedRectangle(cornerRadius: AppMetrics.panelRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                Image(systemName: icon)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(width: 38, height: 38)
                    .background(
                        tint.opacity(0.13),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .accessibilityHidden(true)

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: cardShape)
        .containerShape(cardShape)
        .contentShape(cardShape)
        .hoverEffect(.highlight)
    }
}

private struct ProfileNotificationsBellIcon: View {
    let unreadCount: Int

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Image(systemName: unreadCount > 0 ? "bell.badge" : "bell")
                .symbolRenderingMode(unreadCount > 0 ? .palette : .monochrome)
                .foregroundStyle(
                    unreadCount > 0 ? AnyShapeStyle(Color.biliPinkText) : AnyShapeStyle(.primary),
                    AnyShapeStyle(.primary)
                )
        }
    }
}

private struct ProfileManageSection: View {
    let profile: UserProfile?
    @Binding var isIncognitoMode: Bool
    let onRequestLogout: () -> Void

    var body: some View {
        let cardShape = RoundedRectangle(cornerRadius: AppMetrics.panelRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 12) {
            Text("管理")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "eye.slash.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.indigo)
                        .frame(width: 34, height: 34)
                        .background(
                            Color.indigo.opacity(0.13),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("无痕模式")
                            .font(.body)
                            .foregroundStyle(.primary)
                        if isIncognitoMode {
                            Text("观看不计入历史与云端进度")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer(minLength: 8)

                    Toggle("无痕模式", isOn: $isIncognitoMode)
                        .labelsHidden()
                        .tint(.indigo)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)

                Divider().padding(.leading, 62)

                if profile != nil {
                    NavigationLink {
                        AccountEditView()
                    } label: {
                        ProfileManageRow(title: "编辑资料", trailing: nil, icon: "person.text.rectangle", tint: Color.biliPink)
                    }
                    .buttonStyle(.plain)

                    Divider().padding(.leading, 62)

                    NavigationLink {
                        SpacePrivacyView()
                    } label: {
                        ProfileManageRow(title: "空间隐私", trailing: nil, icon: "lock.shield", tint: .teal)
                    }
                    .buttonStyle(.plain)

                    Divider().padding(.leading, 62)
                }

                NavigationLink {
                    DownloadsView()
                } label: {
                    ProfileManageRow(title: "离线缓存", trailing: nil, icon: "arrow.down.circle", tint: .blue)
                }
                .buttonStyle(.plain)

                Divider().padding(.leading, 62)

                NavigationLink {
                    SharedLinksView()
                } label: {
                    ProfileManageRow(title: "收到的分享", trailing: nil, icon: "square.and.arrow.down", tint: .indigo)
                }
                .buttonStyle(.plain)

                if profile != nil {
                    Divider().padding(.leading, 62)

                    Button(role: .destructive, action: onRequestLogout) {
                        ProfileManageRow(
                            title: "退出登录",
                            trailing: nil,
                            icon: "rectangle.portrait.and.arrow.right",
                            tint: .red,
                            isDestructive: true
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: cardShape)
            .clipShape(cardShape)
        }
    }
}

private struct ProfileManageRow: View {
    let title: LocalizedStringKey
    let trailing: String?
    let icon: String
    let tint: Color
    var isDestructive: Bool = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background(
                    tint.opacity(0.13),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .accessibilityHidden(true)

            Text(title)
                .font(.body)
                .foregroundStyle(isDestructive ? .red : .primary)

            Spacer(minLength: 8)

            if let trailing {
                Text(verbatim: trailing)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if !isDestructive {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .contentShape(Rectangle())
    }
}
