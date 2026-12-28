import SwiftUI

struct SearchView: View {
    var isRootTab: Bool = false
    var initialKeyword: String? = nil

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dismissSearch) private var dismissSearch
    @Environment(PlayerPresentationRouter.self) private var playerRouter: PlayerPresentationRouter?
    @Environment(\.playerZoomNamespace) private var sharedZoomNamespace
    @Environment(\.isInsidePlayerModal) private var isInsidePlayerModal
    @State private var viewModel = SearchViewModel()
    @State private var selectedVideo: VideoCard?
    @State private var directTarget: BiliLinkTarget?
    @State private var didApplyInitial = false
    @State private var linkTask: Task<Void, Never>?
    @State private var linkRequestID = UUID()
    @State private var isResolvingLink = false
    @State private var linkError: String?
    @Namespace private var localZoomNamespace

    private var isRegular: Bool {
        horizontalSizeClass == .regular
    }

    private var currentResultsEmpty: Bool {
        switch viewModel.scope {
        case .video: return viewModel.items.isEmpty
        case .user: return viewModel.users.isEmpty
        case .bangumi: return viewModel.bangumis.isEmpty
        case .mediaFT: return viewModel.mediaFTs.isEmpty
        case .live: return viewModel.liveRooms.isEmpty
        }
    }

    private var scopeBinding: Binding<SearchScope> {
        Binding(
            get: { viewModel.scope },
            set: { newScope in
                guard newScope != viewModel.scope else { return }
                Task { await viewModel.setScope(newScope) }
            }
        )
    }

    var body: some View {
        Group {
            if viewModel.state == .idle {
                SearchLandingView(
                    recentKeywords: viewModel.recentKeywords,
                    hotItems: viewModel.hotItems,
                    isRegular: isRegular,
                    onSearch: { word in Task { await viewModel.search(word) } },
                    onClearRecent: viewModel.clearRecent
                )
            } else if case .failed(let message) = viewModel.state, currentResultsEmpty {
                ErrorStateView(title: "搜索失败", message: message) {
                    await viewModel.search()
                }
            } else if viewModel.state.isLoading, currentResultsEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if currentResultsEmpty {
                ContentUnavailableView.search(text: viewModel.trimmedKeyword)
            } else {
                SearchResultsView(
                    viewModel: viewModel,
                    isRegular: isRegular,
                    zoomNamespace: (!isInsidePlayerModal ? sharedZoomNamespace : nil) ?? localZoomNamespace,
                    onSelectVideo: { video, sourceID in
                        dismissSearch()
                        if !isInsidePlayerModal, let playerRouter, sharedZoomNamespace != nil {
                            playerRouter.present(video: video, sourceID: sourceID)
                        } else {
                            selectedVideo = video
                        }
                    }
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .safeAreaBar(edge: .top, spacing: 0) {
            if viewModel.state != .idle && viewModel.scope == .video {
                SearchFilterStrip(viewModel: viewModel, isRegular: isRegular)
            }
        }
        .navigationTitle("搜索")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(.visible, for: .navigationBar)
        .searchable(
            text: $viewModel.keyword,
            placement: .automatic,
            prompt: viewModel.defaultPrompt
        )
        .searchScopes(scopeBinding, activation: .automatic) {
            ForEach(SearchScope.allCases, id: \.self) { scope in
                Text(scope.rawValue).tag(scope)
            }
        }
        .searchSuggestions {
            ForEach(viewModel.suggestions(for: viewModel.keyword), id: \.self) { suggestion in
                Text(suggestion)
                    .searchCompletion(suggestion)
            }
        }
        .onSubmit(of: .search, submitSearch)
        .errorAlert($linkError, title: "链接打开失败")
        .overlay {
            if isResolvingLink {
                ProgressView("正在解析链接")
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .onDisappear { cancelLinkResolution() }
        .onChange(of: viewModel.keyword) { _, value in
            cancelLinkResolution()
            if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                viewModel.reset()
            } else {
                Task { await viewModel.refreshRemoteSuggestions() }
            }
        }
        .task {
            await viewModel.loadHotKeywords()
            if !didApplyInitial, let initialKeyword, !initialKeyword.isEmpty {
                didApplyInitial = true
                await viewModel.search(initialKeyword)
            }
        }
        .navigationDestination(item: $selectedVideo) { video in
            PlayerView(card: video)
                .id(video.bvid)
                .navigationTransition(.zoom(sourceID: "search-\(video.bvid)", in: localZoomNamespace))
        }
        .sensoryFeedback(.selection, trigger: viewModel.scope)
        .sensoryFeedback(.selection, trigger: viewModel.order)
        .sensoryFeedback(.selection, trigger: viewModel.duration)
        .navigationDestination(item: $directTarget) { target in
            BiliLinkDestination(target: target)
        }
    }
    private func cancelLinkResolution() {
        linkTask?.cancel()
        linkTask = nil
        linkRequestID = UUID()
        isResolvingLink = false
    }

    private func submitSearch() {
        cancelLinkResolution()
        let keyword = viewModel.keyword
        let requestID = linkRequestID
        isResolvingLink = true
        linkTask = Task {
            defer {
                if requestID == linkRequestID { isResolvingLink = false }
            }
            do {
                let target = try await BiliLinkResolver.resolve(keyword)
                try Task.checkCancellation()
                guard requestID == linkRequestID, keyword == viewModel.keyword else { return }
                if let target {
                    dismissSearch()
                    directTarget = target
                } else {
                    isResolvingLink = false
                    linkTask = nil
                    Task { await viewModel.search() }
                }
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled, requestID == linkRequestID else { return }
                linkError = error.localizedDescription
            }
        }
    }
}

struct BiliLinkDestination: View {
    let target: BiliLinkTarget

    var body: some View {
            switch target {
            case .video(let bvid):
                PlayerView(card: VideoCard(
                    bvid: bvid,
                    title: bvid,
                    coverURL: nil,
                    duration: 0,
                    ownerName: "",
                    ownerFaceURL: nil,
                    views: 0,
                    danmakus: 0
                )).id(bvid)
            case .videoPage(let bvid, let page):
                PlayerView(card: VideoCard(
                    bvid: bvid, title: bvid, coverURL: nil, duration: 0,
                    ownerName: "", ownerFaceURL: nil, views: 0, danmakus: 0
                ), initialPage: page).id("\(bvid)-\(page)")
            case .bangumiEpisode(let episodeId):
                BangumiEpisodeDestination(episodeId: episodeId)
            case .bangumi(let seasonId):
                BangumiDetailView(seasonId: seasonId)
            case .live(let roomId):
                LivePlayerView(roomId: roomId)
            case .user(let mid):
                UserProfileView(mid: mid)
            }
    }
}

private struct BangumiEpisodeDestination: View {
    let episodeId: Int64
    @State private var detail: BangumiDetail?
    @State private var errorMessage: String?
    @State private var attempt = 0

    var body: some View {
        Group {
            if let detail, let episode = detail.episodes.first(where: { $0.id == episodeId }) {
                PlayerView(
                    card: VideoCard(
                        bvid: episode.bvid, title: detail.title,
                        coverURL: episode.coverURL ?? detail.coverURL, duration: 0,
                        ownerName: "", ownerFaceURL: nil, views: 0, danmakus: 0, aid: episode.aid
                    ),
                    bangumiContext: BangumiPlaybackContext(
                        seasonId: detail.seasonId, seasonTitle: detail.title,
                        episodes: detail.episodes, initialEpisodeId: episodeId
                    )
                )
            } else if let errorMessage {
                ContentUnavailableView {
                    Label("剧集加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("重试") { attempt += 1 }
                }
            } else {
                ProgressView("正在加载剧集")
            }
        }
        .task(id: "\(episodeId)-\(attempt)") {
            detail = nil
            errorMessage = nil
            do {
                let result = try await BiliAPI.bangumiDetail(episodeId: episodeId)
                try Task.checkCancellation()
                guard result.episodes.contains(where: { $0.id == episodeId }) else {
                    errorMessage = "该剧集当前不可用"
                    return
                }
                detail = result
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct SearchLandingView: View {
    let recentKeywords: [String]
    let hotItems: [HotSearchItem]
    let isRegular: Bool
    let onSearch: (String) -> Void
    let onClearRecent: () -> Void

    var body: some View {
        if recentKeywords.isEmpty, hotItems.isEmpty {
            ContentUnavailableView {
                Label("搜索哔哩哔哩", systemImage: "magnifyingglass")
            } description: {
                Text("输入关键词，或直接粘贴 BV 号 / 链接跳转")
            }
        } else {
            ScrollView {
                Group {
                    if isRegular {
                        HStack(alignment: .top, spacing: 20) {
                            if !recentKeywords.isEmpty {
                                SearchRecentSection(
                                    keywords: recentKeywords,
                                    isRegular: true,
                                    onSearch: onSearch,
                                    onClear: onClearRecent
                                )
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                            }
                            if !hotItems.isEmpty {
                                SearchHotSection(
                                    items: hotItems,
                                    onSearch: onSearch
                                )
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                            }
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 20) {
                            if !recentKeywords.isEmpty {
                                SearchRecentSection(
                                    keywords: recentKeywords,
                                    isRegular: false,
                                    horizontalPadding: AppMetrics.pageMargin,
                                    onSearch: onSearch,
                                    onClear: onClearRecent
                                )
                            }
                            if !hotItems.isEmpty {
                                SearchHotSection(
                                    items: hotItems,
                                    onSearch: onSearch
                                )
                                .padding(.horizontal, AppMetrics.pageMargin)
                            }
                        }
                    }
                }
                .padding(.horizontal, isRegular ? AppMetrics.regularPageMargin : 0)
                .padding(.top, isRegular ? 20 : 12)
                .padding(.bottom, 28)
                .readableColumn(maxWidth: AppMetrics.wideHeaderMaxWidth)
            }
            .background(Color(uiColor: .systemBackground))
            .scrollDismissesKeyboard(.immediately)
        }
    }
}

private struct SearchRecentSection: View {
    let keywords: [String]
    let isRegular: Bool
    var horizontalPadding: CGFloat = 0
    let onSearch: (String) -> Void
    let onClear: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("最近搜索")
                    .font(.headline)
                Spacer()
                Button("清空", action: onClear)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, horizontalPadding)

            if isRegular {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 110, maximum: 200), spacing: 8)],
                    alignment: .leading,
                    spacing: 8
                ) {
                    ForEach(keywords, id: \.self) { word in
                        Button {
                            onSearch(word)
                        } label: {
                            Text(word)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .tint(.secondary)
                        .hoverEffect(.highlight)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentCard()
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(keywords, id: \.self) { word in
                            Button {
                                onSearch(word)
                            } label: {
                                Text(word)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .frame(maxWidth: 180)
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                            .tint(.secondary)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .contentMargins(.horizontal, horizontalPadding, for: .scrollContent)
            }
        }
    }
}

private struct SearchHotSection: View {
    let items: [HotSearchItem]
    let onSearch: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("热搜")
                .font(.headline)

            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    Button {
                        onSearch(item.keyword)
                    } label: {
                        HStack(spacing: 12) {
                            Text("\(index + 1)")
                                .font(.subheadline.monospacedDigit().weight(.bold))
                                .foregroundStyle(index < 3 ? Color.biliPinkText : .secondary)
                                .frame(width: 22, alignment: .trailing)

                            Text(item.showName)
                                .font(.subheadline)
                                .foregroundStyle(Color(uiColor: .label))
                                .lineLimit(1)

                            if let iconURL = item.iconURL {
                                RemoteImage(url: iconURL, contentMode: .fit, targetPixelWidth: 64)
                                    .frame(width: 16, height: 16)
                                    .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                            }

                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 9)
                        .contentShape(Rectangle())
                        .hoverEffect(.highlight)
                    }
                    .buttonStyle(.plain)

                    if index + 1 < items.count {
                        Divider()
                            .padding(.leading, 34)
                    }
                }
            }
            .contentCard(padding: 10)
        }
    }
}

private struct SearchFilterOption<Value: Hashable>: Identifiable {
    let value: Value
    let title: String

    var id: Value { value }
}

private struct SearchFilterStrip: View {
    let viewModel: SearchViewModel
    let isRegular: Bool

    private static let orderOptions: [SearchFilterOption<String>] = [
        SearchFilterOption(value: "totalrank", title: "综合排序"),
        SearchFilterOption(value: "click", title: "播放最多"),
        SearchFilterOption(value: "pubdate", title: "最新发布"),
    ]

    private static let durationOptions: [SearchFilterOption<Int>] = [
        SearchFilterOption(value: 0, title: "全部时长"),
        SearchFilterOption(value: 1, title: "10 分钟以下"),
        SearchFilterOption(value: 2, title: "10-30 分钟"),
        SearchFilterOption(value: 3, title: "30-60 分钟"),
        SearchFilterOption(value: 4, title: "60 分钟以上"),
    ]

    private var orderLabel: String {
        Self.orderOptions.first { $0.value == viewModel.order }?.title ?? "综合排序"
    }

    private var durationLabel: String {
        Self.durationOptions.first { $0.value == viewModel.duration }?.title ?? "全部时长"
    }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(Self.orderOptions) { option in
                        Button {
                            Task { await viewModel.setOrder(option.value) }
                        } label: {
                            if viewModel.order == option.value {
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
                .tint(viewModel.order == "totalrank" ? .secondary : .accentColor)

                Menu {
                    ForEach(Self.durationOptions) { option in
                        Button {
                            Task { await viewModel.setDuration(option.value) }
                        } label: {
                            if viewModel.duration == option.value {
                                Label(option.title, systemImage: "checkmark")
                            } else {
                                Text(option.title)
                            }
                        }
                    }
                } label: {
                    Label(durationLabel, systemImage: "clock")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .tint(viewModel.duration == 0 ? .secondary : .accentColor)
            }
        }
        .scrollIndicators(.hidden)
        .contentMargins(.horizontal, AppMetrics.horizontalPadding(isRegular: isRegular), for: .scrollContent)
        .padding(.vertical, 8)
    }
}

private struct SearchResultsView: View {
    let viewModel: SearchViewModel
    let isRegular: Bool
    let zoomNamespace: Namespace.ID
    let onSelectVideo: (VideoCard, String) -> Void

    var body: some View {
        if isRegular {
            ScrollView {
                Group {
                    switch viewModel.scope {
                    case .video:
                        LazyVGrid(
                            columns: AppMetrics.videoGridColumns(isRegular: true),
                            spacing: 22
                        ) {
                            ForEach(viewModel.items) { video in
                                let sourceID = "search-\(video.bvid)"
                                Button {
                                    onSelectVideo(video, sourceID)
                                } label: {
                                    GridVideoCard(video: video)
                                        .matchedTransitionSource(id: sourceID, in: zoomNamespace)
                                }
                                .buttonStyle(CardPressButtonStyle())
                                .contextMenu {
                                    Button {
                                        onSelectVideo(video, sourceID)
                                    } label: {
                                        Label("播放", systemImage: "play.fill")
                                    }
                                } preview: {
                                    VideoContextPreview(video: video)
                                }
                            }
                        }

                    case .bangumi:
                        LazyVGrid(
                            columns: AppMetrics.posterGridColumns(isRegular: true),
                            spacing: 20
                        ) {
                            ForEach(viewModel.bangumis) { item in
                                NavigationLink {
                                    BangumiDetailView(seasonId: item.seasonId, titleHint: item.title)
                                } label: {
                                    BangumiPosterCard(item: item)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                    case .mediaFT:
                        LazyVGrid(
                            columns: AppMetrics.posterGridColumns(isRegular: true),
                            spacing: 20
                        ) {
                            ForEach(viewModel.mediaFTs) { item in
                                NavigationLink {
                                    BangumiDetailView(seasonId: item.seasonId, titleHint: item.title)
                                } label: {
                                    BangumiPosterCard(item: item)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                    case .live:
                        LazyVGrid(
                            columns: AppMetrics.videoGridColumns(isRegular: true),
                            spacing: 22
                        ) {
                            ForEach(viewModel.liveRooms) { room in
                                NavigationLink {
                                    LivePlayerView(room: room)
                                } label: {
                                    LiveGridCard(room: room)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                    case .user:
                        LazyVGrid(
                            columns: AppMetrics.userGridColumns(isRegular: true),
                            spacing: 14
                        ) {
                            ForEach(viewModel.users) { user in
                                NavigationLink {
                                    UserProfileView(mid: user.id)
                                } label: {
                                    SearchUserCard(user: user)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(.horizontal, AppMetrics.regularPageMargin)
                .padding(.top, 8)
                .padding(.bottom, 24)

                if viewModel.isLoadingMore {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                } else if let error = viewModel.loadMoreError {
                    VStack(spacing: 8) {
                        Text(error).font(.footnote).foregroundStyle(.secondary)
                        Button("重试加载") { Task { await viewModel.loadMore() } }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                } else if viewModel.hasMore {
                    Color.clear
                        .frame(height: 1)
                        .onAppear {
                            Task { await viewModel.loadMore() }
                        }
                }
            }
            .scrollDismissesKeyboard(.immediately)
        } else {
            List {
                switch viewModel.scope {
                case .video:
                    ForEach(viewModel.items) { video in
                        let sourceID = "search-\(video.bvid)"
                        Button {
                            onSelectVideo(video, sourceID)
                        } label: {
                            RowVideoCard(video: video)
                                .matchedTransitionSource(id: sourceID, in: zoomNamespace)
                        }
                        .buttonStyle(.plain)
                    }

                case .bangumi:
                    ForEach(viewModel.bangumis) { item in
                        SearchBangumiRow(item: item)
                    }

                case .mediaFT:
                    ForEach(viewModel.mediaFTs) { item in
                        SearchBangumiRow(item: item)
                    }

                case .live:
                    ForEach(viewModel.liveRooms) { room in
                        NavigationLink {
                            LivePlayerView(room: room)
                        } label: {
                            SearchLiveRow(room: room)
                        }
                    }

                case .user:
                    ForEach(viewModel.users) { user in
                        NavigationLink {
                            UserProfileView(mid: user.id)
                        } label: {
                            SearchUserRow(user: user)
                        }
                    }
                }

                if viewModel.isLoadingMore {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                    .listRowSeparator(.hidden)
                } else if let error = viewModel.loadMoreError {
                    VStack(spacing: 8) {
                        Text(error).font(.footnote).foregroundStyle(.secondary)
                        Button("重试加载") { Task { await viewModel.loadMore() } }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                } else if viewModel.hasMore {
                    Color.clear
                        .frame(height: 1)
                        .listRowSeparator(.hidden)
                        .onAppear {
                            Task { await viewModel.loadMore() }
                        }
                }
            }
            .listStyle(.plain)
            .scrollDismissesKeyboard(.immediately)
        }
    }
}

private struct SearchBangumiRow: View {
    let item: BangumiCard

    var body: some View {
        NavigationLink {
            BangumiDetailView(seasonId: item.seasonId, titleHint: item.title)
        } label: {
            HStack(spacing: 12) {
                RemoteImage(url: item.coverURL, targetPixelWidth: 240)
                    .frame(width: 66, height: 88)
                    .clipShape(RoundedRectangle(cornerRadius: AppMetrics.compactRadius, style: .continuous))
                    .hairlineBorder(cornerRadius: AppMetrics.compactRadius)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(2)
                    if !item.indexShow.isEmpty {
                        Text(item.indexShow)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }
}

private struct SearchLiveRow: View {
    let room: LiveRoomCard

    var body: some View {
        HStack(spacing: 12) {
            VideoCover(
                url: room.coverURL,
                duration: 0,
                cornerRadius: AppMetrics.compactRadius,
                liveBadge: "直播",
                trailingText: "\(Formatters.count(room.online))人气"
            )
            .frame(width: 136)

            VStack(alignment: .leading, spacing: 6) {
                Text(room.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                Spacer(minLength: 0)
                Text(room.uname)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if !room.areaName.isEmpty {
                    Text(room.areaName)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

private struct SearchUserRow: View {
    let user: FollowingUser

    var body: some View {
        HStack(spacing: 12) {
            RemoteImage(url: user.faceURL, targetPixelWidth: 96)
                .frame(width: 44, height: 44)
                .clipShape(Circle())
                .hairlineCircleBorder()
            VStack(alignment: .leading, spacing: 2) {
                Text(user.uname)
                    .font(.subheadline.weight(.medium))
                if let sign = user.sign, !sign.isEmpty {
                    Text(sign)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

private struct SearchUserCard: View {
    let user: FollowingUser

    var body: some View {
        HStack(spacing: 12) {
            RemoteImage(url: user.faceURL, targetPixelWidth: 96)
                .frame(width: 48, height: 48)
                .clipShape(Circle())
                .hairlineCircleBorder()

            VStack(alignment: .leading, spacing: 3) {
                Text(user.uname)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if let sign = user.sign, !sign.isEmpty {
                    Text(sign)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: AppMetrics.cardRadius, style: .continuous)
        )
        .hairlineBorder(cornerRadius: AppMetrics.cardRadius)
        .hoverEffect(.highlight)
    }
}
