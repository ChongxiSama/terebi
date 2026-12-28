import SwiftUI
import UIKit

struct LiveListView: View {
    @Environment(AuthStore.self) private var auth
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var rooms: [LiveRoomCard] = []
    @State private var followingRooms: [LiveRoomCard] = []
    @State private var areas: [LiveAreaGroup] = []
    @State private var selectedAreaId = 0
    @State private var state: LoadState = .idle
    @State private var page = 1
    @State private var hasMore = false
    @State private var isLoadingMore = false
    @State private var loadMoreError: String?
    @State private var seenRoomIDs: Set<Int64> = []
    @State private var loadToken = 0

    private var isRegular: Bool {
        horizontalSizeClass == .regular
    }

    var body: some View {
        LiveListContent(
            rooms: rooms,
            followingRooms: followingRooms,
            state: state,
            isRegular: isRegular,
            isLoadingMore: isLoadingMore,
            loadMoreError: loadMoreError,
            hasMore: hasMore,
            onReload: {
                if auth.isLoggedIn {
                    followingRooms = await BiliAPI.followingLiveRooms()
                }
                await load()
            },
            onLoadMore: { Task { await loadMore() } }
        )
        .scrollEdgeEffectStyle(.soft, for: .all)
        .safeAreaBar(edge: .top, spacing: 0) {
            if !areas.isEmpty {
                LiveAreaFilterBar(
                    areas: areas,
                    selectedAreaId: selectedAreaId,
                    isRegular: isRegular,
                    onSelect: { id in
                        guard selectedAreaId != id else { return }
                        selectedAreaId = id
                        Task { await load() }
                    }
                )
            }
        }
        .task {
            if areas.isEmpty {
                async let areaList = BiliAPI.liveAreas()
                async let following = auth.isLoggedIn ? BiliAPI.followingLiveRooms() : []
                areas = await areaList
                followingRooms = await following
            }
            if state == .idle {
                await load()
            }
        }
    }

    private func load() async {
        loadToken += 1
        let token = loadToken
        state = .loading
        rooms = []
        seenRoomIDs = []
        page = 1
        hasMore = false
        loadMoreError = nil
        do {
            let result = try await BiliAPI.liveRoomsPage(page: 1, parentAreaId: selectedAreaId)
            guard token == loadToken else { return }
            rooms = result.items
            seenRoomIDs = Set(result.items.map(\.roomId))
            page = 1
            hasMore = result.hasMore
            state = .loaded
        } catch {
            guard token == loadToken else { return }
            state = .failed(error.localizedDescription)
        }
    }

    private func loadMore() async {
        guard state == .loaded, hasMore, !isLoadingMore else { return }
        let token = loadToken
        isLoadingMore = true
        loadMoreError = nil
        defer { isLoadingMore = false }

        do {
            let nextPage = page + 1
            let result = try await BiliAPI.liveRoomsPage(page: nextPage, parentAreaId: selectedAreaId)
            guard token == loadToken else { return }
            let fresh = result.items.filter { seenRoomIDs.insert($0.roomId).inserted }
            rooms.append(contentsOf: fresh)
            page = nextPage
            hasMore = result.hasMore && !fresh.isEmpty
        } catch {
            guard token == loadToken else { return }
            loadMoreError = error.localizedDescription
        }
    }
}

private struct LiveAreaFilterBar: View {
    let areas: [LiveAreaGroup]
    let selectedAreaId: Int
    let isRegular: Bool
    let onSelect: (Int) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                NativeFilterChip(title: "推荐", isSelected: selectedAreaId == 0) {
                    onSelect(0)
                }
                ForEach(areas) { area in
                    NativeFilterChip(title: area.name, isSelected: selectedAreaId == area.id) {
                        onSelect(area.id)
                    }
                }
            }
            .padding(.horizontal, AppMetrics.horizontalPadding(isRegular: isRegular))
            .padding(.vertical, 8)
        }
        .scrollIndicators(.hidden)
    }
}

private struct NativeFilterChip: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        if isSelected {
            Button(title, action: action)
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .tint(.primary)
                .foregroundStyle(Color(uiColor: .systemBackground))
                .hoverEffect(.highlight)
        } else {
            Button(title, action: action)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .tint(.secondary)
                .hoverEffect(.highlight)
        }
    }
}

private struct LiveListContent: View {
    let rooms: [LiveRoomCard]
    let followingRooms: [LiveRoomCard]
    let state: LoadState
    let isRegular: Bool
    let isLoadingMore: Bool
    let loadMoreError: String?
    let hasMore: Bool
    let onReload: () async -> Void
    let onLoadMore: () -> Void

    var body: some View {
        if case .failed(let msg) = state, rooms.isEmpty {
            ErrorStateView(message: msg, retry: onReload)
        } else if rooms.isEmpty {
            if state.isLoading || state == .idle {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("暂无直播", systemImage: "dot.radiowaves.left.and.right")
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !followingRooms.isEmpty {
                        LiveFollowingStrip(rooms: followingRooms, isRegular: isRegular)
                    }

                    LazyVGrid(
                        columns: AppMetrics.videoGridColumns(isRegular: isRegular),
                        spacing: isRegular ? 22 : 18
                    ) {
                        ForEach(rooms) { room in
                            NavigationLink {
                                LivePlayerView(room: room)
                            } label: {
                                LiveGridCard(room: room)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, AppMetrics.horizontalPadding(isRegular: isRegular))
                }
                .padding(.top, 8)
                .padding(.bottom, 24)

                PaginationFooter(
                    isLoadingMore: isLoadingMore,
                    loadMoreError: loadMoreError,
                    hasMore: hasMore,
                    onLoadMore: onLoadMore
                )
            }
            .refreshable {
                await onReload()
            }
        }
    }
}

private struct LiveFollowingStrip: View {
    let rooms: [LiveRoomCard]
    let isRegular: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("关注正在直播")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, AppMetrics.horizontalPadding(isRegular: isRegular))

            ScrollView(.horizontal) {
                LazyHStack(spacing: 14) {
                    ForEach(rooms) { room in
                        NavigationLink {
                            LivePlayerView(room: room)
                        } label: {
                            VStack(spacing: 6) {
                                RemoteImage(url: room.faceURL, targetPixelWidth: 96)
                                    .frame(width: 52, height: 52)
                                    .clipShape(Circle())
                                    .padding(2)
                                    .overlay {
                                        Circle()
                                            .strokeBorder(Color.biliPinkText, lineWidth: 2)
                                    }
                                Text(room.uname)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .frame(width: 60)
                            }
                            .hoverEffect(.highlight)
                        }
                        .buttonStyle(.plain)
                        .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                            content
                                .scaleEffect(phase.isIdentity ? 1 : 0.94)
                                .opacity(phase.isIdentity ? 1 : 0.82)
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)
            .contentMargins(.horizontal, AppMetrics.horizontalPadding(isRegular: isRegular), for: .scrollContent)
        }
    }
}

struct LiveGridCard: View {
    let room: LiveRoomCard

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VideoCover(
                url: room.coverURL,
                duration: 0,
                cornerRadius: AppMetrics.mediaRadius,
                liveBadge: "直播",
                trailingText: "\(Formatters.count(room.online))人气"
            )
            Text(room.title)
                .font(.subheadline.weight(.medium))
                .lineLimit(2, reservesSpace: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(.primary)
            HStack(spacing: 4) {
                Text(room.uname)
                    .lineLimit(1)
                if !room.areaName.isEmpty {
                    Text("·")
                    Text(room.areaName)
                        .lineLimit(1)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .hoverEffect(.highlight)
        .accessibilityElement(children: .combine)
    }
}

private struct PaginationFooter: View {
    let isLoadingMore: Bool
    let loadMoreError: String?
    let hasMore: Bool
    let onLoadMore: () -> Void

    var body: some View {
        if isLoadingMore {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
        } else if let loadMoreError {
            VStack(spacing: 8) {
                Text(loadMoreError)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("重试", action: onLoadMore)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
        } else if hasMore {
            Color.clear
                .frame(height: 1)
                .onAppear(perform: onLoadMore)
        }
    }
}

struct BangumiIndexView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var mode: BangumiBrowseMode = .index
    @State private var items: [BangumiCard] = []
    @State private var timelineDays: [BangumiTimelineDay] = []
    @State private var timelineState: LoadState = .idle
    @State private var state: LoadState = .idle
    @State private var seasonType = 1
    @State private var order = 3
    @State private var page = 1
    @State private var hasMore = false
    @State private var isLoadingMore = false
    @State private var loadMoreError: String?
    @State private var seenSeasonIDs: Set<Int64> = []
    @State private var loadToken = 0

    fileprivate enum BangumiBrowseMode: String, CaseIterable {
        case index = "索引"
        case timeline = "时间表"
    }

    private var isRegular: Bool {
        horizontalSizeClass == .regular
    }

    var body: some View {
        Group {
            if mode == .index {
                BangumiIndexContent(
                    items: items,
                    state: state,
                    isRegular: isRegular,
                    isLoadingMore: isLoadingMore,
                    loadMoreError: loadMoreError,
                    hasMore: hasMore,
                    onReload: { await load() },
                    onLoadMore: { Task { await loadMore() } }
                )
            } else {
                BangumiTimelineContent(
                    days: timelineDays,
                    state: timelineState,
                    onReload: { await loadTimeline() }
                )
            }
        }
        .scrollEdgeEffectStyle(.soft, for: .all)
        .safeAreaBar(edge: .top, spacing: 0) {
            BangumiFilterBar(
                mode: $mode,
                seasonType: seasonType,
                order: order,
                isRegular: isRegular,
                onSelectSeasonType: { value in
                    guard value != seasonType else { return }
                    seasonType = value
                    Task { await load() }
                },
                onSelectOrder: { value in
                    guard value != order else { return }
                    order = value
                    Task { await load() }
                }
            )
        }
        .task(id: mode) {
            if mode == .index, state == .idle {
                await load()
            } else if mode == .timeline, timelineState == .idle {
                await loadTimeline()
            }
        }
    }

    private func loadTimeline() async {
        timelineState = .loading
        do {
            timelineDays = try await BiliAPI.bangumiTimeline(types: 1)
            timelineState = .loaded
        } catch {
            timelineState = .failed(error.localizedDescription)
        }
    }

    private func load() async {
        loadToken += 1
        let currentToken = loadToken
        state = .loading
        items = []
        seenSeasonIDs = []
        page = 1
        hasMore = false
        loadMoreError = nil
        do {
            let result = try await BiliAPI.bangumiIndex(
                page: 1,
                seasonType: seasonType,
                order: order
            )
            guard currentToken == loadToken else { return }
            items = result.items
            seenSeasonIDs = Set(result.items.map(\.seasonId))
            page = 1
            hasMore = result.hasMore
            state = .loaded
        } catch {
            guard currentToken == loadToken else { return }
            state = .failed(error.localizedDescription)
        }
    }

    private func loadMore() async {
        guard state == .loaded, hasMore, !isLoadingMore else { return }
        let currentToken = loadToken
        isLoadingMore = true
        loadMoreError = nil
        defer { isLoadingMore = false }

        do {
            let nextPage = page + 1
            let result = try await BiliAPI.bangumiIndex(
                page: nextPage,
                seasonType: seasonType,
                order: order
            )
            guard currentToken == loadToken else { return }
            let fresh = result.items.filter { seenSeasonIDs.insert($0.seasonId).inserted }
            items.append(contentsOf: fresh)
            page = nextPage
            hasMore = result.hasMore && !fresh.isEmpty
        } catch {
            guard currentToken == loadToken else { return }
            loadMoreError = error.localizedDescription
        }
    }
}

private struct BangumiFilterOption: Identifiable {
    let value: Int
    let title: String

    var id: Int { value }
}

private struct BangumiFilterBar: View {
    @Binding var mode: BangumiIndexView.BangumiBrowseMode
    let seasonType: Int
    let order: Int
    let isRegular: Bool
    let onSelectSeasonType: (Int) -> Void
    let onSelectOrder: (Int) -> Void

    private static let seasonTypeOptions: [BangumiFilterOption] = [
        BangumiFilterOption(value: 1, title: "番剧"),
        BangumiFilterOption(value: 4, title: "国创"),
        BangumiFilterOption(value: 2, title: "电影"),
        BangumiFilterOption(value: 3, title: "纪录片"),
        BangumiFilterOption(value: 5, title: "电视剧"),
        BangumiFilterOption(value: 7, title: "综艺"),
    ]

    private static let orderOptions: [BangumiFilterOption] = [
        BangumiFilterOption(value: 3, title: "追剧人数"),
        BangumiFilterOption(value: 4, title: "最高评分"),
        BangumiFilterOption(value: 2, title: "播放量"),
        BangumiFilterOption(value: 0, title: "更新时间"),
    ]

    private var seasonTypeLabel: String {
        Self.seasonTypeOptions.first { $0.value == seasonType }?.title ?? "番剧"
    }

    private var orderLabel: String {
        Self.orderOptions.first { $0.value == order }?.title ?? "追剧人数"
    }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                Picker("浏览模式", selection: $mode) {
                    ForEach(BangumiIndexView.BangumiBrowseMode.allCases, id: \.self) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 152)

                if mode == .index {
                    Menu {
                        ForEach(Self.seasonTypeOptions) { option in
                            Button {
                                onSelectSeasonType(option.value)
                            } label: {
                                if seasonType == option.value {
                                    Label(option.title, systemImage: "checkmark")
                                } else {
                                    Text(option.title)
                                }
                            }
                        }
                    } label: {
                        Label(seasonTypeLabel, systemImage: "square.grid.2x2")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .tint(.secondary)

                    Menu {
                        ForEach(Self.orderOptions) { option in
                            Button {
                                onSelectOrder(option.value)
                            } label: {
                                if order == option.value {
                                    Label(option.title, systemImage: "checkmark")
                                } else {
                                    Text(option.title)
                                }
                            }
                        }
                    } label: {
                        Label(orderLabel, systemImage: "arrow.up.arrow.down")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .tint(.secondary)
                }
            }
            .padding(.horizontal, AppMetrics.horizontalPadding(isRegular: isRegular))
            .padding(.vertical, 8)
        }
        .scrollIndicators(.hidden)
    }
}

private struct BangumiTimelineContent: View {
    let days: [BangumiTimelineDay]
    let state: LoadState
    let onReload: () async -> Void

    private var nonEmptyDays: [BangumiTimelineDay] {
        days.filter { !$0.episodes.isEmpty }
    }

    var body: some View {
        let activeDays = nonEmptyDays
        if case .failed(let msg) = state, activeDays.isEmpty {
            ErrorStateView(message: msg, retry: onReload)
        } else if activeDays.isEmpty {
            if state == .idle || state.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("暂无放送时间表", systemImage: "calendar")
            }
        } else {
            List {
                ForEach(activeDays) { day in
                    Section {
                        ForEach(day.episodes) { ep in
                            NavigationLink {
                                BangumiDetailView(seasonId: ep.seasonId, titleHint: ep.title)
                            } label: {
                                HStack(spacing: 12) {
                                    RemoteImage(url: ep.coverURL, targetPixelWidth: 160)
                                        .frame(width: 48, height: 48)
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        .hairlineBorder(cornerRadius: 8)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(ep.title)
                                            .font(.subheadline.weight(.medium))
                                            .lineLimit(1)
                                        HStack(spacing: 6) {
                                            if !ep.pubTime.isEmpty {
                                                Text(ep.pubTime)
                                                    .monospacedDigit()
                                            }
                                            if !ep.pubIndex.isEmpty {
                                                Text(ep.pubIndex)
                                            }
                                        }
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    } header: {
                        Text(day.dateLabel)
                            .foregroundStyle(day.isToday ? Color.biliPinkText : .secondary)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .refreshable {
                await onReload()
            }
        }
    }
}

private struct BangumiIndexContent: View {
    let items: [BangumiCard]
    let state: LoadState
    let isRegular: Bool
    let isLoadingMore: Bool
    let loadMoreError: String?
    let hasMore: Bool
    let onReload: () async -> Void
    let onLoadMore: () -> Void

    var body: some View {
        if case .failed(let msg) = state, items.isEmpty {
            ErrorStateView(message: msg, retry: onReload)
        } else if items.isEmpty {
            if state.isLoading || state == .idle {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("暂无内容", systemImage: "tv")
            }
        } else {
            ScrollView {
                LazyVGrid(
                    columns: AppMetrics.posterGridColumns(isRegular: isRegular),
                    spacing: isRegular ? 20 : 16
                ) {
                    ForEach(items) { item in
                        NavigationLink {
                            BangumiDetailView(seasonId: item.seasonId, titleHint: item.title)
                        } label: {
                            BangumiPosterCard(item: item)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, AppMetrics.horizontalPadding(isRegular: isRegular))
                .padding(.top, 8)
                .padding(.bottom, 24)

                PaginationFooter(
                    isLoadingMore: isLoadingMore,
                    loadMoreError: loadMoreError,
                    hasMore: hasMore,
                    onLoadMore: onLoadMore
                )
            }
            .refreshable {
                await onReload()
            }
        }
    }
}

struct BangumiPosterCard: View {
    let item: BangumiCard

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear
                .aspectRatio(3 / 4, contentMode: .fit)
                .overlay {
                    RemoteImage(url: item.coverURL, targetPixelWidth: 420)
                }
                .clipShape(RoundedRectangle(cornerRadius: AppMetrics.compactRadius, style: .continuous))
                .hairlineBorder(cornerRadius: AppMetrics.compactRadius)
                .overlay(alignment: .bottomTrailing) {
                    if let score = item.score, !score.isEmpty {
                        Text(score)
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.74), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .padding(6)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if let badge = item.badge, !badge.isEmpty {
                        Text(badge)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.biliPinkText.opacity(0.92), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            .padding(5)
                    }
                }

            Text(item.title)
                .font(.caption.weight(.medium))
                .lineLimit(2, reservesSpace: true)
                .foregroundStyle(.primary)

            if !item.indexShow.isEmpty {
                Text(item.indexShow)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .contentShape(Rectangle())
        .hoverEffect(.highlight)
        .accessibilityElement(children: .combine)
    }
}

struct BangumiDetailView: View {
    let seasonId: Int64
    var titleHint: String = "番剧"

    @Environment(AuthStore.self) private var auth
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var activeSeasonId: Int64
    @State private var detail: BangumiDetail?
    @State private var isFollowed = false
    @State private var state: LoadState = .idle
    @State private var showLogin = false
    @State private var toastMessage: String?

    init(seasonId: Int64, titleHint: String = "番剧") {
        self.seasonId = seasonId
        self.titleHint = titleHint
        _activeSeasonId = State(initialValue: seasonId)
    }

    private var isRegular: Bool {
        horizontalSizeClass == .regular
    }

    var body: some View {
        Group {
            if case .failed(let msg) = state {
                ErrorStateView(message: msg) {
                    await load(season: activeSeasonId)
                }
            } else if let detail {
                BangumiDetailContent(
                    detail: detail,
                    isFollowed: isFollowed,
                    isRegular: isRegular,
                    onSelectSeason: { season in
                        guard season != activeSeasonId else { return }
                        activeSeasonId = season
                        Task { await load(season: season) }
                    },
                    onToggleFollow: {
                        if auth.isLoggedIn {
                            Task { await toggleFollow(detail.seasonId) }
                        } else {
                            showLogin = true
                        }
                    }
                )
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(uiColor: .systemBackground))
        .navigationTitle(detail?.title ?? titleHint)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(.visible, for: .navigationBar)
        .sheet(isPresented: $showLogin) {
            LoginView()
        }
        .toast($toastMessage)
        .task {
            if state == .idle {
                await load(season: activeSeasonId)
            }
        }
    }

    private func toggleFollow(_ seasonId: Int64) async {
        let target = !isFollowed
        do {
            try await BiliAPI.followBangumi(seasonId: seasonId, follow: target)
            isFollowed = target
            toastMessage = target ? "已追番" : "已取消追番"
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            toastMessage = error.localizedDescription
        }
    }

    private func load(season: Int64) async {
        state = .loading
        do {
            async let detailTask = BiliAPI.bangumiDetail(seasonId: season)
            async let followTask = auth.isLoggedIn ? BiliAPI.bangumiUserStatus(seasonId: season) : false
            detail = try await detailTask
            isFollowed = await followTask
            state = .loaded
        } catch {
            state = .failed(error.localizedDescription)
        }
    }
}

private struct BangumiDetailContent: View {
    let detail: BangumiDetail
    let isFollowed: Bool
    let isRegular: Bool
    let onSelectSeason: (Int64) -> Void
    let onToggleFollow: () -> Void

    var body: some View {
        let padding = AppMetrics.horizontalPadding(isRegular: isRegular)
        ScrollView {
            VStack(alignment: .leading, spacing: isRegular ? 22 : 18) {
                BangumiHeroHeader(
                    detail: detail,
                    isFollowed: isFollowed,
                    isRegular: isRegular,
                    onToggleFollow: onToggleFollow
                )
                .padding(.horizontal, padding)
                .padding(.top, isRegular ? 20 : 12)
                .padding(.bottom, 10)
                .background {
                    if let coverURL = detail.coverURL {
                        RemoteImage(url: coverURL, targetPixelWidth: 420, showsPlaceholderBackground: false)
                            .blur(radius: 36)
                            .opacity(0.28)
                            .overlay {
                                LinearGradient(
                                    colors: [.clear, Color(uiColor: .systemBackground)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            }
                            .clipped()
                            .backgroundExtensionEffect()
                    }
                }

                if detail.seasons.count > 1 {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(detail.seasons) { season in
                                NativeFilterChip(
                                    title: season.seasonTitle,
                                    isSelected: season.seasonId == detail.seasonId
                                ) {
                                    onSelectSeason(season.seasonId)
                                }
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .contentMargins(.horizontal, padding, for: .scrollContent)
                }

                if !detail.evaluate.isEmpty {
                    Text(detail.evaluate)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentCard()
                        .padding(.horizontal, padding)
                }

                if !detail.episodes.isEmpty {
                    BangumiEpisodesSection(detail: detail, isRegular: isRegular)
                        .padding(.horizontal, padding)
                }
            }
            .padding(.bottom, 32)
            .readableColumn(maxWidth: AppMetrics.wideHeaderMaxWidth)
        }
        .scrollEdgeEffectStyle(.soft, for: .all)
    }
}

private struct BangumiHeroHeader: View {
    let detail: BangumiDetail
    let isFollowed: Bool
    let isRegular: Bool
    let onToggleFollow: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: isRegular ? 20 : 14) {
            RemoteImage(url: detail.coverURL, targetPixelWidth: 420)
                .frame(width: isRegular ? 132 : 104, height: isRegular ? 176 : 138)
                .clipShape(RoundedRectangle(cornerRadius: AppMetrics.mediaRadius, style: .continuous))
                .hairlineBorder(cornerRadius: AppMetrics.mediaRadius)

            VStack(alignment: .leading, spacing: 8) {
                Text(detail.title)
                    .font(isRegular ? .title2.weight(.bold) : .title3.weight(.bold))
                    .fixedSize(horizontal: false, vertical: true)

                if let score = detail.score, score > 0 {
                    HStack(spacing: 4) {
                        Text(String(format: "%.1f 分", score))
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(.orange)
                        if let count = detail.ratingCount, count > 0 {
                            Text("(\(Formatters.count(count))人评)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if let desc = detail.indexShow, !desc.isEmpty {
                    Text(desc)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 4)

                HStack(spacing: 10) {
                    if let firstEp = detail.episodes.first {
                        let ctx = BangumiPlaybackContext(
                            seasonId: detail.seasonId,
                            seasonTitle: detail.title,
                            episodes: detail.episodes,
                            initialEpisodeId: firstEp.id
                        )
                        VideoLink(
                            video: BangumiEpisodeRow.videoCard(for: firstEp, detail: detail),
                            bangumiContext: ctx
                        ) {
                            Label("立即观看", systemImage: "play.fill")
                                .font(.footnote.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .controlSize(.regular)
                    }

                    Button(action: onToggleFollow) {
                        Label(
                            isFollowed ? "已追番" : "追番",
                            systemImage: isFollowed ? "heart.fill" : "heart"
                        )
                        .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.regular)
                    .tint(isFollowed ? .biliPinkText : .secondary)
                }
            }
        }
    }
}

private struct BangumiEpisodesSection: View {
    let detail: BangumiDetail
    let isRegular: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("正片选集")
                    .font(.headline)
                Spacer()
                Text("共 \(detail.episodes.count) 话")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if isRegular {
                LazyVGrid(
                    columns: AppMetrics.episodeGridColumns(isRegular: true),
                    spacing: 10
                ) {
                    ForEach(detail.episodes) { ep in
                        BangumiEpisodeRow(ep: ep, detail: detail)
                    }
                }
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(detail.episodes) { ep in
                        BangumiEpisodeRow(ep: ep, detail: detail)
                    }
                }
            }
        }
    }
}

private struct BangumiEpisodeRow: View {
    let ep: BangumiEpisode
    let detail: BangumiDetail

    static func videoCard(for ep: BangumiEpisode, detail: BangumiDetail) -> VideoCard {
        VideoCard(
            bvid: ep.bvid,
            title: "\(detail.title) 第\(ep.title)话 \(ep.longTitle)",
            coverURL: ep.coverURL ?? detail.coverURL,
            duration: 0,
            ownerName: detail.title,
            ownerFaceURL: nil,
            views: 0,
            danmakus: 0,
            aid: ep.aid > 0 ? ep.aid : nil
        )
    }

    var body: some View {
        let ctx = BangumiPlaybackContext(
            seasonId: detail.seasonId,
            seasonTitle: detail.title,
            episodes: detail.episodes,
            initialEpisodeId: ep.id
        )
        VideoLink(
            video: Self.videoCard(for: ep, detail: detail),
            bangumiContext: ctx
        ) {
            HStack(spacing: 12) {
                if let epCover = ep.coverURL {
                    RemoteImage(url: epCover, targetPixelWidth: 240)
                        .frame(width: 96, height: 54)
                        .clipShape(ConcentricRectangle(corners: .concentric(minimum: .fixed(6)), isUniform: true))
                        .hairlineBorder(cornerRadius: 8)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("第 \(ep.title) 话")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if let badge = ep.badge, !badge.isEmpty {
                            Text(badge)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color.biliPinkText)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.biliPinkText.opacity(0.12), in: Capsule())
                        }
                    }
                    if !ep.longTitle.isEmpty {
                        Text(ep.longTitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "play.fill")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .contentCard(cornerRadius: AppMetrics.controlRadius, padding: 10)
            .hoverEffect(.highlight)
        }
        .buttonStyle(.plain)
    }
}

struct MyBangumiView: View {
    let mid: Int64
    var hidesTabBar: Bool = true

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var followType = 1
    @State private var items: [BangumiCard] = []
    @State private var state: LoadState = .idle
    @State private var page = 1
    @State private var hasMore = false
    @State private var isLoadingMore = false

    private var isRegular: Bool {
        horizontalSizeClass == .regular
    }

    var body: some View {
        MyBangumiContent(
            items: items,
            state: state,
            followType: followType,
            isRegular: isRegular,
            isLoadingMore: isLoadingMore,
            hasMore: hasMore,
            onReload: { await load() },
            onLoadMore: { Task { await loadMore() } }
        )
        .scrollEdgeEffectStyle(.soft, for: .all)
        .safeAreaBar(edge: .top, spacing: 0) {
            HStack {
                Picker("类型", selection: $followType) {
                    Text("追番").tag(1)
                    Text("追剧").tag(2)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: isRegular ? 320 : .infinity)

                if isRegular {
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, AppMetrics.horizontalPadding(isRegular: isRegular))
            .padding(.vertical, 8)
        }
        .navigationTitle(followType == 1 ? "我的追番" : "我的追剧")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: followType) {
            items = []
            hasMore = false
            await load()
        }
    }

    private func load() async {
        state = .loading
        page = 1
        do {
            let result = try await BiliAPI.myFollowedBangumi(mid: mid, type: followType, page: 1)
            items = result.items
            hasMore = result.hasMore
            state = .loaded
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private func loadMore() async {
        guard state == .loaded, hasMore, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let next = page + 1
        if let result = try? await BiliAPI.myFollowedBangumi(mid: mid, type: followType, page: next) {
            let existing = Set(items.map(\.seasonId))
            let fresh = result.items.filter { !existing.contains($0.seasonId) }
            items.append(contentsOf: fresh)
            page = next
            hasMore = result.hasMore && !fresh.isEmpty
        }
    }
}

private struct MyBangumiContent: View {
    let items: [BangumiCard]
    let state: LoadState
    let followType: Int
    let isRegular: Bool
    let isLoadingMore: Bool
    let hasMore: Bool
    let onReload: () async -> Void
    let onLoadMore: () -> Void

    var body: some View {
        if case .failed(let msg) = state, items.isEmpty {
            ErrorStateView(message: msg, retry: onReload)
        } else if items.isEmpty {
            if state == .idle || state.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(
                    followType == 1 ? "还没有追番" : "还没有追剧",
                    systemImage: "tv"
                )
            }
        } else {
            ScrollView {
                LazyVGrid(
                    columns: AppMetrics.posterGridColumns(isRegular: isRegular),
                    spacing: isRegular ? 20 : 16
                ) {
                    ForEach(items) { item in
                        NavigationLink {
                            BangumiDetailView(seasonId: item.seasonId, titleHint: item.title)
                        } label: {
                            BangumiPosterCard(item: item)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, AppMetrics.horizontalPadding(isRegular: isRegular))
                .padding(.top, 8)
                .padding(.bottom, 24)

                PaginationFooter(
                    isLoadingMore: isLoadingMore,
                    loadMoreError: nil,
                    hasMore: hasMore,
                    onLoadMore: onLoadMore
                )
            }
            .refreshable {
                await onReload()
            }
        }
    }
}
