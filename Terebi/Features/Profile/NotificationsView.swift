import Foundation
import Observation
import SwiftUI
import UIKit

@MainActor
@Observable
final class NotificationsStore {
    static let shared = NotificationsStore()

    private(set) var unread: MessageUnreadCount = .zero
    private(set) var isRefreshing = false

    private var refreshID = UUID()
    private var generation = 0
    private var clearGenerations: [MessageNotificationKind: Int] = [:]

    private init() {}

    func refreshUnread() async {
        guard AuthStore.shared.isLoggedIn else {
            reset()
            return
        }
        guard !isRefreshing else { return }
        let id = UUID()
        refreshID = id
        isRefreshing = true
        defer {
            if refreshID == id { isRefreshing = false }
        }

        let startGeneration = generation
        let fetched = await BiliAPI.messageUnreadCount()
        guard refreshID == id, !Task.isCancelled else { return }
        guard AuthStore.shared.isLoggedIn else {
            reset()
            return
        }

        unread = MessageUnreadCount(
            reply: (clearGenerations[.reply] ?? 0) > startGeneration ? 0 : fetched.reply,
            at: (clearGenerations[.at] ?? 0) > startGeneration ? 0 : fetched.at,
            like: (clearGenerations[.like] ?? 0) > startGeneration ? 0 : fetched.like,
            sysMsg: (clearGenerations[.system] ?? 0) > startGeneration ? 0 : fetched.sysMsg
        )
    }

    func clearUnread(for kind: MessageNotificationKind) {
        generation += 1
        clearGenerations[kind] = generation
        switch kind {
        case .reply:
            unread = MessageUnreadCount(reply: 0, at: unread.at, like: unread.like, sysMsg: unread.sysMsg)
        case .at:
            unread = MessageUnreadCount(reply: unread.reply, at: 0, like: unread.like, sysMsg: unread.sysMsg)
        case .like:
            unread = MessageUnreadCount(reply: unread.reply, at: unread.at, like: 0, sysMsg: unread.sysMsg)
        case .system:
            unread = MessageUnreadCount(reply: unread.reply, at: unread.at, like: unread.like, sysMsg: 0)
        }
    }

    func reset() {
        refreshID = UUID()
        isRefreshing = false
        generation += 1
        clearGenerations = [:]
        unread = .zero
    }
}

@MainActor
@Observable
final class NotificationFeedState {
    let kind: MessageNotificationKind
    private(set) var items: [MessageNotificationItem] = []
    private(set) var loadState: LoadState = .idle
    private(set) var isLoadingMore = false
    private(set) var hasMore = false
    private(set) var loadMoreError: String?

    private var cursorID: Int64 = 0
    private var cursorTime: Int64 = 0
    private var hasLoadedOnce = false
    private var requestID = UUID()
    private var isRefreshing = false
    private var seenIDs: Set<String> = []

    init(kind: MessageNotificationKind) {
        self.kind = kind
    }

    func loadIfNeeded() async {
        guard !hasLoadedOnce, !loadState.isLoading else { return }
        await load()
    }

    func load() async {
        let id = UUID()
        let session = AuthStore.shared.sessionID
        loadMoreError = nil
        requestID = id
        isLoadingMore = false
        isRefreshing = true
        defer {
            if requestID == id { isRefreshing = false }
        }
        loadState = .loading
        do {
            let page = try await fetchPage(cursorID: 0, cursorTime: 0)
            guard requestID == id, AuthStore.shared.sessionID == session else { return }
            try Task.checkCancellation()
            applyFirstPage(page)
            hasLoadedOnce = true
            loadState = .loaded
            NotificationsStore.shared.clearUnread(for: kind)
        } catch {
            guard requestID == id, AuthStore.shared.sessionID == session else { return }
            if Task.isCancelled {
                loadState = hasLoadedOnce ? .loaded : .idle
                return
            }
            loadState = .failed(error.localizedDescription)
        }
    }

    func refresh() async {
        let id = UUID()
        let session = AuthStore.shared.sessionID
        loadMoreError = nil
        requestID = id
        isLoadingMore = false
        isRefreshing = true
        defer {
            if requestID == id { isRefreshing = false }
        }
        do {
            let page = try await fetchPage(cursorID: 0, cursorTime: 0)
            guard requestID == id, AuthStore.shared.sessionID == session else { return }
            try Task.checkCancellation()
            applyFirstPage(page)
            hasLoadedOnce = true
            loadState = .loaded
            await NotificationsStore.shared.refreshUnread()
            guard requestID == id, AuthStore.shared.sessionID == session, !Task.isCancelled else { return }
            NotificationsStore.shared.clearUnread(for: kind)
        } catch {
            guard requestID == id, AuthStore.shared.sessionID == session else { return }
            if Task.isCancelled {
                loadState = hasLoadedOnce ? .loaded : .idle
                return
            }
            if items.isEmpty {
                loadState = .failed(error.localizedDescription)
            }
        }
    }

    func loadMore() async {
        guard loadState == .loaded, hasMore, !isRefreshing, !isLoadingMore, !items.isEmpty else { return }
        let id = requestID
        let session = AuthStore.shared.sessionID
        loadMoreError = nil
        isLoadingMore = true
        defer {
            if requestID == id { isLoadingMore = false }
        }

        do {
            let page = try await fetchPage(cursorID: cursorID, cursorTime: cursorTime)
            guard requestID == id, AuthStore.shared.sessionID == session else { return }
            try Task.checkCancellation()
            let fresh = page.items.filter { seenIDs.insert($0.id).inserted }
            items.append(contentsOf: fresh)
            cursorID = page.cursorID
            cursorTime = page.cursorTime
            hasMore = page.hasMore && !fresh.isEmpty
        } catch {
            guard requestID == id, AuthStore.shared.sessionID == session, !Task.isCancelled else { return }
            loadMoreError = error.localizedDescription
        }
    }

    func reset() {
        requestID = UUID()
        loadMoreError = nil
        isRefreshing = false
        items = []
        loadState = .idle
        isLoadingMore = false
        hasMore = false
        cursorID = 0
        cursorTime = 0
        hasLoadedOnce = false
        seenIDs = []
    }

    private func applyFirstPage(_ page: MessageCursorPage) {
        var unique: [MessageNotificationItem] = []
        var ids = Set<String>()
        for item in page.items where ids.insert(item.id).inserted {
            unique.append(item)
        }
        items = unique
        seenIDs = ids
        cursorID = page.cursorID
        cursorTime = page.cursorTime
        hasMore = page.hasMore
    }

    private func fetchPage(cursorID: Int64, cursorTime: Int64) async throws -> MessageCursorPage {
        switch kind {
        case .reply:
            return try await BiliAPI.replyMessages(id: cursorID, time: cursorTime)
        case .at:
            return try await BiliAPI.atMessages(id: cursorID, time: cursorTime)
        case .like:
            return try await BiliAPI.likeMessages(id: cursorID, time: cursorTime)
        case .system:
            return try await BiliAPI.systemMessages(cursor: cursorID)
        }
    }
}

@MainActor
@Observable
final class NotificationsViewModel {
    var selectedKind: MessageNotificationKind = .reply

    let replyFeed = NotificationFeedState(kind: .reply)
    let atFeed = NotificationFeedState(kind: .at)
    let likeFeed = NotificationFeedState(kind: .like)
    let systemFeed = NotificationFeedState(kind: .system)

    func feed(for kind: MessageNotificationKind) -> NotificationFeedState {
        switch kind {
        case .reply: return replyFeed
        case .at: return atFeed
        case .like: return likeFeed
        case .system: return systemFeed
        }
    }

    func resetAll() {
        replyFeed.reset()
        atFeed.reset()
        likeFeed.reset()
        systemFeed.reset()
    }
}

struct NotificationsView: View {
    var hidesTabBar: Bool = true

    @Environment(AuthStore.self) private var auth
    @Environment(PlayerPresentationRouter.self) private var playerRouter: PlayerPresentationRouter?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.openURL) private var openURL

    @State private var viewModel = NotificationsViewModel()
    @State private var store = NotificationsStore.shared
    @State private var showLogin = false
    @State private var selectedVideo: VideoCard?
    @State private var selectedUserMid: Int64?
    @State private var loadedSessionID: UUID?

    private var isRegular: Bool {
        horizontalSizeClass == .regular
    }

    var body: some View {
        Group {
            if auth.isLoggedIn {
                NotificationFeedContent(
                    feed: viewModel.feed(for: viewModel.selectedKind),
                    isRegular: isRegular,
                    onOpenItem: openItem,
                    onOpenUser: { selectedUserMid = $0 },
                    onOpenURL: { openURL($0) }
                )
                .safeAreaBar(edge: .top, spacing: 0) {
                    NotificationsCategoryBar(
                        selectedKind: $viewModel.selectedKind,
                        unread: store.unread,
                        isRegular: isRegular
                    )
                }
            } else {
                NotificationsLoggedOutView(onLogin: { showLogin = true })
            }
        }
        .navigationTitle("消息中心")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    PrivateMessagesView()
                } label: {
                    Label("私信", systemImage: "bubble.left.and.bubble.right")
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(hidesTabBar ? .hidden : .automatic, for: .tabBar)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .sensoryFeedback(.selection, trigger: viewModel.selectedKind)
        .sheet(isPresented: $showLogin) {
            LoginView()
        }
        .navigationDestination(item: $selectedVideo) { video in
            PlayerView(card: video).id(video.bvid)
        }
        .navigationDestination(item: $selectedUserMid) { mid in
            UserProfileView(mid: mid)
        }
        .task(id: "\(auth.sessionID)-\(auth.isLoggedIn)-\(viewModel.selectedKind.rawValue)") {
            if loadedSessionID != auth.sessionID {
                loadedSessionID = auth.sessionID
                viewModel.resetAll()
            }
            guard auth.isLoggedIn else {
                viewModel.resetAll()
                store.reset()
                return
            }
            await store.refreshUnread()
            guard !Task.isCancelled else { return }
            await viewModel.feed(for: viewModel.selectedKind).loadIfNeeded()
        }
    }

    private func openItem(_ item: MessageNotificationItem) {
        if let bvid = item.targetBVID {
            let title = item.sourceTitle.flatMap { $0.isEmpty ? nil : $0 }
                ?? (item.contentText.isEmpty ? bvid : item.contentText)
            let card = VideoCard(
                bvid: bvid,
                title: title,
                coverURL: item.sourceImageURL,
                duration: 0,
                ownerName: item.senderName,
                ownerFaceURL: item.senderFaceURL,
                views: 0,
                danmakus: 0
            )
            if let playerRouter {
                playerRouter.present(video: card, sourceID: "notification-\(item.id)")
            } else {
                selectedVideo = card
            }
            return
        }

        if let mid = item.senderMid, mid > 0 {
            selectedUserMid = mid
            return
        }

        if let url = item.targetURI {
            openURL(url)
        }
    }
}

private struct NotificationsLoggedOutView: View {
    let onLogin: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("登录查看消息", systemImage: "bell.badge")
        } description: {
            Text("登录后可查看回复、@ 我的、收到的赞以及系统通知")
        } actions: {
            Button("登录哔哩哔哩", action: onLogin)
                .buttonStyle(.borderedProminent)
        }
    }
}

private struct NotificationsCategoryBar: View {
    @Binding var selectedKind: MessageNotificationKind
    let unread: MessageUnreadCount
    let isRegular: Bool

    var body: some View {
        Picker("消息分类", selection: $selectedKind) {
            ForEach(MessageNotificationKind.allCases) { kind in
                Text(segmentLabel(for: kind)).tag(kind)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, AppMetrics.horizontalPadding(isRegular: isRegular))
        .padding(.vertical, 8)
        .readableColumn(maxWidth: AppMetrics.readableContentWidth)
    }

    private func segmentLabel(for kind: MessageNotificationKind) -> String {
        let count = kind.unreadCount(in: unread)
        guard count > 0 else { return kind.title }
        let badge = count > 99 ? "99+" : "\(count)"
        return "\(kind.title) \(badge)"
    }
}

private struct NotificationFeedContent: View {
    let feed: NotificationFeedState
    let isRegular: Bool
    let onOpenItem: (MessageNotificationItem) -> Void
    let onOpenUser: (Int64) -> Void
    let onOpenURL: (URL) -> Void

    var body: some View {
        if case .failed(let message) = feed.loadState, feed.items.isEmpty {
            ErrorStateView(message: message) {
                await feed.load()
            }
        } else if feed.items.isEmpty {
            if feed.loadState == .idle || feed.loadState.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label(feed.kind.emptyTitle, systemImage: feed.kind.systemImage)
                } description: {
                    Text(feed.kind.emptyDescription)
                }
            }
        } else {
            List {
                ForEach(feed.items) { item in
                    NotificationRowView(
                        item: item,
                        onOpenItem: { onOpenItem(item) },
                        onOpenUser: {
                            if let mid = item.senderMid, mid > 0 {
                                onOpenUser(mid)
                            }
                        }
                    )
                    .readableColumn(maxWidth: AppMetrics.readableContentWidth)
                    .listRowInsets(
                        EdgeInsets(
                            top: 12,
                            leading: AppMetrics.horizontalPadding(isRegular: isRegular),
                            bottom: 12,
                            trailing: AppMetrics.horizontalPadding(isRegular: isRegular)
                        )
                    )
                    .contextMenu {
                        if let bvid = item.targetBVID {
                            Button {
                                onOpenItem(item)
                            } label: {
                                Label("播放视频", systemImage: "play.fill")
                            }

                            Button {
                                UIPasteboard.general.string = bvid
                            } label: {
                                Label("复制 BV 号", systemImage: "doc.on.doc")
                            }
                        }

                        if let mid = item.senderMid, mid > 0 {
                            Button {
                                onOpenUser(mid)
                            } label: {
                                Label("查看 UP 主空间", systemImage: "person.crop.circle")
                            }
                        }

                        if let url = item.targetURI {
                            Button {
                                onOpenURL(url)
                            } label: {
                                Label("在浏览器中打开", systemImage: "safari")
                            }
                        }

                        if !item.contentText.isEmpty {
                            Button {
                                UIPasteboard.general.string = item.contentText
                            } label: {
                                Label("复制内容", systemImage: "text.badge.plus")
                            }
                        }
                    }
                    .onAppear {
                        if item.id == feed.items.last?.id, feed.loadMoreError == nil {
                            Task { await feed.loadMore() }
                        }
                    }
                }

                if feed.isLoadingMore {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                    .listRowSeparator(.hidden)
                } else if let error = feed.loadMoreError {
                    LibraryPaginationFooter(isLoading: false, error: error, hasMore: feed.hasMore) {
                        Task { await feed.loadMore() }
                    }
                    .listRowSeparator(.hidden)
                } else if !feed.hasMore, !feed.items.isEmpty {
                    Text("没有更多消息了")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .refreshable {
                await feed.refresh()
            }
        }
    }
}

private struct NotificationRowView: View {
    let item: MessageNotificationItem
    let onOpenItem: () -> Void
    let onOpenUser: () -> Void

    private var showsQuotedSource: Bool {
        guard item.kind != .system,
              item.sourceImageURL == nil,
              let sourceTitle = item.sourceTitle,
              !sourceTitle.isEmpty,
              sourceTitle != item.contentText
        else {
            return false
        }
        return true
    }

    private var hasPrimaryAction: Bool {
        item.targetBVID != nil || (item.senderMid ?? 0) > 0
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            NotificationAvatarView(
                faceURL: item.senderFaceURL,
                kind: item.kind,
                canOpenUser: (item.senderMid ?? 0) > 0,
                onTap: onOpenUser
            )

            if hasPrimaryAction {
                Button(action: onOpenItem) {
                    NotificationRowContent(
                        item: item,
                        showsQuotedSource: showsQuotedSource
                    )
                }
                .buttonStyle(.plain)
            } else if let targetURI = item.targetURI {
                Link(destination: targetURI) {
                    NotificationRowContent(
                        item: item,
                        showsQuotedSource: showsQuotedSource
                    )
                }
                .buttonStyle(.plain)
            } else {
                NotificationRowContent(
                    item: item,
                    showsQuotedSource: showsQuotedSource
                )
            }
        }
    }
}

private struct NotificationRowContent: View {
    let item: MessageNotificationItem
    let showsQuotedSource: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            NotificationBodyColumn(
                kind: item.kind,
                senderName: item.senderName,
                actionSummary: item.actionSummary,
                contentText: item.contentText,
                sourceTitle: showsQuotedSource ? item.sourceTitle : nil,
                targetBVID: item.targetBVID,
                targetURI: item.targetURI,
                timestamp: item.timestamp,
                isUnread: item.isUnread
            )

            if let imageURL = item.sourceImageURL {
                NotificationThumbnailView(
                    imageURL: imageURL,
                    hasVideo: item.targetBVID != nil
                )
            }
        }
        .contentShape(Rectangle())
    }
}

private struct NotificationAvatarView: View {
    let faceURL: URL?
    let kind: MessageNotificationKind
    let canOpenUser: Bool
    let onTap: () -> Void

    private var badgeIcon: String {
        switch kind {
        case .reply: return "bubble.left.fill"
        case .at: return "at"
        case .like: return "heart.fill"
        case .system: return "megaphone.fill"
        }
    }

    private var badgeTint: Color {
        switch kind {
        case .reply: return .blue
        case .at: return .orange
        case .like: return .accentColor
        case .system: return .indigo
        }
    }

    var body: some View {
        Button(action: onTap) {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if let faceURL {
                        RemoteImage(url: faceURL, targetPixelWidth: 120)
                    } else if kind == .system {
                        badgeTint.opacity(0.14)
                            .overlay {
                                Image(systemName: "bell.badge.fill")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(badgeTint)
                            }
                    } else {
                        Color(uiColor: .tertiarySystemFill)
                            .overlay {
                                Image(systemName: "person.fill")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                    }
                }
                .frame(width: 42, height: 42)
                .clipShape(Circle())
                .hairlineCircleBorder(opacity: 0.08)

                if kind != .system {
                    Image(systemName: badgeIcon)
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 17, height: 17)
                        .background(badgeTint, in: Circle())
                        .overlay {
                            Circle()
                                .strokeBorder(Color(uiColor: .systemBackground), lineWidth: 1.5)
                        }
                        .offset(x: 2, y: 2)
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!canOpenUser)
        .accessibilityHidden(!canOpenUser)
    }
}

private struct NotificationBodyColumn: View {
    let kind: MessageNotificationKind
    let senderName: String
    let actionSummary: String
    let contentText: String
    let sourceTitle: String?
    let targetBVID: String?
    let targetURI: URL?
    let timestamp: Date
    let isUnread: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(senderName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                HStack(spacing: 5) {
                    if isUnread {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 7, height: 7)
                            .accessibilityLabel("未读")
                    }

                    Text(Formatters.relativeDate(timestamp))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }

            if !actionSummary.isEmpty, kind != .system {
                Text(actionSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if !contentText.isEmpty {
                Text(contentText)
                    .font(kind == .system ? .footnote : .subheadline)
                    .foregroundStyle(kind == .system ? .secondary : .primary)
                    .lineLimit(kind == .system ? 4 : 3)
                    .multilineTextAlignment(.leading)
            }

            if let sourceTitle {
                Text(sourceTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        Color(uiColor: .tertiarySystemFill).opacity(0.7),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
            }

            if kind == .system {
                if targetBVID != nil {
                    Label("播放相关视频", systemImage: "play.circle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                        .padding(.top, 2)
                } else if targetURI != nil {
                    Label("查看详情", systemImage: "arrow.up.right.square")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                        .padding(.top, 2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct NotificationThumbnailView: View {
    let imageURL: URL
    let hasVideo: Bool

    var body: some View {
        Color.clear
            .frame(width: 68, height: 44)
            .overlay {
                RemoteImage(url: imageURL, targetPixelWidth: 200)
            }
            .overlay(alignment: .bottomTrailing) {
                if hasVideo {
                    Image(systemName: "play.fill")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(4)
                        .background(.black.opacity(0.65), in: Circle())
                        .padding(4)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .hairlineBorder(cornerRadius: 8)
            .accessibilityHidden(true)
    }
}
