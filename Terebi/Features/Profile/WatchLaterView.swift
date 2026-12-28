import Foundation
import Observation
import SwiftUI
import UIKit

@MainActor
@Observable
final class WatchLaterViewModel {
    private(set) var allItems: [WatchLaterItem] = []
    private(set) var filteredItems: [WatchLaterItem] = []
    private(set) var playableVideos: [VideoCard] = []
    var filter: WatchLaterFilter = .all {
        didSet {
            guard filter != oldValue else { return }
            recomputeFilteredItems()
        }
    }
    private(set) var state: LoadState = .idle
    private(set) var isLoadingMore = false
    private(set) var hasMore = true
    private(set) var loadMoreError: String?

    @ObservationIgnored private var nextPage = 2
    @ObservationIgnored private var hasLoadedOnce = false
    @ObservationIgnored private var seen: Set<String> = []
    @ObservationIgnored private var seenPages: Set<[String]> = []
    @ObservationIgnored private var loadedViewedParam = 0
    @ObservationIgnored private var requestToken = 0
    @ObservationIgnored private var isRefreshing = false

    @ObservationIgnored private let fetchPage: (Int, Int, Int) async throws -> WatchLaterPage

    init(fetchPage: @escaping (Int, Int, Int) async throws -> WatchLaterPage = {
        try await BiliAPI.watchLaterPage(page: $0, pageSize: $1, viewed: $2)
    }) {
        self.fetchPage = fetchPage
    }

    func loadIfNeeded() async {
        guard !hasLoadedOnce else { return }
        await load()
    }

    func selectFilter(_ newFilter: WatchLaterFilter) async {
        let needsReload = newFilter.apiViewedParam != loadedViewedParam
        filter = newFilter
        if needsReload {
            await load()
        }
    }

    func load() async {
        requestToken += 1
        let token = requestToken
        isLoadingMore = false
        isRefreshing = true
        loadMoreError = nil
        defer {
            if token == requestToken { isRefreshing = false }
        }
        let viewed = filter.apiViewedParam
        state = .loading
        do {
            let page = try await fetchPage(1, 20, viewed)
            guard token == requestToken else { return }
            loadedViewedParam = viewed
            apply(page, page: 1)
            hasLoadedOnce = true
            state = .loaded
        } catch {
            guard token == requestToken else { return }
            state = .failed(error.localizedDescription)
        }
    }

    func refresh() async {
        requestToken += 1
        let token = requestToken
        isLoadingMore = false
        isRefreshing = true
        loadMoreError = nil
        defer {
            if token == requestToken { isRefreshing = false }
        }
        let viewed = filter.apiViewedParam
        do {
            let page = try await fetchPage(1, 20, viewed)
            guard token == requestToken else { return }
            loadedViewedParam = viewed
            apply(page, page: 1)
            hasLoadedOnce = true
            state = .loaded
        } catch {
            guard token == requestToken else { return }
            if allItems.isEmpty {
                state = .failed(error.localizedDescription)
            }
        }
    }

    func loadMore() async {
        guard state == .loaded, hasMore, !isRefreshing, !isLoadingMore else { return }
        let token = requestToken
        let viewed = loadedViewedParam
        isLoadingMore = true
        loadMoreError = nil
        defer {
            if token == requestToken { isLoadingMore = false }
        }

        do {
            let page = try await fetchPage(nextPage, 20, viewed)
            guard token == requestToken else { return }
            try Task.checkCancellation()
            guard !page.hasMore || seenPages.insert(page.rawIDs).inserted else {
                throw APIError.server(code: -1, message: "列表分页未推进，请刷新后重试")
            }
            let fresh = page.items.filter { seen.insert($0.card.bvid).inserted }
            allItems.append(contentsOf: fresh)
            recomputeFilteredItems()
            nextPage += 1
            hasMore = page.hasMore
        } catch {
            guard token == requestToken, !Task.isCancelled else { return }
            loadMoreError = error.localizedDescription
        }
    }

    func allVideosForPlayback() async throws -> [VideoCard] {
        let selectedFilter = filter
        let session = AuthStore.shared.sessionID
        let token = requestToken
        var videos: [VideoCard] = []
        var seen = Set<String>()
        var page = 1
        var seenPages = Set<[String]>()
        while true {
            try Task.checkCancellation()
            let result = try await fetchPage(page, 100, selectedFilter.apiViewedParam)
            guard requestToken == token, filter == selectedFilter, AuthStore.shared.sessionID == session else { throw CancellationError() }
            try Task.checkCancellation()
            if !result.hasMore { return videos }
            guard seenPages.insert(result.rawIDs).inserted else {
                throw APIError.server(code: -1, message: "列表分页未推进，请刷新后重试")
            }
            let fresh = result.items.filter { seen.insert($0.card.bvid).inserted }
            videos.append(contentsOf: fresh.filter { $0.matches(selectedFilter) }.map(\.card))
            page += 1
        }
    }

    func remove(_ item: WatchLaterItem) async throws {
        guard let aid = item.card.aid else { return }
        try await BiliAPI.removeWatchLater(aid: aid)
        allItems.removeAll { $0.card.bvid == item.card.bvid }
        seen.remove(item.card.bvid)
        recomputeFilteredItems()
    }

    func clearAll() async throws {
        try await BiliAPI.clearWatchLater()
        requestToken += 1
        isLoadingMore = false
        isRefreshing = false
        state = .loaded
        allItems = []
        filteredItems = []
        playableVideos = []
        seen = []
        hasMore = false
        nextPage = 2
    }

    func removeViewed() async throws {
        try await BiliAPI.removeViewedWatchLater()
        await refresh()
    }

    private func apply(_ result: WatchLaterPage, page: Int) {
        allItems = result.items
        seen = Set(result.items.map(\.card.bvid))
        seenPages = result.hasMore ? [result.rawIDs] : []
        nextPage = page + 1
        hasMore = result.hasMore
        recomputeFilteredItems()
    }

    private func recomputeFilteredItems() {
        let next = allItems.filter { $0.matches(filter) }
        filteredItems = next
        playableVideos = next.map(\.card)
    }
}

struct WatchLaterView: View {
    var hidesTabBar: Bool = true
    var onPlayAll: (([VideoCard], Bool) -> Void)? = nil

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(PlayerPresentationRouter.self) private var playerRouter: PlayerPresentationRouter?
    @State private var viewModel = WatchLaterViewModel()
    @State private var selectedFilter: WatchLaterFilter = .all
    @State private var errorText: String?
    @State private var isPreparingQueue = false
    @State private var playAllTask: Task<Void, Never>?
    @State private var showClearConfirm = false
    @State private var showRemoveViewedConfirm = false

    private var isRegular: Bool {
        horizontalSizeClass == .regular
    }

    var body: some View {
        WatchLaterContent(
            viewModel: viewModel,
            isRegular: isRegular,
            onRemove: { item in
                Task {
                    do {
                        try await viewModel.remove(item)
                    } catch {
                        errorText = error.localizedDescription
                    }
                }
            }
        )
        .navigationTitle("稍后再看")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(hidesTabBar ? .hidden : .automatic, for: .tabBar)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .safeAreaBar(edge: .top, spacing: 0) {
            WatchLaterFilterBar(
                selectedFilter: $selectedFilter,
                isRegular: isRegular
            )
        }
        .toolbar {
            if isPreparingQueue {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        playAllTask?.cancel()
                    } label: {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("取消加载")
                        }
                    }
                }
            }
            if !viewModel.playableVideos.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            playAll(reversed: false)
                        } label: {
                            Label("正序播放全部", systemImage: "play.fill")
                        }
                        Button {
                            playAll(reversed: true)
                        } label: {
                            Label("倒序播放全部", systemImage: "arrow.up.arrow.down")
                        }
                    } label: {
                        Image(systemName: "play.circle")
                    }
                    .accessibilityLabel("播放全部")
                }
            }

            if !viewModel.allItems.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            showRemoveViewedConfirm = true
                        } label: {
                            Label("移除已观看", systemImage: "checkmark.circle")
                        }

                        Button(role: .destructive) {
                            showClearConfirm = true
                        } label: {
                            Label("清空稍后再看", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .accessibilityLabel("更多操作")
                }
            }
        }
        .confirmationDialog(
            "移除所有已观看的视频？",
            isPresented: $showRemoveViewedConfirm,
            titleVisibility: .visible
        ) {
            Button("移除已观看", role: .destructive) {
                Task {
                    do {
                        try await viewModel.removeViewed()
                    } catch {
                        errorText = error.localizedDescription
                    }
                }
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog(
            "确定清空稍后再看列表吗？",
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            Button("清空全部", role: .destructive) {
                Task {
                    do {
                        try await viewModel.clearAll()
                    } catch {
                        errorText = error.localizedDescription
                    }
                }
            }
            Button("取消", role: .cancel) {}
        }
        .task { await viewModel.loadIfNeeded() }
        .onDisappear { playAllTask?.cancel() }
        .onChange(of: selectedFilter) { _, newValue in
            Task { await viewModel.selectFilter(newValue) }
        }
        .sensoryFeedback(.selection, trigger: selectedFilter)
        .errorAlert($errorText)
    }

    private func playAll(reversed: Bool) {
        guard !isPreparingQueue else { return }
        isPreparingQueue = true
        playAllTask = Task {
            defer {
                isPreparingQueue = false
                playAllTask = nil
            }
            do {
                let videos = try await viewModel.allVideosForPlayback()
                try Task.checkCancellation()
                guard !videos.isEmpty else { throw APIError.emptyData }
                if let onPlayAll {
                    onPlayAll(videos, reversed)
                    return
                }
                if let first = PlaybackQueue.shared.start(videos: videos, title: "稍后再看", reversed: reversed) {
                    playerRouter?.present(video: first, sourceID: "watchLater-playAll-\(first.bvid)")
                }
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                errorText = error.localizedDescription
            }
        }
    }

}

private struct WatchLaterFilterBar: View {
    @Binding var selectedFilter: WatchLaterFilter
    let isRegular: Bool

    var body: some View {
        HStack {
            Picker("观看状态", selection: $selectedFilter) {
                ForEach(WatchLaterFilter.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: isRegular ? 380 : .infinity)

            if isRegular {
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, AppMetrics.horizontalPadding(isRegular: isRegular))
        .padding(.vertical, 8)
    }
}

private struct WatchLaterContent: View {
    let viewModel: WatchLaterViewModel
    let isRegular: Bool
    let onRemove: (WatchLaterItem) -> Void

    var body: some View {
        if case .failed(let message) = viewModel.state, viewModel.allItems.isEmpty {
            ErrorStateView(message: message) {
                await viewModel.load()
            }
        } else if viewModel.filteredItems.isEmpty {
            if viewModel.state == .idle || viewModel.state.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if viewModel.allItems.isEmpty && !viewModel.hasMore && viewModel.loadMoreError == nil {
                ContentUnavailableView {
                    Label("稍后再看是空的", systemImage: "clock.badge.checkmark")
                } description: {
                    Text("在播放页点“稍后再看”后，视频会出现在这里")
                }
            } else {
                VStack {
                    ContentUnavailableView {
                        Label("没有“\(viewModel.filter.rawValue)”的视频", systemImage: "line.3.horizontal.decrease.circle")
                    } description: {
                        Text(viewModel.hasMore ? "继续加载以查找符合条件的视频" : "切换上方筛选条件查看其他视频")
                    }
                    LibraryPaginationFooter(
                        isLoading: viewModel.isLoadingMore,
                        error: viewModel.loadMoreError,
                        hasMore: viewModel.hasMore
                    ) { Task { await viewModel.loadMore() } }
                }
            }
        } else if isRegular {
            ScrollView {
                LazyVGrid(columns: AppMetrics.videoGridColumns(isRegular: true), spacing: 20) {
                    ForEach(viewModel.filteredItems) { item in
                        VideoLink(video: item.card) {
                            WatchLaterGridCard(item: item)
                        }
                        .buttonStyle(CardPressButtonStyle())
                        .contextMenu {
                            Button(role: .destructive) {
                                onRemove(item)
                            } label: {
                                Label("移出稍后再看", systemImage: "trash")
                            }
                            if let shareURL = URL(string: "https://www.bilibili.com/video/\(item.card.bvid)") {
                                ShareLink(item: "\(item.card.title) - \(shareURL.absoluteString)") {
                                    Label("分享视频", systemImage: "square.and.arrow.up")
                                }
                            }
                            Button {
                                UIPasteboard.general.string = item.card.bvid
                            } label: {
                                Label("复制 BV 号", systemImage: "doc.on.doc")
                            }
                        } preview: {
                            VideoContextPreview(video: item.card)
                        }
                        .onAppear {
                            if item.id == viewModel.filteredItems.last?.id, viewModel.loadMoreError == nil {
                                Task { await viewModel.loadMore() }
                            }
                        }
                    }
                }
                .padding(.horizontal, AppMetrics.regularPageMargin)
                .padding(.vertical, 12)

                if let error = viewModel.loadMoreError {
                    LibraryPaginationFooter(isLoading: false, error: error, hasMore: viewModel.hasMore) {
                        Task { await viewModel.loadMore() }
                    }
                } else if viewModel.isLoadingMore {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                }
            }
            .refreshable { await viewModel.refresh() }
        } else {
            List {
                ForEach(viewModel.filteredItems) { item in
                    VideoLink(video: item.card) {
                        WatchLaterRow(item: item)
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing) {
                        Button("移除", role: .destructive) {
                            onRemove(item)
                        }
                    }
                    .onAppear {
                        if item.id == viewModel.filteredItems.last?.id, viewModel.loadMoreError == nil {
                            Task { await viewModel.loadMore() }
                        }
                    }
                }

                if let error = viewModel.loadMoreError {
                    LibraryPaginationFooter(isLoading: false, error: error, hasMore: viewModel.hasMore) {
                        Task { await viewModel.loadMore() }
                    }
                } else if viewModel.isLoadingMore {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                    .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .refreshable { await viewModel.refresh() }
        }
    }
}

private struct WatchLaterGridCard: View {
    let item: WatchLaterItem

    private var statusText: String {
        if item.isWatched { return "已看完" }
        if item.isInProgress { return "已看 \(Formatters.duration(item.progress))" }
        return "未看"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VideoCover(url: item.card.coverURL, duration: item.card.duration, cornerRadius: AppMetrics.mediaRadius)
                .overlay(alignment: .bottom) {
                    if item.card.duration > 0, (item.isWatched || item.progress > 0) {
                        let value = item.isWatched ? Double(item.card.duration) : min(Double(item.progress), Double(item.card.duration))
                        ProgressView(value: value, total: Double(item.card.duration))
                            .tint(.biliPinkText)
                            .scaleEffect(y: 0.7, anchor: .bottom)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: AppMetrics.mediaRadius, style: .continuous))

            Text(item.card.title)
                .font(.subheadline.weight(.medium))
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(.primary)

            HStack(spacing: 4) {
                Text(statusText)
                    .foregroundStyle(item.isInProgress ? AnyShapeStyle(Color.biliPinkText) : AnyShapeStyle(.secondary))
                    .fixedSize()
                    .layoutPriority(1)
                if !item.card.ownerName.isEmpty {
                    Text("·")
                        .fixedSize()
                    Text(item.card.ownerName)
                        .lineLimit(1)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .contentShape(Rectangle())
        .hoverEffect(.highlight)
    }
}

private struct WatchLaterRow: View {
    let item: WatchLaterItem

    @ScaledMetric(relativeTo: .subheadline) private var thumbWidth: CGFloat = 148
    private var thumbHeight: CGFloat { thumbWidth * 9 / 16 }

    private var statusText: String {
        if item.isWatched { return "已看完" }
        if item.isInProgress { return "已看 \(Formatters.duration(item.progress))" }
        return "未看"
    }

    var body: some View {
        HStack(alignment: .top, spacing: AppMetrics.itemSpacing) {
            Color.clear
                .frame(width: thumbWidth, height: thumbHeight)
                .overlay {
                    RemoteImage(url: item.card.coverURL, targetPixelWidth: 420)
                }
                .overlay(alignment: .bottomTrailing) {
                    if item.card.duration > 0 {
                        DurationBadge(seconds: item.card.duration)
                            .padding(5)
                    }
                }
                .overlay(alignment: .bottom) {
                    if item.card.duration > 0, (item.isWatched || item.progress > 0) {
                        let value = item.isWatched ? Double(item.card.duration) : min(Double(item.progress), Double(item.card.duration))
                        ProgressView(value: value, total: Double(item.card.duration))
                            .tint(.biliPinkText)
                            .scaleEffect(y: 0.7, anchor: .bottom)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: AppMetrics.compactRadius, style: .continuous))
                .hairlineBorder(cornerRadius: AppMetrics.compactRadius)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 5) {
                Text(item.card.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(.primary)

                Spacer(minLength: 0)

                if !item.card.ownerName.isEmpty {
                    Text(item.card.ownerName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 8) {
                    Text(statusText)
                        .foregroundStyle(item.isInProgress ? AnyShapeStyle(Color.biliPinkText) : AnyShapeStyle(.secondary))
                    CompactStatLabel(icon: "play.fill", text: Formatters.count(item.card.views))
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(minHeight: thumbHeight, alignment: .top)
        }
        .contentShape(Rectangle())
    }
}
